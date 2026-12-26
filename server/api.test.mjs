import {readFileSync,readdirSync,existsSync,writeFileSync} from 'node:fs';
const filesIn = dir => readdirSync(dir).filter(n=>n.endsWith('.bin')).sort();
import {randomBytes} from 'node:crypto';
// Opaque wire fixtures. Flutter tests exercise the actual encryption.
const publicKey = () => randomBytes(32).toString('base64');
const sealed = () => 'e1.'+randomBytes(100).toString('base64');
function packet(){
  const form = new FormData();
  form.append('body',sealed());
  form.append('file',new Blob([randomBytes(90)]),'sealed.bin');
  return form;
}
import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {messenger} from './api.mjs';

test('accounts, search, private conversations and session revocation',async t=>{
  const api=messenger(':memory:').listen(0,'127.0.0.1');
  await once(api,'listening');
  t.after(()=>api.close());
  async function call(path,token,data,status=200){
    const res=await fetch('http://127.0.0.1:'+api.address().port+'/'+path,{
      headers:{authorization:'Bearer '+token,'content-type':'application/json'},
      method:data?'POST':'GET',body:JSON.stringify(data)
    });
    const value=await res.json();
    assert.equal(res.status,status,JSON.stringify(value));
    return value;
  }
  const signup=(name,status=200)=>
    call('signup',null,{name,password:'test-pass'},status);
  const a=(await signup('Alice')).token;
  const b=(await signup('bob')).token;
  const c=(await signup('carol')).token;
  await call('messages?peer=bob',a,{body:sealed()},409);
  const original=publicKey();
  await call('keys',a,{publicKey:original});
  await call('keys',a,{publicKey:publicKey()},409);
  await call('keys',b,{publicKey:publicKey()});
  assert.equal((await call('messages?peer=alice&details=1',b)).publicKey,original);
  await signup('alice',409);
  await signup('!',400);
  await call('login',null,{name:'alice',password:'incorrect'},401);
  await call('people?q=b',null,undefined,401);
  assert.deepEqual(await call('people?q=@B',a),[{name:'bob'}]);
  assert.deepEqual(await call('people?q=a',a),[]);
  const chat='messages?peer=bob';
  await call(chat,a,{body:'  '},400);
  await call('messages?peer=alice',a,{body:'self'},404);
  const first=await call(chat,a,{body:sealed(),sender:'carol'});
  assert.equal(first.sender,'alice');
  const reply=await call('messages?peer=alice',b,{body:sealed()});
  assert.deepEqual(await call(chat,a),[reply,first]);
  assert.deepEqual(await call(chat+'&before='+reply.id,a),[first]);
  assert.equal((await call('inbox',b))[0].name,'alice');
  assert.deepEqual(await call(chat,c),[]);
  assert.deepEqual(await call('inbox',c),[]);
  await call('session',null,{},401);
  assert.deepEqual(await call('session',a,{}),{name:'alice',publicKey:original});
  await call('logout',a,{});
  await call('session',a,{},401);
  await call(chat,a,undefined,401);
  const again=await call('login',null,{name:' ALICE ',password:'test-pass'});
  assert.deepEqual(await call(chat,again.token),[reply,first]);
});

