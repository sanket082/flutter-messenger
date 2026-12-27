import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {randomBytes} from 'node:crypto';
import {WebSocket} from 'ws';
import {messenger} from './api.mjs';

test('authenticated calls, history, busy, timeout, blocks and account removal',async t=>{
  const server=messenger(':memory:',{ringMs:650}).listen(0,'127.0.0.1');
  await once(server,'listening');
  const base='http://127.0.0.1:'+server.address().port+'/';
  const sockets=[];
  t.after(async()=>{
    for(const socket of sockets) socket.terminate();
    server.close();
    await once(server,'close');
  });
  async function request(path,token,body){
    const r=await fetch(base+path,{headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},
      method:body?'POST':'GET',body:JSON.stringify(body)});
    assert.equal(r.status,200,path);
    return r.json();
  }
  async function user(name){
    const {token}=await request('signup','',{name,password:'testpass'});
    await request('keys',token,{publicKey:randomBytes(32).toString('base64')});
    return token;
  }
  async function socket(token,alerts=false){
    const ws=new WebSocket(base.replace('http','ws')+'calls/socket');
    sockets.push(ws);
    const queue=[],listeners=[];
    ws.on('message',data=>{
      const message=JSON.parse(data);
      if(listeners.length) listeners.shift()(message); else queue.push(message);
    });
    ws.put=m=>ws.send(JSON.stringify(m));
    ws.get=async type=>{
      const msg=queue.shift()??await new Promise((resolve,reject)=>{
        const timeout=setTimeout(()=>reject(Error('Missing event '+type)),3000);
        listeners.push(value=>{clearTimeout(timeout);resolve(value);});
      });
      assert.equal(msg.type,type);
      return msg;
    };
    await once(ws,'open');
    ws.put({type:'auth',token,alerts});
    return ws;
  }
  const bad=await socket('bad');
  assert.equal((await once(bad,'close'))[0],4001);
  const alice=await user('alice'),bob=await user('bob'),cara=await user('cara');
  const a=await socket(alice),b=await socket(bob,true),c=await socket(cara);
  for(const s of [a,b,c]) await s.get('ready');
  const box=randomBytes(64).toString('base64');
  const body='e1.'+box;
  await request('messages?peer=bob',alice,{body});
  assert.deepEqual(await b.get('message'),{type:'message'});
  const form=new FormData();
  form.append('body',body);
  form.append('file',new Blob([randomBytes(80)]),'sealed.bin');
  const upload=await fetch(base+'media?peer=bob',{method:'POST',headers:{Authorization:'Bearer '+alice},body:form});
  assert.equal(upload.status,200);
  assert.deepEqual(await b.get('message'),{type:'message'});
  function invite(s,peer){
    const id=randomBytes(16).toString('hex');
    s.put({type:'invite',kind:'video',id,peer,box,caller:'impostor'});
    return id;
  }
  const id=invite(a,'bob');
  assert.equal((await b.get('invite')).peer,'alice');
  invite(c,'bob');
  assert.equal((await c.get('end')).reason,'busy');
  c.put({type:'hangup',id});
  b.put({type:'accept',id,box});
  await a.get('accepted'); await b.get('accepted');
  a.put({type:'signal',id,box});
  assert.equal((await b.get('signal')).box,box);
  b.put({type:'connected',id});
  b.put({type:'hangup',id});
  assert.equal((await a.get('end')).reason,'ended');
  await b.get('end');
  assert.deepEqual(await request('calls',cara),[]);
  assert.ok((await request('calls',bob))[0].connected);
  invite(c,'alice');
  await a.get('invite');
  await a.get('end'); await c.get('end');
  assert.equal((await request('calls/missed',alice)).count,1);
  await request('calls/seen',alice,{through:Date.now()});
  assert.equal((await request('calls/missed',alice)).count,0);
  const second=invite(b,'alice');
  assert.equal((await a.get('invite')).id,second);
  await request('block?peer=bob',alice,{});
  await a.get('end'); await b.get('end');
  invite(b,'alice');
  assert.equal((await b.get('end')).reason,'unavailable');
  await request('account/delete',alice,{password:'testpass',confirm:true});
  assert.deepEqual(await request('calls',bob),[]);
  await request('logout',cara,{});
});
