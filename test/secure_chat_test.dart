import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_chat/secure_chat.dart';

void main() {
  test('stories bind each key to the viewer, story and media', () async {
    final a = await Identity.unlock('poster','test',iterations:10);
    final b = await Identity.unlock('viewer','test',iterations:10);
    final sealed = await a.sealStory((mime:'video/mp4',bytes:Uint8List.fromList([1,2,3]),
        caption:'summer'),{'viewer':b.publicKey});
    final keys = jsonDecode(sealed.fields['keys']!);
    final row = <String,dynamic>{...sealed.fields,'owner':a.name,
      'publicKey':a.publicKey,'wrapped':keys['viewer']};
    expect((await b.openStory(row,sealed.file)).caption,'summer');
    expect((await a.openStory({...row,'wrapped':keys['poster']},sealed.file)).bytes,[1,2,3]);
    await expectLater(b.openStory({...row,'id':'other'},sealed.file),throwsA(anything));
    await expectLater(b.openStory({...row,'wrapped':keys['poster']},sealed.file),throwsA(anything));
    sealed.file[0] ^= 1;
    await expectLater(b.openStory(row,sealed.file),throwsA(anything));
  });

  test('browser backup uses the production password work factor', () async {
    final identity = await Identity.unlock('browser_user','sample password');
    identity.save();
    try {
      final restored = await Identity.unlock('browser_user','sample password',
        expected:identity.publicKey,backup:Identity.saved('browser_user'));
      expect(restored.publicKey,identity.publicKey);
    } finally {
      Identity.forget('browser_user');
    }
  }, skip: !kIsWeb, timeout: const Timeout(Duration(minutes: 2)));

  test('two endpoints, authenticated content, backup and contact key pinning', () async {
    final a = await Identity.unlock('alice','passphrase',iterations:10);
    final b = await Identity.unlock('bob','another',iterations:10);
    final c = await Identity.unlock('carol','different',iterations:10);
    final outbound = await a.connect('bob',b.publicKey);
    final inbound = await b.connect('alice',a.publicKey);
    expect(inbound.safety,outbound.safety);
    final info = {'id':'first','kind':'video','type':'signal'};
    const description='example SDP with DTLS fingerprint';
    final box=await outbound.protectSignal({...info,'clear':description});
    expect(await inbound.protectSignal({...info,'box':box}),description);
    await expectLater(inbound.protectSignal({...info,'id':'next','box':box}),throwsA(anything));
    await expectLater(inbound.protectSignal({...info,'kind':'voice','box':box}),throwsA(anything));
    final original = Uint8List.fromList([10,23,50,95,0]);
    final sent = await outbound.encrypt('private 📎',data:original,filename:'secret.pdf');
    expect(sent.body, isNot(contains('private')));
    expect(sent.body, isNot(contains('secret.pdf')));
    expect(sent.file!, isNot(orderedEquals(original)));
    final wire = <String,dynamic>{'body':sent.body,'sender':'alice',
      'mime':'application/octet-stream','bytes':sent.file!.length};
    final received = await inbound.decrypt(wire);
    expect(received['body'],'private 📎');
    expect(received['filename'],'secret.pdf');
    expect(await received['openFile'](sent.file),orderedEquals(original));
    final edited = Uint8List.fromList(sent.file!)..[12] ^= 1;
    await expectLater(received['openFile'](edited),throwsA(anything));
    await expectLater(inbound.decrypt({...wire,'sender':'bob'}),throwsA(anything));
    final other = await c.connect('alice',a.publicKey);
    await expectLater(other.decrypt(wire),throwsA(anything));
    await expectLater(a.connect('bob',c.publicKey),throwsA(isA<KeyProblem>()));
    final restored = await Identity.unlock('alice','passphrase',iterations:10,
        backup:a.backup,expected:a.publicKey);
    final reopened = await restored.connect('bob',b.publicKey);
    expect((await reopened.decrypt(wire))['body'],'private 📎');
    await expectLater(Identity.unlock('alice','wrong',iterations:10,
        backup:a.backup,expected:a.publicKey),throwsA(anything));
    final reply = await inbound.encrypt('Hi!');
    expect((await reopened.decrypt({'body':reply.body,'sender':'bob'}))['body'],'Hi!');
    expect((await inbound.encrypt('Hi!')).body,isNot(reply.body));
  });
}