test('participant-only media, captions, type and size validation', async t => {
  const api = messenger(':memory:').listen(0,'127.0.0.1');
  await once(api,'listening');
  t.after(()=>api.close());
  const base = 'http://127.0.0.1:'+api.address().port+'/';
  async function register(name) {
    const result = await fetch(base+'signup',{method:'POST',
      headers:{'Content-Type':'application/json'},
      body:JSON.stringify({name,password:'test-pass'})});
    return {Authorization:'Bearer '+(await result.json()).token};
  }
  const alice=await register('alice'), bob=await register('bob'), eve=await register('eve');
  for (const headers of [alice,bob]) {
    const r=await fetch(base+'keys',{method:'POST',headers:{...headers,'Content-Type':'application/json'},body:JSON.stringify({publicKey:publicKey()})});
    assert.equal(r.status,200);
  }
  function upload(data,headers=alice,caption='') {
    const form=new FormData();
    form.append('body',caption);
    form.append('file',new Blob([data]),'sealed.bin');
    return fetch(base+'media?peer=bob',{method:'POST',headers,body:form});
  }
  assert.equal((await upload('plain text',{})).status,401);
  assert.equal((await upload('plain text')).status,415);
  assert.equal((await upload(randomBytes(100),alice,'plain caption')).status,400);
  assert.equal((await upload(Buffer.alloc(25*1024*1024+29),alice,sealed())).status,413);
  for (const data of [randomBytes(100),randomBytes(1000)]) {
    const caption=sealed(), mime='application/octet-stream';
    const response=await upload(data,alice,caption);
    assert.equal(response.status,200);
    const message=await response.json();
    assert.equal(message.mime,mime);
    assert.equal(message.body,caption);
    assert.equal(message.bytes,data.length);
    const url=base+'media/'+message.id;
    for (const headers of [alice,bob]) {
      const file=await fetch(url,{headers});
      assert.equal(file.headers.get('content-type'),mime);
      assert.deepEqual(Buffer.from(await file.arrayBuffer()),data);
    }
    assert.equal((await fetch(url)).status,401);
    assert.equal((await fetch(url,{headers:eve})).status,404);
    const history=await (await fetch(base+'messages?peer=alice',{headers:bob})).json();
    assert.deepEqual(history[0],message);
    const inbox=await (await fetch(base+'inbox',{headers:bob})).json();
    assert.equal(inbox[0].mime,mime);
    assert.equal(inbox[0].data,undefined);
  }
});

