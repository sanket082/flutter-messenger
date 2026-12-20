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
  const signup=(name,email=name+'@example.org',status=200)=>
    call('signup',null,{name,email,password:'test-pass'},status);
  const a=(await signup('Alice')).token;
  const b=(await signup('bob')).token;
  const c=(await signup('carol')).token;
  await signup('alice','other@example.org',409);
  await signup('dave','alice@example.org',409);
  await signup('!','bad',400);
  await call('login',null,{email:'alice@example.org',password:'incorrect'},401);
  await call('people?q=b',null,undefined,401);
  assert.deepEqual(await call('people?q=@B',a),[{name:'bob'}]);
  assert.deepEqual(await call('people?q=a',a),[]);
  const chat='messages?peer=bob';
  await call(chat,a,{body:'  '},400);
  await call('messages?peer=alice',a,{body:'self'},404);
  const first=await call(chat,a,{body:'hello',sender:'carol'});
  assert.equal(first.sender,'alice');
  const reply=await call('messages?peer=alice',b,{body:'hey'});
  assert.deepEqual(await call(chat,a),[reply,first]);
  assert.deepEqual(await call(chat+'&before='+reply.id,a),[first]);
  assert.equal((await call('inbox',b))[0].name,'alice');
  assert.deepEqual(await call(chat,c),[]);
  assert.deepEqual(await call('inbox',c),[]);
  await call('logout',a,{});
  await call(chat,a,undefined,401);
  const again=await call('login',null,{email:'alice@example.org',password:'test-pass'});
  assert.deepEqual(await call(chat,again.token),[reply,first]);
});
