import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'storage_vm.dart' if (dart.library.js_interop) 'storage_web.dart';

final _cipher = AesGcm.with256bits();
final _exchange = X25519();
final _rng = Random.secure();
Uint8List _random(int count) =>
    Uint8List.fromList(List.generate(count, (_) => _rng.nextInt(256)));
Uint8List _json(Object value) => utf8.encode(jsonEncode(value));

Future<Uint8List> _seal(List<int> data, SecretKey key, List<int> aad) async {
  final box = await _cipher.encrypt(data, secretKey: key, nonce: _random(12), aad: aad);
  return Uint8List.fromList(box.concatenation());
}

Future<Uint8List> _open(List<int> data, SecretKey key, List<int> aad) async {
  final box = SecretBox.fromConcatenation(data, nonceLength: 12, macLength: 16);
  return Uint8List.fromList(await _cipher.decrypt(box, secretKey: key, aad: aad));
}

class KeyProblem implements Exception {
  final String message;
  KeyProblem(this.message);
  @override
  String toString() => message;
}

class Identity {
  final String name;
  final SimpleKeyPair _pair;
  final String publicKey;
  final String backup;
  Identity._(this.name, this._pair, this.publicKey, this.backup);

  static String _slot(String name) => 'ripple.v1.identity.'+name;
  static String? saved(String name) => readLocal(_slot(name));
  static void forget(String name) => writeLocal(_slot(name), null);
  void save() => writeLocal(_slot(name), backup);

  // Only passed to the local browser session vault. Never sent to the API.
  Future<String> sessionSeed() async => base64Encode(await _pair.extractPrivateKeyBytes());

  static Future<Identity> resume(String name, String seed, String expected) async {
    final backup = saved(name);
    if (backup == null) throw KeyProblem('Restore your chat key.');
    final pair = await _exchange.newKeyPairFromSeed(base64Decode(seed));
    final actual = base64Encode((await pair.extractPublicKey()).bytes);
    if (actual != expected) throw KeyProblem('Wrong chat key.');
    return Identity._(name,pair,actual,backup);
  }

  // This password-wrapped private key is never uploaded, including at login.
  static Future<Identity> unlock(String name, String password,
      {String? backup, String? expected, int iterations = 600000}) async {
    if (expected != null && backup == null) {
      throw KeyProblem('Restore your chat key from your original browser.');
    }
    final bytes = backup == null ? null : base64Decode(backup);
    if (bytes != null && bytes.length != 76) throw KeyProblem('Invalid backup.');
    final salt = bytes?.sublist(0,16) ?? _random(16);
    final key = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256)
        .deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    final aad = _json(['ripple-key-v1',name]);
    final seed = bytes == null ? _random(32) : await _open(bytes.sublist(16),key,aad);
    final pair = await _exchange.newKeyPairFromSeed(seed);
    final publicKey = base64Encode((await pair.extractPublicKey()).bytes);
    if (expected != null && publicKey != expected) throw KeyProblem('Wrong chat key.');
    final wrapped = backup ?? base64Encode([...salt, ...await _seal(seed,key,aad)]);
    return Identity._(name,pair,publicKey,wrapped);
  }

  Future<Conversation> connect(String peer, String remote) async {
    final slot = 'ripple.v1.pin.$publicKey.$peer';
    final known = readLocal(slot);
    if (known != null && known != remote) {
      throw KeyProblem('Contact key changed. Sending disabled.');
    }
    final bytes = base64Decode(remote);
    if (bytes.length != 32 || remote == publicKey) throw KeyProblem('Invalid contact key.');
    final shared = await _exchange.sharedSecretKey(keyPair: _pair,
        remotePublicKey: SimplePublicKey(bytes, type: KeyPairType.x25519));
    if ((await shared.extractBytes()).every((b) => b == 0)) {
      throw KeyProblem('Invalid shared secret.');
    }
    final context = _json(['ripple-chat-v1', if (name.compareTo(peer) < 0)
      [name,publicKey,peer,remote] else [peer,remote,name,publicKey]]);
    final digest = (await Sha256().hash(context)).bytes;
    final safety = digest.map((b)=>b.toRadixString(16).padLeft(2,'0')).join();
    final key = await Hkdf(hmac:Hmac.sha256(),outputLength:32)
        .deriveKey(secretKey:shared, nonce:digest, info:context);
    if (known == null) writeLocal(slot,remote);
    return Conversation._(name,peer,remote,key,safety);
  }
}

const fileTypes = {
  'jpg':'image/jpeg','jpeg':'image/jpeg','png':'image/png','webp':'image/webp',
  'mp4':'video/mp4','webm':'video/webm','pdf':'application/pdf',
  'docx':'application/octet-stream','pptx':'application/octet-stream',
  'xlsx':'application/octet-stream','txt':'text/plain','csv':'text/csv',
};

String _safeName(String name) {
  final ext = name.split('.').last.toLowerCase();
  if (!name.contains('.') || !fileTypes.containsKey(ext) || name.length > 255) {
    throw KeyProblem('Unsupported attachment name.');
  }
  final stem = name.substring(0,name.lastIndexOf('.')).replaceAll(
    RegExp(r'[\x00-\x1f\x7f/\\:*?"<>|\u202a-\u202e\u2066-\u2069]'), '_');
  return (stem.isEmpty ? 'file' : stem)+'.'+ext;
}