test('documents, profile privacy and independent blocks survive restart',async t=>{
  const {mkdtempSync,rmSync}=await import('node:fs');
  const {tmpdir}=await import('node:os');
  const {join}=await import('node:path');
  const dir=mkdtempSync(join(tmpdir(),'ripple-test-'));
  let api,base;
  async function start(){
    api=messenger(join(dir,'test.sqlite')).listen(0,'127.0.0.1');
    await once(api,'listening');
    base='http://127.0.0.1:'+api.address().port+'/';
  }
  async function stop(){
    api.close();
    await once(api,'close');
  }
  await start();
  t.after(async()=>{await stop();rmSync(dir,{recursive:true,force:true});});
  async function request(path,token,body,status=200){
    const form=body instanceof FormData;
    const response=await fetch(base+path,{
      headers:{Authorization:'Bearer '+token,...(form?{}:{'Content-Type':'application/json'})},
      method:body?'POST':'GET',body:form?body:JSON.stringify(body)
    });
    assert.equal(response.status,status,path);
    return response;
  }
  async function register(name){
    return (await (await request('signup','',{name,password:'password'})).json()).token;
  }
  function file(name,data){
    const form=new FormData();
    form.append('file',new Blob([data]),name);
    form.append('body','Read this');
    return form;
  }
  const a=await register('alice'), b=await register('bob'), c=await register('carol');
  const image=file('pic.png',Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGNkYPjPwMDAxMDAwMDAAAALHwEDmIWXfgAAAABJRU5ErkJggg==','base64'));
  for (const token of [a,b]) await request('keys',token,{publicKey:publicKey()});
  const doc=packet();
  const media='media?peer=bob';
  await request('avatar',a,doc,415);
  await request('avatar',a,image);
  const root=join(dir,'test.sqlite.media');
  const original=filesIn(root);
  assert.equal(original.length,1);
  await request('avatar',a,image);
  assert.equal(filesIn(root).length,1);
  assert.ok(!existsSync(join(root,original[0])));
  const picture='avatar?name=alice';
  assert.equal((await request(picture,b)).headers.get('content-type'),'image/png');
  await request(picture,'',undefined,401);
  await request(media,a,file('fake.pdf','text'),415);
  await request(media,a,file('run.exe','text'),415);
  const message=await (await request(media,a,doc)).json();
  assert.equal(message.filename,null);
  const url='media/'+message.id;
  const download=await request(url,b);
  assert.equal(download.headers.get('content-type'),'application/octet-stream');
  assert.deepEqual(await download.arrayBuffer(),await doc.get('file').arrayBuffer());
  await request(url,c,undefined,404);
  await request('block?peer=alice',a,{},404);
  await request('block?peer=bob',a,{});
  await stop();
  await start();
  assert.deepEqual((await (await request('profile',a)).json()).blocked,['bob']);
  await request(picture,b,undefined,404);
  await request(picture,c);
  await request(media,a,doc,403);
  await request('media?peer=alice',b,image,403);
  await request('messages?peer=alice',b,{body:'test'},403);
  await request('messages?peer=bob',a,{body:'test'},403);
  const chat=await (await request('messages?peer=alice&details=1',b)).json();
  assert.equal(chat.unavailable,true);
  assert.equal(chat.messages[0].encrypted,1);
  await request(url,b);
  await request('block?peer=alice',b,{});
  await request('unblock?peer=bob',a,{});
  await request(media,a,doc,403);
  await request('unblock?peer=alice',b,{});
  await request(media,a,doc);
  assert.equal(filesIn(root).length,3);
  await request('avatar/remove',a,{});
  assert.equal(filesIn(root).length,2);
  await request(picture,b,undefined,404);
});

test('upgrade preserves email login and permits multiple username-only accounts', async t => {
  const {DatabaseSync} = await import('node:sqlite');
  const {scryptSync} = await import('node:crypto');
  const {mkdtempSync,rmSync} = await import('node:fs');
  const {tmpdir} = await import('node:os');
  const {join} = await import('node:path');
  const dir = mkdtempSync(join(tmpdir(),'ripple-users-'));
  const path = join(dir,'test.sqlite');
  const db = new DatabaseSync(path);
  db.exec('CREATE TABLE users (name TEXT PRIMARY KEY, email TEXT UNIQUE NOT NULL, salt TEXT NOT NULL, password BLOB NOT NULL)');
  const password = 'old-password';
  db.prepare('INSERT INTO users VALUES(?,?,?,?)').run('alice','alice@example.org','salt',scryptSync(password,'salt',64));
  db.close();
  const api = messenger(path).listen(0,'127.0.0.1');
  await once(api,'listening');
  t.after(async () => {
    api.close();
    await once(api,'close');
    rmSync(dir,{recursive:true,force:true});
  });
  async function auth(route,fields) {
    const res = await fetch('http://127.0.0.1:'+api.address().port+'/'+route,{
      method:'POST', headers:{'Content-Type':'application/json'},
      body:JSON.stringify({...fields,password})
    });
    assert.equal(res.status,200);
    return (await res.json()).name;
  }
  assert.equal(await auth('login',{email:'alice@example.org'}),'alice');
  assert.equal(await auth('login',{name:'alice@example.org'}),'alice');
  assert.equal(await auth('login',{name:'ALICE'}),'alice');
  assert.equal(await auth('signup',{name:'bob'}),'bob');
  assert.equal(await auth('signup',{name:'carol'}),'carol');
  const check = new DatabaseSync(path,{readOnly:true});
  assert.equal(check.prepare('SELECT count(*) AS n FROM users WHERE email IS NULL').get().n,2);
  check.close();
});

test('self-deletion requires password and confirmation and removes only related data', async t => {
  const {DatabaseSync} = await import('node:sqlite');
  const {mkdtempSync,rmSync} = await import('node:fs');
  const {tmpdir} = await import('node:os');
  const {join} = await import('node:path');
  const dir = mkdtempSync(join(tmpdir(),'ripple-delete-'));
  const path = join(dir,'test.sqlite');
  const api = messenger(path).listen(0,'127.0.0.1');
  await once(api,'listening');
  t.after(async () => {
    api.close();
    await once(api,'close');
    rmSync(dir,{recursive:true,force:true});
  });
  async function call(route,token,body,status=200) {
    const multipart = body instanceof FormData;
    const res = await fetch('http://127.0.0.1:'+api.address().port+'/'+route,{
      method:body?'POST':'GET',
      headers:{Authorization:'Bearer '+token,...(multipart?{}:{'Content-Type':'application/json'})},
      body:multipart?body:JSON.stringify(body)
    });
    assert.equal(res.status,status,route);
    return res.json();
  }
  const password='test-password';
  const credentials={name:'alice',password};
  const a=(await call('signup',null,credentials)).token;
  const second=(await call('login',null,credentials)).token;
  await call('session',second,{});
  const b=(await call('signup',null,{name:'bob',password})).token;
  const c=(await call('signup',null,{name:'carol',password})).token;
  const photo=new FormData();
  photo.append('file',new Blob([Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGNkYPjPwMDAxMDAwMDAAAALHwEDmIWXfgAAAABJRU5ErkJggg==','base64')]),'pic.png');
  await call('avatar',a,photo);
  for (const token of [a,b,c]) await call('keys',token,{publicKey:publicKey()});
  const attachment=await call('media?peer=bob',a,packet());
  await call('messages?peer=alice',b,{body:sealed()});
  const kept=sealed();
  await call('messages?peer=carol',b,{body:kept});
  await call('block?peer=alice',c,{});
  await call('block?peer=bob',a,{});
  const endpoint='account/delete';
  await call(endpoint,null,{password,confirm:true},401);
  await call(endpoint,a,{password},400);
  await call(endpoint,a,{password:'incorrect',confirm:true},403);
  assert.equal((await call('messages?peer=alice',b)).length,2);
  const unrelated=await call('media?peer=carol',b,packet());
  const fixture=new DatabaseSync(path);
  const root=path+'.media';
  assert.equal(fixture.prepare("SELECT max(expires) AS value FROM sessions WHERE name='alice'").get().value,Number.MAX_SAFE_INTEGER);
  const before=filesIn(root);
  assert.equal(before.length,3);
  const keep=fixture.prepare('SELECT path FROM attachments WHERE message_id=?').get(unrelated.id).path;
  fixture.exec(`
    CREATE TABLE recovery_messages AS SELECT * FROM messages WHERE 0;
    CREATE TABLE recovery_attachments AS SELECT * FROM attachments WHERE 0;
    CREATE TABLE recovery_sessions AS SELECT * FROM sessions;
    CREATE TABLE recovery_blocks AS SELECT * FROM blocks;
    CREATE TABLE recovery_identities AS SELECT * FROM identities;
    CREATE TABLE recovery_avatars AS SELECT * FROM avatars;
    INSERT INTO recovery_messages(id,sender,recipient,body,sent) VALUES
      (${unrelated.id},'missing','alice','received',1),
      (1234,'alice','missing','sent',2),
      (${attachment.id},'bob','missing','unrelated',3);
    INSERT INTO recovery_attachments(message_id,mime,path,bytes) VALUES
      (${unrelated.id},'image/png','archived1',1),(1234,'image/png','archived2',1),
      (${attachment.id},'image/png','archived3',1);
    CREATE TRIGGER fail_delete BEFORE DELETE ON users
      BEGIN SELECT RAISE(ABORT,'test rollback'); END;
  `);
  try {
    await call(endpoint,a,{password,confirm:true},500);
    for (const table of ['messages','attachments','recovery_messages','recovery_attachments']) {
      assert.ok(fixture.prepare('SELECT count(*) AS n FROM '+table).get().n >= 2);
    }
    assert.equal(fixture.prepare('SELECT count(*) AS n FROM retired_names').get().n,0);
    assert.equal(fixture.prepare('SELECT count(*) AS n FROM recovery_messages').get().n,3);
    assert.deepEqual(filesIn(root),before);
    assert.equal(fixture.prepare('SELECT count(*) AS n FROM media_cleanup').get().n,0);
    fixture.exec('DROP TRIGGER fail_delete');
  } finally { fixture.close(); }
  assert.deepEqual(await call(endpoint,a,{name:'bob',password,confirm:true}),{deleted:true});
  for(const token of [a,second]) await call('profile',token,undefined,401);
  await call('login',null,credentials,401);
  await call('signup',null,credentials,409);
  assert.deepEqual(await call('people?q=alice',b),[]);
  assert.deepEqual((await call('profile',c)).blocked,[]);
  await call('media/'+attachment.id,b,undefined,404);
  assert.equal((await call('messages?peer=carol',b))[1].body,kept);
  const db=new DatabaseSync(path,{readOnly:true});
  const values = query => db.prepare(query).all().map(row=>Object.values(row)[0]);
  assert.deepEqual(values('SELECT name FROM users ORDER BY name'),['bob','carol']);
  assert.deepEqual(filesIn(root),[keep]);
  assert.deepEqual(values('SELECT message_id FROM attachments'),[unrelated.id]);
  assert.deepEqual(values('SELECT message_id FROM recovery_attachments'),[attachment.id]);
  assert.deepEqual(values('SELECT body FROM recovery_messages'),['unrelated']);
  assert.deepEqual(values('SELECT sender FROM messages ORDER BY id'),['bob','bob']);
  for (const prefix of ['', 'recovery_']) {
    assert.deepEqual(values('SELECT name FROM '+prefix+'sessions ORDER BY name'),['bob','carol']);
    assert.deepEqual(values('SELECT owner FROM '+prefix+'identities ORDER BY owner'),['bob','carol']);
  }
  for(const table of ['blocks','avatars','recovery_blocks','recovery_avatars']) {
    assert.equal(db.prepare('SELECT count(*) AS n FROM '+table).get().n,0);
  }
  assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[]);
  db.close();
});

test('legacy email migration preserves disconnected records without reassigning them',async t=>{
  const {DatabaseSync}=await import('node:sqlite');
  const {mkdtempSync,rmSync}=await import('node:fs');
  const {tmpdir}=await import('node:os');
  const {join}=await import('node:path');
  const dir=mkdtempSync(join(tmpdir(),'ripple-legacy-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const file=join(dir,'old.sqlite');
  const db=new DatabaseSync(file);
  db.exec(`PRAGMA foreign_keys=OFF;
    CREATE TABLE users(name TEXT PRIMARY KEY,email TEXT UNIQUE NOT NULL,salt TEXT NOT NULL,password BLOB NOT NULL);
    INSERT INTO users VALUES('alice','a@example.org','salt',X'01'),('bob','b@example.org','salt',X'02');
    CREATE TABLE sessions(key TEXT PRIMARY KEY,name TEXT REFERENCES users,expires INTEGER NOT NULL);
    INSERT INTO sessions VALUES('orphan','gone',1),('active','alice',2);
    CREATE TABLE messages(id INTEGER PRIMARY KEY,sender TEXT REFERENCES users,recipient TEXT REFERENCES users,body TEXT NOT NULL,sent INTEGER NOT NULL);
    INSERT INTO messages VALUES(1,'alice','bob','keep',1),(2,'gone','bob','old',2),(3,'alice','gone','archive',3);
    CREATE TABLE attachments(message_id INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,mime TEXT NOT NULL,data BLOB NOT NULL);
    INSERT INTO attachments VALUES(1,'image/png',X'AA'),(2,'image/png',X'BB'),(9,'video/mp4',X'CC');
    CREATE TABLE blocks(owner TEXT REFERENCES users(name),peer TEXT REFERENCES users(name),PRIMARY KEY(owner,peer));
    INSERT INTO blocks VALUES('alice','gone'),('bob','alice');
    CREATE TABLE avatars(owner TEXT PRIMARY KEY REFERENCES users(name),version TEXT NOT NULL,mime TEXT NOT NULL,data BLOB NOT NULL);
    INSERT INTO avatars VALUES('gone','v1','image/png',X'DD');`);
  assert.ok(db.prepare('PRAGMA foreign_key_check').get());
  db.close();
  for(let i=0;i<2;i++){
    const api=messenger(file).listen(0,'127.0.0.1');
    await once(api,'listening');
    api.close();
    await once(api,'close');
  }
  const check=new DatabaseSync(file);
  try {
    const values=query=>check.prepare(query).all().map(row=>Object.values(row)[0]);
    assert.deepEqual(values('PRAGMA foreign_key_check'),[]);
    assert.deepEqual(values('SELECT name FROM users ORDER BY name'),['alice','bob']);
    assert.deepEqual(values('SELECT name FROM sessions'),['alice']);
    assert.deepEqual(values('SELECT name FROM recovery_sessions'),['gone']);
    assert.deepEqual(values('SELECT body FROM messages'),['keep']);
    assert.deepEqual(values('SELECT body FROM recovery_messages ORDER BY id'),['old','archive']);
    const contents = table => values('SELECT path FROM '+table).map(path=>
      readFileSync(join(file+'.media',path)).toString('hex').toUpperCase());
    assert.equal(filesIn(file+'.media').length,4);
    assert.deepEqual(contents('attachments'),['AA']);
    assert.deepEqual(contents('recovery_attachments ORDER BY message_id'),['BB','CC']);
    assert.deepEqual(values('SELECT peer FROM recovery_blocks'),['gone']);
    assert.deepEqual(values('SELECT peer FROM blocks'),['alice']);
    assert.deepEqual(contents('recovery_avatars'),['DD']);
    assert.equal(check.prepare('PRAGMA table_info(users)').all().find(c=>c.name==='email').notnull,0);
  } finally { check.close(); }
});

test('stories enforce the selected audience, unique views, blocks, expiry and deletion', async t => {
  let now = Date.now();
  const {mkdtempSync,rmSync}=await import('node:fs');
  const {tmpdir}=await import('node:os');
  const {join}=await import('node:path');
  const root=mkdtempSync(join(tmpdir(),'ripple-stories-'));
  const api = messenger(':memory:',{storyClock:()=>now,mediaDir:root}).listen(0,'127.0.0.1');
  await once(api,'listening');
  t.after(async()=>{api.close();await once(api,'close');rmSync(root,{recursive:true,force:true});});
  async function call(token,path,data,status=200) {
    const form = data instanceof FormData;
    const res = await fetch('http://127.0.0.1:'+api.address().port+'/'+path,{
      headers:{authorization:'Bearer '+token,...(!form && {'content-type':'application/json'})},
      method:data?'POST':'GET',body:form?data:JSON.stringify(data)
    });
    assert.equal(res.status,status,path);
    return res.headers.get('content-type')==='application/octet-stream' ?
      Buffer.from(await res.arrayBuffer()) : res.json();
  }
  async function account(name) {
    const {token} = await call('','signup',{name,password:'test-pass'});
    await call(token,'keys',{publicKey:publicKey()});
    return token;
  }
  const a=await account('alice'), b=await account('bob'), c=await account('carol');
  const bytes=randomBytes(100);
  async function post(status=200) {
    const form=packet();
    form.set('file',new Blob([bytes]),'sealed.bin');
    const id=randomBytes(16).toString('hex');
    form.set('id',id);
    form.set('meta',randomBytes(80).toString('base64'));
    form.set('keys',JSON.stringify({alice:randomBytes(60).toString('base64'),bob:randomBytes(60).toString('base64')}));
    await call(a,'stories',form,status);
    return 'stories/'+id;
  }
  await post(409);
  await call(a,'messages?peer=bob',{body:sealed()});
  await call(c,'messages?peer=alice',{body:sealed()});
  assert.deepEqual((await call(a,'stories/audience')).map(x=>x.name),['bob','carol']);
  const first=await post();
  assert.deepEqual(await call(c,'stories'),[]);
  await call(c,first,undefined,404);
  await call('',first,undefined,401);
  assert.deepEqual(await call(b,first),bytes);
  await call(b,first+'/viewers',undefined,404);
  await call(b,first+'/delete',{},404);
  assert.deepEqual(await call(a,first+'/viewers'),[]);
  await call(b,first+'/seen',{});
  await call(b,first+'/seen',{});
  assert.deepEqual(await call(a,first+'/viewers'),[{viewer:'bob',viewed:now}]);
  await call(a,first+'/delete',{});
  assert.deepEqual(filesIn(root),[]);
  await call(b,first,undefined,404);
  const second=await post();
  await call(b,'block?peer=alice',{});
  await post(409);
  await call(b,'unblock?peer=alice',{});
  await call(b,second,undefined,404);
  const third=await post();
  now+=86400000;
  assert.deepEqual(await call(a,'stories'),[]);
  await call(b,third,undefined,404);
  const fourth=await post();
  await call(a,'account/delete',{password:'test-pass',confirm:true});
  await call(b,fourth,undefined,404);
  assert.deepEqual(filesIn(root),[]);
});

test('story migration rolls back safely, retries and cleans expired and interrupted files',async t=>{
  const {DatabaseSync}=await import('node:sqlite');
  const {mkdtempSync,rmSync}=await import('node:fs');
  const {tmpdir}=await import('node:os');
  const {join}=await import('node:path');
  const dir=mkdtempSync(join(tmpdir(),'ripple-story-migration-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const file=join(dir,'test.sqlite'), root=join(dir,'external');
  const db=new DatabaseSync(file);
  db.exec(`CREATE TABLE users(name TEXT PRIMARY KEY,email TEXT UNIQUE,salt TEXT NOT NULL,password BLOB NOT NULL);
    INSERT INTO users VALUES('alice',NULL,'salt',X'AA');
    CREATE TABLE stories(id TEXT PRIMARY KEY,owner TEXT REFERENCES users(name) ON DELETE CASCADE,
      created INTEGER,expires INTEGER,meta TEXT,data BLOB NOT NULL);
    INSERT INTO stories VALUES('s','alice',1,1000,'caption',X'000102FF');
    CREATE TABLE story_access(story TEXT REFERENCES stories(id) ON DELETE CASCADE,
      viewer TEXT REFERENCES users(name) ON DELETE CASCADE,wrapped TEXT,viewed INTEGER,PRIMARY KEY(story,viewer));
    INSERT INTO story_access VALUES('s','alice','wrap',NULL);
    CREATE TRIGGER simulate_error BEFORE UPDATE ON stories BEGIN SELECT RAISE(ABORT,'migration failed'); END;`);
  assert.throws(()=>messenger(file,{mediaDir:root}),/migration failed/);
  assert.deepEqual(filesIn(root),[]);
  assert.equal(db.prepare('SELECT hex(data) AS value FROM stories').get().value,'000102FF');
  db.exec('DROP TRIGGER simulate_error');
  async function start(now) {
    const server=messenger(file,{mediaDir:root,storyClock:()=>now}).listen(0,'127.0.0.1');
    await once(server,'listening');
    server.close();
    await once(server,'close');
  }
  await start(500);
  const row=db.prepare('SELECT path,bytes FROM stories').get();
  assert.equal(row.bytes,4);
  assert.deepEqual(readFileSync(join(root,row.path)),Buffer.from([0,1,2,255]));
  assert.equal(db.prepare('SELECT wrapped FROM story_access').get().wrapped,'wrap');
  assert.throws(()=>messenger(file,{mediaDir:join(dir,'wrong')}),/matching folder/);
  const abandoned='a'.repeat(48)+'.bin';
  writeFileSync(join(root,abandoned),'partial');
  db.prepare('INSERT INTO media_cleanup VALUES(?,1)').run(abandoned);
  await start(700);
  assert.deepEqual(filesIn(root),[row.path]);
  await start(1000);
  assert.deepEqual(filesIn(root),[]);
  assert.deepEqual(db.prepare('SELECT * FROM story_access').all(),[]);
  assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[]);
  db.close();
});
