import { createServer } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import { sendCode } from "./mail.mjs";
import { randomInt, randomBytes, scrypt, timingSafeEqual, createHash } from 'node:crypto';
import { promisify } from 'node:util';

const derive = promisify(scrypt);
const digest = token => createHash('sha256').update(token).digest('hex');
const fail = (status, message) => { throw Object.assign(new Error(message), {status}); };

async function readBody(req) {
  if (req.headers['content-type']?.split(';')[0] !== 'application/json')
    fail(415, 'Expected JSON.');
  const chunks = [];
  let size = 0;
  for await (const data of req) {
    size += data.length;
    if (size > 16384) fail(413, 'Request too large.');
    chunks.push(data);
  }
  try {
    const value = JSON.parse(Buffer.concat(chunks).toString());
    if (value && typeof value === 'object' && !Array.isArray(value)) return value;
  } catch {}
  fail(400, 'Invalid JSON.');
}

export function messenger(file = 'ripple.sqlite', {deliver = sendCode, clock = Date.now} = {}) {
  const db = new DatabaseSync(file);
  db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL;');
  db.exec([
    'CREATE TABLE IF NOT EXISTS users (name TEXT PRIMARY KEY, email TEXT UNIQUE NOT NULL, salt TEXT NOT NULL, password BLOB NOT NULL)',
    'CREATE TABLE IF NOT EXISTS sessions (key TEXT PRIMARY KEY, name TEXT REFERENCES users, expires INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, sender TEXT REFERENCES users, recipient TEXT REFERENCES users, body TEXT NOT NULL, sent INTEGER NOT NULL)',
    'CREATE INDEX IF NOT EXISTS outgoing ON messages(sender,recipient,id)',
    'CREATE INDEX IF NOT EXISTS incoming ON messages(recipient,sender,id)'
  ].join(';'));
  const sql = query => db.prepare(query);
  const limits = new Map();
  // Challenges are scoped to this server process. Restarting invalidates them.
  const pending = new Map();
  const sending = new Set();
  function session(name) {
    const now = Date.now();
    const token = randomBytes(32).toString('hex');
    sql('DELETE FROM sessions WHERE expires<=?').run(now);
    sql('INSERT INTO sessions VALUES(?,?,?)').run(digest(token),name,now+86400000);
    return {name, token};
  }

  async function route(req) {
    const url = new URL(req.url, 'http://localhost');
    const path = req.method + ' ' + url.pathname;
    if (['POST /signup', 'POST /login', 'POST /verify'].includes(path)) {
      const now = Date.now();
      for (const [ip, entry] of limits) if (entry.until <= now) limits.delete(ip);
      const ip = req.socket.remoteAddress;
      const entry = limits.get(ip) ?? {count: 0, until: now + 60000};
      limits.set(ip, entry);
      if (++entry.count > 20) fail(429, 'Try again in a minute.');
      const input = await readBody(req);
      const email = typeof input.email === 'string' ? input.email.trim().toLowerCase() : '';
      for (const [address, item] of pending) {
        if (item.expires <= clock()) pending.delete(address);
      }
      if (path === 'POST /verify') {
        const item = pending.get(email);
        if (!item || item.id !== input.challenge || !item.attempts)
          fail(400, 'Code expired or invalid. Request a new code.');
        if (typeof input.code !== 'string' || !/^\d{6}$/.test(input.code) ||
            !timingSafeEqual(Buffer.from(digest(item.id + input.code)), Buffer.from(item.proof))) {
          if (--item.attempts === 0) fail(429, 'Too many attempts. Request a new code.');
          fail(400, 'Incorrect code. Check your email and try again.');
        }
        pending.delete(email);
        if (!sql('INSERT OR IGNORE INTO users VALUES(?,?,?,?)').run(
            item.name, email, item.salt, item.hash).changes)
          fail(409, 'Account details already in use. Go back to edit or sign in.');
        return session(item.name);
      }
      const password = input.password;
      if ((!/^[a-z0-9.!#$%&'*+/=?^_~-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+$/.test(email) && path === 'POST /signup') || !email || email.length > 254)
        fail(400, 'Enter a valid email address.');
      if (typeof password !== 'string' || password.length < 8 || password.length > 128)
        fail(400, 'Use 8–128 characters for your password.');
      let name;
      if (path === 'POST /signup') {
        name = typeof input.name === 'string' ? input.name.trim().toLowerCase() : '';
        if (!/^[a-z0-9_]{3,24}$/.test(name)) fail(400, 'Use 3–24 letters, digits or underscores.');
        if (sql('SELECT 1 FROM users WHERE name=? OR email=?').get(name,email))
          fail(409, 'Email or username already in use.');
        if (sending.has(email) || pending.get(email)?.retryAt > clock())
          fail(429, 'Wait 60 seconds between requests for a code.');
        sending.add(email);
        try {
          const salt = randomBytes(16).toString('hex');
          const hash = await derive(password, salt, 64);
          const id = randomBytes(32).toString('hex');
          const code = String(randomInt(1000000)).padStart(6, '0');
          try {
            await deliver(email, code);
          } catch {
            fail(503, 'Unable to send the code. Try later or contact the administrator.');
          }
          const sent = clock();
          pending.set(email, {id, name, salt, hash, proof: digest(id + code),
            attempts: 5, retryAt: sent + 60000, expires: sent + 600000});
          return {challenge: id};
        } finally {
          sending.delete(email);
        }
      } else {
        const user = sql('SELECT * FROM users WHERE email=?').get(email);
        const hash = await derive(password, user?.salt ?? 'unknown', 64);
        if (!user || !timingSafeEqual(hash,user.password)) fail(401, 'Incorrect email or password.');
        name = user.name;
      }
      return session(name);
    }
    const key = digest(/^Bearer ([a-f0-9]{64})$/.exec(req.headers.authorization)?.[1] ?? '');
    const me = sql('SELECT name FROM sessions WHERE key=? AND expires>?').get(key,Date.now())?.name;
    if (!me) fail(401, 'Please sign in again.');
    if (path === 'POST /logout') {
      sql('DELETE FROM sessions WHERE key=?').run(key);
      return {};
    }
    if (path === 'GET /people') {
      const q = (url.searchParams.get('q') ?? '').trim().toLowerCase().replace(/^@/,'');
      if (!/^[a-z0-9_]{1,24}$/.test(q)) return [];
      return sql('SELECT name FROM users WHERE name GLOB ? AND name<>? ORDER BY name LIMIT 25').all(q+'*',me);
    }
    if (path === 'GET /inbox') {
      return sql('WITH mine AS (SELECT *, CASE WHEN sender=? THEN recipient ELSE sender END AS name FROM messages WHERE sender=? OR recipient=?) SELECT name,body,sent,sender FROM mine WHERE id IN (SELECT max(id) FROM mine GROUP BY name) ORDER BY id DESC').all(me,me,me);
    }
    const peer = url.searchParams.get('peer');
    if (!peer || peer === me || !sql('SELECT 1 FROM users WHERE name=?').get(peer))
      fail(404,'User not found.');
    if (path === 'GET /messages') {
      const before = Number(url.searchParams.get('before') ?? Number.MAX_SAFE_INTEGER);
      if (!Number.isSafeInteger(before)) fail(400,'Invalid cursor.');
      return sql('SELECT id,sender,body,sent FROM messages WHERE id<? AND ((sender=? AND recipient=?) OR (sender=? AND recipient=?)) ORDER BY id DESC LIMIT 50').all(before,me,peer,peer,me);
    }
    if (path === 'POST /messages') {
      const input = await readBody(req);
      const body = typeof input.body === 'string' ? input.body.trim() : '';
      if (!body || body.length > 2000) fail(400,'Enter 1–2000 characters.');
      const sent = Date.now();
      const {lastInsertRowid:id} = sql('INSERT INTO messages(sender,recipient,body,sent) VALUES(?,?,?,?)').run(me,peer,body,sent);
      return {id,sender:me,body,sent};
    }
    fail(404,'Unknown endpoint.');
  }
  const server = createServer(async (req,res) => {
    const origin = req.headers.origin;
    if (origin === (process.env.WEB_ORIGIN ?? 'http://localhost:7357')) {
      res.setHeader('Access-Control-Allow-Origin',origin);
      res.setHeader('Access-Control-Allow-Headers','Authorization, Content-Type');
      res.setHeader('Access-Control-Allow-Methods','GET, POST, OPTIONS');
    }
    if (req.method === 'OPTIONS') return res.writeHead(204).end();
    res.setHeader('Content-Type','application/json');
    res.setHeader('Cache-Control','no-store');
    try {
      res.end(JSON.stringify(await route(req)));
    } catch (err) {
      res.statusCode = err.status ?? 500;
      res.end(JSON.stringify({error:err.status ? err.message : 'Server error.'}));
    }
  });
  server.on('close',()=>db.close());
  return server;
}

if (import.meta.main) {
  messenger().listen(8787,'127.0.0.1',()=>console.log('Ripple API on http://127.0.0.1:8787'));
}