class Conversation {
  final String me, peer, remote, safety;
  final SecretKey _key;
  Conversation._(this.me,this.peer,this.remote,this._key,this.safety);

  List<int> _context(String sender) {
    if (sender != me && sender != peer) throw KeyProblem('Invalid sender.');
    return _json(['ripple-message-v1',sender,sender == me ? peer : me]);
  }

  // Separate authenticated context from stored chat messages. The entire
  // SDP (including DTLS fingerprints) and ICE candidates are sealed.
  Future<String> protectSignal(Map<String,dynamic> event) async {
    final outbound = event.containsKey('clear');
    final aad = _json(['ripple-call-v1',event['id'],event['kind'],event['type'],
      outbound ? me : peer, outbound ? peer : me]);
    if (outbound) {
      return base64Encode(await _seal(utf8.encode(event['clear']),_key,aad));
    }
    return utf8.decode(await _open(base64Decode(event['box']),_key,aad));
  }

  Future<({String body, Uint8List? file})> encrypt(String text,
      {Uint8List? data, String? filename}) async {
    final payload = <String,dynamic>{'text':text};
    Uint8List? file;
    if (data != null) {
      final key = _random(32);
      payload['name'] = _safeName(filename!);
      payload['fileKey'] = base64Encode(key);
      file = await _seal(data,SecretKey(key),_context(me));
    }
    final sealed = await _seal(_json(payload),_key,_context(me));
    return (body:'e1.'+base64Encode(sealed),file:file);
  }

  Future<Map<String,dynamic>> decrypt(Map<String,dynamic> wire) async {
    final String body = wire['body'];
    if (!body.startsWith('e1.')) throw KeyProblem('Invalid message.');
    final context = _context(wire['sender']);
    final clear = await _open(base64Decode(body.substring(3)),_key,context);
    final payload = jsonDecode(utf8.decode(clear)) as Map<String,dynamic>;
    final String text = payload['text'];
    final message = <String,dynamic>{...wire,'body':text,'mime':null,'filename':null};
    if ((payload['fileKey'] != null) != (wire['mime'] != null)) {
      throw KeyProblem('Attachment mismatch.');
    }
    if (payload['fileKey'] != null) {
      final name = _safeName(payload['name']);
      final mime = fileTypes[name.split('.').last]!;
      final key = SecretKey(base64Decode(payload['fileKey']));
      message['mime'] = mime;
      message['bytes'] = (wire['bytes'] as int) - 28;
      if (!mime.startsWith('image/') && !mime.startsWith('video/')) {
        message['filename'] = name;
      }
      message['openFile'] = (Uint8List bytes) => _open(bytes,key,context);
    }
    return message;
  }
}

const storyTypes = ['image/jpeg','image/png','image/webp','video/mp4','video/webm'];
typedef StoryMedia = ({String mime, String caption, Uint8List bytes});

extension StoryKeys on Identity {
  Future<SecretKey> _storyKey(String contact, String remote) async {
    if (contact != name) return (await connect(contact,remote))._key;
    if (remote != publicKey) throw KeyProblem('Wrong story key.');
    // Keep the author's copy recoverable from their existing chat backup.
    return Hkdf(hmac:Hmac.sha256(),outputLength:32).deriveKey(
      secretKey:SecretKey(await _pair.extractPrivateKeyBytes()),
      nonce:base64Decode(publicKey),info:_json(['ripple-story-self-v1',name]));
  }

  Future<({Map<String,String> fields, Uint8List file})> sealStory(
      StoryMedia media, Map<String,String> audience) async {
    if (!storyTypes.contains(media.mime) || media.caption.runes.length > 280 ||
        media.bytes.isEmpty || audience.length > 500 || audience.containsKey(name)) {
      throw KeyProblem('Invalid story or audience.');
    }
    final id = _random(16).map((b)=>b.toRadixString(16).padLeft(2,'0')).join();
    final raw = _random(32);
    final key = SecretKey(raw);
    final keys = <String,String>{};
    for (final entry in {name:publicKey,...audience}.entries) {
      final wrapping = await _storyKey(entry.key,entry.value);
      keys[entry.key] = base64Encode(await _seal(raw,wrapping,
          _json(['ripple-story-key-v1',id,name,entry.key])));
    }
    final meta = await _seal(_json([media.mime,media.caption]),key,
        _json(['ripple-story-meta-v1',id,name]));
    final file = await _seal(media.bytes,key,_json(['ripple-story-file-v1',id,name]));
    return (fields:{'id':id,'keys':jsonEncode(keys),'meta':base64Encode(meta)},file:file);
  }

  Future<StoryMedia> openStory(Map<String,dynamic> row, Uint8List file) async {
    final String id = row['id'], owner = row['owner'];
    final wrapping = await _storyKey(owner,row['publicKey']);
    final key = SecretKey(await _open(base64Decode(row['wrapped']),wrapping,
        _json(['ripple-story-key-v1',id,owner,name])));
    final meta = jsonDecode(utf8.decode(await _open(base64Decode(row['meta']),key,
        _json(['ripple-story-meta-v1',id,owner]))));
    final String mime = meta[0], caption = meta[1];
    if (!storyTypes.contains(mime) || caption.runes.length > 280) {
      throw KeyProblem('Unsupported story.');
    }
    final bytes = await _open(file,key,_json(['ripple-story-file-v1',id,owner]));
    return (mime:mime,caption:caption,bytes:bytes);
  }
}
