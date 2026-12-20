import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {messenger} from './api.mjs';

async function fixture(t,options){
  const api=messenger(':memory:',options).listen(0,'127.0.0.1');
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
  return call;
}

test('accounts, search, private conversations and session revocation',async t=>{
  let code;
  const call = await fixture(t,{deliver:async (_,value)=>{code=value;}});
  async function signup(name,email=name+'@example.org',status=200) {
    const {challenge}=await call('signup',null,{name,email,password:'test-pass'},status);
    if (challenge) return call('verify',null,{email,challenge,code});
  }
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

test('pending registration, expiration, attempts, resend and replay',async t=>{
  let now=0;
  const mail=[];
  const call=await fixture(t,{clock:()=>now,deliver:async (to,code)=>mail.push({to,code})});
  const email='new@example.org';
  const input={name:'new_user',email,password:'password'};
  const start=(status=200)=>call('signup',null,input,status);
  const verify=(pending,code,status)=>call('verify',null,{...pending,email,code},status);
  const first=await start();
  assert.deepEqual(Object.keys(first),['challenge']);
  assert.equal(mail[0].to,email);
  assert.match(mail[0].code,/^\d{6}$/);
  await call('login',null,input,401);
  await start(429);
  now+=61000;
  const second=await start();
  await verify(first,mail[0].code,400);
  const wrong=mail[1].code==='000000'?'999999':'000000';
  for(let i=1;i<=5;i++) await verify(second,wrong,i===5?429:400);
  await verify(second,mail[1].code,400);
  now+=61000;
  const third=await start();
  now+=600001;
  await verify(third,mail[2].code,400);
  const last=await start();
  assert.ok((await verify(last,mail[3].code,200)).token);
  await verify(last,mail[3].code,400);
});

test('mail failure leaves no account and allows retry',async t=>{
  let failed=true;
  const call=await fixture(t,{deliver:async ()=>{if(failed) throw Error('offline');}});
  const input={name:'new_user',email:'new@example.org',password:'password'};
  await call('signup',null,input,503);
  await call('login',null,input,401);
  failed=false;
  assert.ok((await call('signup',null,input)).challenge);
});

test('mail provider request and failure handling',async ()=>{
  const {sendCode}=await import('./mail.mjs');
  const env={EMAIL_FROM:'sender@example.org',RESEND_API_KEY:'test'};
  await sendCode('new@example.org','012345',env,async (url,options)=>{
    assert.equal(url,'https://api.resend.com/emails');
    assert.equal(options.headers.Authorization,'Bearer test');
    const body=JSON.parse(options.body);
    assert.deepEqual(body.to,['new@example.org']);
    assert.match(body.text,/012345/);
    return Response.json({id:'test'});
  });
  await assert.rejects(sendCode('new@example.org','012345',env,async()=>new Response('',{status:403})));
  await assert.rejects(sendCode('new@example.org','012345',{RIPPLE_DEV_CODES:'1',NODE_ENV:'production'}));
});
