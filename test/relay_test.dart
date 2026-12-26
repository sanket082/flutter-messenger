import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_chat/api.dart';
import 'package:ripple_chat/secure_chat.dart';

void main() {
  test('two Flutter clients exchange encrypted messages through the Node API', () async {
    final tmp = await Directory.systemTemp.createTemp('ripple-relay-');
    final server = await Process.start('node', ['--input-type=module', '-e', '''
      import { messenger } from './server/api.mjs';
      const api = messenger(process.argv[1]).listen(0,'127.0.0.1',()=>{
        console.log(api.address().port);
      });
    ''', '${tmp.path}/relay.sqlite']);
    addTearDown(() async {
      server.kill();
      await server.exitCode;
      await tmp.delete(recursive:true);
    });
    final port = await server.stdout.transform(utf8.decoder).transform(const LineSplitter()).first;
    Future<Api> register(String name) async {
      final api = Api(endpoint:'http://127.0.0.1:$port');
      addTearDown(api.client.close);
      final result = await api.request('signup',{'name':name,'password':'local-only'});
      api.name = result['name'];
      api.token = result['token'];
      api.identity = await Identity.unlock(name,'local-only',iterations:10);
      await api.request('keys',{'publicKey':api.identity!.publicKey});
      return api;
    }
    final a = await register('alpha');
    final b = await register('bravo');
    final keys = await a.request('messages?peer=bravo&details=1');
    final sending = await a.identity!.connect('bravo',keys['publicKey']);
    await a.send(sending,'private text');
    await a.send(sending,'private caption',filename:'private.txt',data:utf8.encode('private file'));
    final result = await b.request('messages?peer=alpha&details=1');
    final receiving = await b.identity!.connect('alpha',result['publicKey']);
    final rows = result['messages'];
    expect(jsonEncode(rows),isNot(contains('private')));
    expect(jsonEncode(await b.request('inbox')),isNot(contains('private')));
    final file = await receiving.decrypt(rows.first);
    expect(file['body'],'private caption');
    expect(file['filename'],'private.txt');
    expect(utf8.decode(await b.download(file)),'private file');
    expect((await receiving.decrypt(rows.last))['body'],'private text');
    final contacts = await a.rows('stories/audience');
    await a.postStory((mime:'image/jpeg',bytes:utf8.encode('private photo'),caption:'private caption'),
        {'bravo':contacts.single['publicKey']});
    final stories = await b.rows('stories');
    expect(jsonEncode(stories),isNot(contains('private')));
    final story = await b.readStory(stories.single);
    expect(utf8.decode(story.bytes),'private photo');
    expect(story.caption,'private caption');
    expect((await a.readStory((await a.rows('stories')).single)).mime,'image/jpeg');
    final snapshot = await Process.run('node',['--input-type=module','-e','''
      import {DatabaseSync} from 'node:sqlite';
      import {readFileSync} from 'node:fs';
      import {join} from 'node:path';
      const db = new DatabaseSync(process.argv[1],{readOnly:true});
      for (const {path,bytes} of db.prepare('SELECT path,bytes FROM attachments UNION ALL SELECT path,bytes FROM stories').all()) {
        const data = readFileSync(join(process.argv[1]+'.media',path));
        if (data.length !== bytes) throw new Error('Incorrect file size');
        console.log(data.toString('hex').toUpperCase());
      }
      console.log(JSON.stringify(db.prepare('SELECT meta,path,bytes FROM stories').all()));
      console.log(JSON.stringify(db.prepare('SELECT body,filename,path,bytes FROM messages LEFT JOIN attachments ON message_id=id').all()));
    ''','${tmp.path}/relay.sqlite']);
    expect(snapshot.exitCode,0);
    expect(snapshot.stdout,isNot(contains('private')));
    expect(snapshot.stdout,isNot(contains('70726976617465')));
    expect(snapshot.stdout,contains('e1.'));
  });
}
