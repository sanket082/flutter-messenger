import 'storage_vm.dart' if (dart.library.js_interop) 'storage_web.dart';
import 'dart:math';
import 'secure_chat.dart';
import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

typedef RowData = Map<String, dynamic>;

class Problem implements Exception {
  final String message;
  final int? status;
  Problem(this.message, [this.status]);
  @override
  String toString() => message;
}

class Api {
  static const base = String.fromEnvironment('API_URL',
      defaultValue: 'http://127.0.0.1:8787');
  final http.Client client;
  final String endpoint;
  Api({http.Client? client, String? endpoint})
      : endpoint = endpoint ?? (const bool.fromEnvironment('PORTABLE')
            ? Uri.base.queryParameters['server'] ?? base : base),
        client = client ?? http.Client();
  String name = '';
  String token = '';
  void Function()? expired;
  Identity? identity;
  String? expectedKey;
  String? lockReason;

  String _sessionId = '';

  Future<void> _store(String action) async {
    final session = token;
    final id = _sessionId;
    final seed = await identity?.sessionSeed();
    if (session.isEmpty || token != session || id.isEmpty || id != _sessionId) return;
    await browserSession(action,endpoint,id,jsonEncode({
      'id':id,'token':session,'name':name,'seed':seed,
    }));
  }

