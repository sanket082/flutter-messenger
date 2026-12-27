import {WebSocketServer, WebSocket} from 'ws';
import {createHmac, randomBytes} from 'node:crypto';

function iceServers() {
  const servers = [];
  if (process.env.STUN_URL) servers.push({urls:process.env.STUN_URL});
  const {TURN_URLS, TURN_SECRET} = process.env;
  if (TURN_URLS && TURN_SECRET) {
    const username = Math.floor(Date.now()/1000+7200)+':'+randomBytes(12).toString('hex');
    const credential = createHmac('sha1',TURN_SECRET).update(username).digest('base64');
    servers.push({urls:TURN_URLS.split(',').map(s=>s.trim()), username, credential});
  }
  return servers;
}

export function installCalls(server, {sql, auth, digest, identity, blocked, ringMs=30000}) {
  sql('CREATE TABLE IF NOT EXISTS calls (id TEXT PRIMARY KEY, caller TEXT NOT NULL REFERENCES users(name) ON DELETE CASCADE, callee TEXT NOT NULL REFERENCES users(name) ON DELETE CASCADE, kind TEXT NOT NULL, status TEXT NOT NULL, started INTEGER NOT NULL, connected INTEGER, ended INTEGER, seen INTEGER DEFAULT 0)').run();
  sql('CREATE INDEX IF NOT EXISTS calls_in ON calls(callee,started)').run();
  sql('CREATE INDEX IF NOT EXISTS calls_out ON calls(caller,started)').run();
  // A restarted process cannot resume a peer session.
  sql("UPDATE calls SET status=CASE WHEN connected IS NULL THEN 'missed' ELSE 'ended' END, ended=coalesce(connected,started) WHERE ended IS NULL").run();
  const wss = new WebSocketServer({noServer:true, maxPayload:128*1024, perMessageDeflate:false});
  const active = new Map();
  const sockets = new Set();
  const send = (s,obj) => {
    if (s?.readyState === WebSocket.OPEN) s.send(JSON.stringify(obj));
  };
  const valid = s => s.user && auth(s.key) === s.user;
  function finish(call,reason) {
    if (!call || active.get(call.a.user)!==call) return;
    clearTimeout(call.timer);
    active.delete(call.a.user);
    active.delete(call.peer);
    const status = call.connected ? 'ended' : reason;
    sql('UPDATE calls SET ended=?,status=? WHERE id=?').run(Date.now(),status,call.id);
    for (const s of [call.a,...call.targets]) send(s,{type:'end',id:call.id,reason:status});
  }
  function disconnect(s) {
    sockets.delete(s);
    const c=active.get(s.user);
    if (!c) return;
    if (c.a===s || c.b===s) finish(c,c.b?'failed':'missed');
    else if (c.targets.delete(s) && !c.targets.size) finish(c,'missed');
  }
  function handle(s,m) {
    if (!m || typeof m.type!=='string') return;
    if (!s.user) {
      if (m.type!=='auth' || typeof m.token!=='string' || !/^[a-f0-9]{64}$/.test(m.token))
        return s.close(4001);
      s.key=digest(m.token);
      s.user=auth(s.key);
      s.alerts=m.alerts===true;
      if (!s.user || !identity(s.user)) return s.close(4001);
      sockets.add(s);
      send(s,{type:'ready'});
      return;
    }
    if (!valid(s)) return s.close(4001);
    const {type,id,peer,kind,box}=m;
    if (typeof id!=='string' || !/^[a-f0-9]{32}$/.test(id)) return;
    const reject=reason=>send(s,{type:'end',id,reason});
    const sealed=typeof box==='string' && box.length>=40 && /^[A-Za-z0-9+/]+={0,2}$/.test(box);
    if (type==='invite') {
      if (!sealed || typeof peer!=='string' || peer===s.user || !['voice','video'].includes(kind) ||
          !identity(peer) || blocked(s.user,peer)) return reject('unavailable');
      if (active.has(s.user) || active.has(peer)) return reject('busy');
      const now=Date.now();
      if (now < (s.nextInvite??0)) return reject('busy');
      s.nextInvite=now+1500;
      const targets=new Set([...sockets].filter(t=>t.user===peer && valid(t) && t.readyState===WebSocket.OPEN));
      const inserted=sql("INSERT OR IGNORE INTO calls(id,caller,callee,kind,status,started) VALUES(?,?,?,?,'ringing',?)").run(id,s.user,peer,kind,now);
      if (!inserted.changes) return reject('unavailable');
      const c={id,a:s,peer,targets,kind};
      active.set(s.user,c);
      active.set(peer,c);
      if (!targets.size) return finish(c,'missed');
      c.timer=setTimeout(()=>finish(c,'missed'),ringMs);
      for (const t of targets) send(t,{type,id,kind,peer:s.user,publicKey:identity(s.user),box});
      return;
    }
    const c=active.get(s.user);
    if (!c || c.id!==id || (c.a!==s && !c.targets.has(s))) return;
    if (blocked(c.a.user,c.peer) || !valid(c.a) || (c.b && !valid(c.b))) return finish(c,'failed');
    if (type==='hangup') return finish(c,c.b?'failed':s===c.a?'missed':'declined');
    if (type==='accept' && !c.b && s!==c.a && sealed) {
      c.b=s;
      for (const t of c.targets) if (t!==s) send(t,{type:'end',id,reason:'elsewhere'});
      c.targets=new Set([s]);
      clearTimeout(c.timer);
      c.timer=setTimeout(()=>finish(c,'failed'),45000);
      const ice=iceServers();
      send(s,{type:'accepted',id,ice});
      send(c.a,{type:'accepted',id,ice,box});
      return;
    }
    if (!c.b) return;
    if (type==='connected') {
      if (!c.connected) {
        c.connected=Date.now();
        clearTimeout(c.timer);
        sql("UPDATE calls SET status='active',connected=? WHERE id=?").run(c.connected,id);
      }
      return;
    }
    if (type==='signal' && sealed) send(s===c.a?c.b:c.a,{type,id,box});
  }
  server.on('upgrade',(req,socket,head)=>{
    if (req.url!=='/calls/socket' ||
        (req.headers.origin && req.headers.origin!==(process.env.WEB_ORIGIN??'http://localhost:7357'))) {
      socket.destroy(); return;
    }
    wss.handleUpgrade(req,socket,head,s=>{
      const deadline=setTimeout(()=>{if (!s.user) s.terminate();},8000);
      s.alive=true;
      s.on('pong',()=>{s.alive=true;});
      s.on('message',(raw,binary)=>{
        try {
          if (binary) return s.close(1003);
          handle(s,JSON.parse(raw.toString()));
        } catch {s.close(1008);}
      });
      s.on('error',()=>s.terminate());
      s.on('close',()=>{clearTimeout(deadline);disconnect(s);});
    });
  });
  const heartbeat=setInterval(()=>{
    for (const s of sockets) {
      if (!s.alive || !valid(s)) {s.terminate();continue;}
      s.alive=false;
      s.ping();
    }
  },20000);
  heartbeat.unref();
  server.on('close',()=>{
    clearInterval(heartbeat);
    for (const c of new Set(active.values())) finish(c,'failed');
    for (const s of wss.clients) s.terminate();
    wss.close();
  });
  return {
    message(recipient) {
      for (const s of sockets) {
        if (s.alerts && s.user===recipient && valid(s)) send(s,{type:'message'});
      }
    },
    history(me) {
      return sql('SELECT id,caller,callee,kind,status,started,connected,ended,seen FROM calls WHERE caller=? OR callee=? ORDER BY started DESC LIMIT 100').all(me,me);
    },
    missed(me) {
      return sql("SELECT count(*) AS n FROM calls WHERE callee=? AND seen=0 AND status='missed'").get(me).n;
    },
    seen(me,through) {
      if (Number.isSafeInteger(through)) sql("UPDATE calls SET seen=1 WHERE callee=? AND status='missed' AND ended<=?").run(me,through);
    },
    revoke(me,key) {
      for (const s of sockets) if (s.user===me && (!key || s.key===key)) {
        disconnect(s); s.close(4001);
      }
    },
    block(me,peer) {
      const c=active.get(me);
      if (c && active.get(peer)===c) finish(c,'failed');
    }
  };
}