  Future<bool> remember() async {
    final random = Random.secure();
    _sessionId = base64UrlEncode(List.generate(16, (_) => random.nextInt(256)));
    try {
      await _store('save');
      if (token.isEmpty) return false;
      await request('session',{});
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> forgetSession() async {
    final id = _sessionId;
    _sessionId = '';
    if (id.isEmpty) return;
    try { await browserSession('remove',endpoint,id); } catch (_) {
      // A revoked token cannot pass server validation on the next launch.
    }
  }

  Future<void> restoreSession() async {
    late final RowData saved;
    try {
      final raw = await browserSession('read',endpoint);
      if (raw.isEmpty) return;
      saved = jsonDecode(raw) as RowData;
      _sessionId = saved['id'];
      token = saved['token'];
    } catch (_) {
      token = '';
      return;
    }
    final session = token;
    late final RowData account;
    try {
      account = await request('session',{});
    } on Problem catch (e) {
      token = '';
      if (e.status == 401) {
        await forgetSession();
        return;
      }
      // A network outage must not destroy the saved login.
      rethrow;
    }
    if (token != session || account['name'] != saved['name']) {
      token = '';
      await forgetSession();
      return;
    }
    name = account['name'];
    expectedKey = account['publicKey'];
    if (saved['seed'] != null && expectedKey != null) {
      try {
        final local = await Identity.resume(name,saved['seed'],expectedKey!);
        if (token == session) identity = local;
      } catch (_) {
        lockReason = 'Could not unlock chats. Restore your chat key.';
      }
    }
  }

  Future<void> unlock(String password, {String? backup}) async {
    final account = name;
    final session = token;
    final expected = expectedKey;
    try {
      final local = await Identity.unlock(account,password,
          backup: backup ?? Identity.saved(account), expected: expected);
      if (session != token) return;
      final current = Identity.saved(account);
      if (expected == null && current != null && current != local.backup) {
        throw KeyProblem('Chat keys changed in another tab. Sign in again.');
      }
      local.save();
      if (expected == null) {
        final result = await request('keys', {'publicKey':local.publicKey});
        if (result['publicKey'] != local.publicKey) throw Problem('Key registration failed.');
      }
      if (session != token) return;
      expectedKey = local.publicKey;
      identity = local;
      lockReason = null;
      if (_sessionId.isNotEmpty) {
        try { await _store('update'); } catch (_) {
          // The current tab can still use the restored key.
        }
      }
    } catch (e) {
      if (session != token) return;
      identity = null;
      lockReason = e is KeyProblem ? e.message :
          'Could not unlock chats. Check your password, backup and browser storage.';
    }
  }


  Future<dynamic> request(String path, [RowData? body]) async {
    final uri = Uri.parse('$endpoint/$path');
    final headers = {
      if (body != null) 'Content-Type': 'application/json',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
    final session = token;
    try {
      final response = await (body == null
          ? client.get(uri, headers: headers)
          : client.post(uri, headers: headers, body: jsonEncode(body)))
          .timeout(const Duration(seconds: 10));
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (response.statusCode == 401 && session.isNotEmpty && session == token) {
        expired?.call();
      }
      if (response.statusCode != 200) throw Problem(data['error'], response.statusCode);
      return data;
    } on Problem {
      rethrow;
    } catch (_) {
      throw Problem('Could not reach Ripple. Check the server and try again.');
    }
  }

  Future<List<RowData>> rows(String path) async =>
      (await request(path) as List).cast<RowData>();

  Future<http.Response> _transfer(http.BaseRequest request) async {
    final session = token;
    request.headers['Authorization'] = 'Bearer $session';
    try {
      final response = await client.send(request)
          .then(http.Response.fromStream).timeout(const Duration(minutes: 3));
      if (response.statusCode == 401 && session.isNotEmpty && session == token) {
        expired?.call();
      }
      if (response.statusCode != 200) {
        if (response.statusCode == 413) throw Problem('This file is too large.');
        throw Problem(jsonDecode(utf8.decode(response.bodyBytes))['error']);
      }
      return response;
    } on Problem {
      rethrow;
    } catch (_) {
      throw Problem('Transfer interrupted. Check the connection and try again.');
    }
  }

  Future<RowData> _upload(String peer, Uint8List bytes, String caption) async {
    final request = http.MultipartRequest('POST', Uri.parse('$endpoint/media?peer=$peer'))
      ..fields['body'] = caption
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'sealed.bin'));
    final response = await _transfer(request);
    return jsonDecode(utf8.decode(response.bodyBytes)) as RowData;
  }

  Future<RowData> send(Conversation chat, String text, {Uint8List? data, String? filename}) async {
    final session = token;
    final sealed = await chat.encrypt(text, data:data, filename:filename);
    if (session.isEmpty || session != token || name != chat.me) throw Problem('Sign in again.');
    final RowData wire = sealed.file == null
        ? await request('messages?peer='+chat.peer, {'body':sealed.body})
        : await _upload(chat.peer,sealed.file!,sealed.body);
    return chat.decrypt(wire);
  }

  Future<Uint8List> avatar(String name) async {
    final response = await _transfer(http.Request('GET', Uri.parse('$endpoint/avatar?name=$name')));
    return response.bodyBytes;
  }

  Future<String> setAvatar(Uint8List bytes) async {
    final request = http.MultipartRequest('POST', Uri.parse('$endpoint/avatar'))
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'photo.png'));
    final response = await _transfer(request);
    return jsonDecode(utf8.decode(response.bodyBytes))['avatar'] as String;
  }

  Future<Uint8List> download(RowData message) async {
    final int id = message['id'];
    final response = await _transfer(http.Request('GET', Uri.parse('$endpoint/media/$id')));
    if (message['encrypted'] == 0) return response.bodyBytes;
    try {
      return await message['openFile'](response.bodyBytes);
    } catch (_) {
      throw Problem('Attachment authentication failed.');
    }
  }

  Future<void> postStory(StoryMedia media, Map<String,String> audience) async {
    final session = token;
    final sealed = await identity!.sealStory(media,audience);
    if (session.isEmpty || token != session) throw Problem('Sign in again.');
    final upload = http.MultipartRequest('POST',Uri.parse('$endpoint/stories'))
      ..fields.addAll(sealed.fields)
      ..files.add(http.MultipartFile.fromBytes('file',sealed.file,filename:'sealed.bin'));
    await _transfer(upload);
  }

  Future<StoryMedia> readStory(RowData row) async {
    final session = token;
    final path = 'stories/'+row['id'];
    final response = await _transfer(http.Request('GET',Uri.parse('$endpoint/$path')));
    if (session.isEmpty || token != session) throw Problem('Sign in again.');
    try {
      return await identity!.openStory(row,response.bodyBytes);
    } catch (_) {
      throw Problem('Could not decrypt this story.');
    }
  }
}
