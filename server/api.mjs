import { createServer } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import { randomBytes, scrypt, timingSafeEqual, createHash } from 'node:crypto';
import { promisify } from 'node:util';

const derive = promisify(scrypt);
const digest = token => createHash('sha256').update(token).digest('hex');
const fail = (status, message) => { throw Object.assign(new Error(message), {status}); };

async function readBytes(req, limit) {
  if (Number(req.headers['content-length']) > limit) fail(413, 'Request too large.');
  const chunks = [];
  let size = 0;
  for await (const data of req) {
    size += data.length;
    if (size > limit) fail(413, 'Request too large.');
    chunks.push(data);
  }
  return Buffer.concat(chunks);
}

async function readBody(req) {
  if (req.headers['content-type']?.split(';')[0] !== 'application/json')
    fail(415, 'Expected JSON.');
  const bytes = await readBytes(req, 16384);
  try {
    const value = JSON.parse(bytes.toString());
    if (value && typeof value === 'object' && !Array.isArray(value)) return value;
  } catch {}
  fail(400, 'Invalid JSON.');
}

const MiB = 1024 * 1024;

// Classify by container signature, never by the supplied filename or MIME type.
function mediaType(data) {
  const at = (offset, text) => data.toString('latin1', offset, offset + text.length) === text;
  if (data.length < 16) return null;
  if (at(0, '\x89PNG\r\n\x1a\n') && at(12,'IHDR')) return 'image/png';
  if (at(0, '\xff\xd8\xff') && at(data.length - 2, '\xff\xd9')) return 'image/jpeg';
  if (at(0,'RIFF') && at(8,'WEBP') && at(12,'VP8')) return 'image/webp';
  if (at(4,'ftyp') && /^(isom|iso[2-9]|mp4[12]|avc1|M4V |dash)$/.test(data.toString('latin1',8,12)))
    return 'video/mp4';
  if (at(0,'\x1a\x45\xdf\xa3') && data.subarray(0,128).includes('webm')) return 'video/webm';
  return null;
}

async function readMedia(req) {
  const bytes = await readBytes(req, 25 * MiB + 16384);
  let form;
  try {
    form = await new Response(bytes, {headers: {'content-type': req.headers['content-type']}}).formData();
  } catch {
    fail(400, 'Invalid upload.');
  }
  const file = form.get('file');
  const caption = form.get('body') ?? '';
  if (!(file instanceof File) || form.getAll('file').length !== 1)
    fail(400, 'Choose one file.');
  if (typeof caption !== 'string' || caption.trim().length > 2000)
    fail(400, 'Caption too long.');
  const data = Buffer.from(await file.arrayBuffer());
  const mime = mediaType(data);
  if (!mime) fail(415, 'Choose a JPEG, PNG, WebP, MP4 or WebM file.');
  const image = mime.startsWith('image/');
  if (data.length > (image ? 8 : 25) * MiB)
    fail(413, image ? 'Images must be 8 MiB or smaller.' : 'Videos must be 25 MiB or smaller.');
  return {body: caption.trim(), mime, data};
}

export function messenger(file = 'ripple.sqlite') {
  const db = new DatabaseSync(file);
  db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL;');
  db.exec([
    'CREATE TABLE IF NOT EXISTS users (name TEXT PRIMARY KEY, email TEXT UNIQUE NOT NULL, salt TEXT NOT NULL, password BLOB NOT NULL)',
    'CREATE TABLE IF NOT EXISTS sessions (key TEXT PRIMARY KEY, name TEXT REFERENCES users, expires INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, sender TEXT REFERENCES users, recipient TEXT REFERENCES users, body TEXT NOT NULL, sent INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS attachments (message_id INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE, mime TEXT NOT NULL, data BLOB NOT NULL)',
    'CREATE INDEX IF NOT EXISTS outgoing ON messages(sender,recipient,id)',
    'CREATE INDEX IF NOT EXISTS incoming ON messages(recipient,sender,id)'
  ].join(';'));
  const sql = query => db.prepare(query);
  const limits = new Map();
  let uploads = 0;
  async function route(req) {
    const url = new URL(req.url, 'http://localhost');
    const path = req.method + ' ' + url.pathname;
    if (path === 'POST /signup' || path === 'POST /login') {
      const now = Date.now();
      for (const [ip, entry] of limits) if (entry.until <= now) limits.delete(ip);
      const ip = req.socket.remoteAddress;
      const entry = limits.get(ip) ?? {count: 0, until: now + 60000};
      limits.set(ip, entry);
      if (++entry.count > 20) fail(429, 'Try again in a minute.');
      const input = await readBody(req);
      const email = String(input.email ?? '').trim().toLowerCase();
      const password = input.password;
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254)
        fail(400, 'Enter a valid email address.');
      if (typeof password !== 'string' || password.length < 8 || password.length > 128)
        fail(400, 'Use 8–128 characters for your password.');
      let name;
      if (path === 'POST /signup') {
        name = typeof input.name === 'string' ? input.name.trim().toLowerCase() : '';
        if (!/^[a-z0-9_]{3,24}$/.test(name)) fail(400, 'Use 3–24 letters, digits or underscores.');
        const salt = randomBytes(16).toString('hex');
        const hash = await derive(password, salt, 64);
        if (!sql('INSERT OR IGNORE INTO users VALUES(?,?,?,?)').run(name,email,salt,hash).changes)
          fail(409, 'Email or username already in use.');
      } else {
        const user = sql('SELECT * FROM users WHERE email=?').get(email);
        const hash = await derive(password, user?.salt ?? 'unknown', 64);
        if (!user || !timingSafeEqual(hash,user.password)) fail(401, 'Incorrect email or password.');
        name = user.name;
      }
      const token = randomBytes(32).toString('hex');
      sql('DELETE FROM sessions WHERE expires<=?').run(now);
      sql('INSERT INTO sessions VALUES(?,?,?)').run(digest(token),name,now+86400000);
      return {name, token};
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
      return sql(`WITH mine AS (
        SELECT *, CASE WHEN sender=? THEN recipient ELSE sender END AS name
        FROM messages WHERE sender=? OR recipient=?
      ) SELECT name,body,sent,sender,mime FROM mine
        LEFT JOIN attachments ON message_id=id
        WHERE id IN (SELECT max(id) FROM mine GROUP BY name) ORDER BY id DESC`).all(me,me,me);
    }
    if (req.method === 'GET' && /^\/media\/[0-9]+$/.test(url.pathname)) {
      const file = sql(`SELECT mime,data FROM messages JOIN attachments ON message_id=id
        WHERE id=? AND (sender=? OR recipient=?)`).get(url.pathname.slice(7),me,me);
      if (!file) fail(404, 'Attachment unavailable.');
      return file;
    }
    const peer = url.searchParams.get('peer');
    if (!peer || peer === me || !sql('SELECT 1 FROM users WHERE name=?').get(peer))
      fail(404,'User not found.');
    if (path === 'GET /messages') {
      const before = Number(url.searchParams.get('before') ?? Number.MAX_SAFE_INTEGER);
      if (!Number.isSafeInteger(before)) fail(400,'Invalid cursor.');
      return sql('SELECT id,sender,body,sent,mime,length(data) AS bytes FROM messages LEFT JOIN attachments ON message_id=id WHERE id<? AND ((sender=? AND recipient=?) OR (sender=? AND recipient=?)) ORDER BY id DESC LIMIT 50').all(before,me,peer,peer,me);
    }
    if (path === 'POST /media') {
      if (!req.headers['content-type']?.startsWith('multipart/form-data;'))
        fail(415, 'Expected a file upload.');
      if (uploads >= 3) fail(503, 'Server busy. Please retry.');
      uploads++;
      try {
        const {body,mime,data} = await readMedia(req);
        const sent = Date.now();
        db.exec('BEGIN');
        try {
          const {lastInsertRowid:id} = sql('INSERT INTO messages(sender,recipient,body,sent) VALUES(?,?,?,?)').run(me,peer,body,sent);
          sql('INSERT INTO attachments VALUES(?,?,?)').run(id,mime,data);
          db.exec('COMMIT');
          return {id,sender:me,body,sent,mime,bytes:data.length};
        } catch (err) {
          db.exec('ROLLBACK');
          throw err;
        }
      } finally {
        uploads--;
      }
    }
    if (path === 'POST /messages') {
      const input = await readBody(req);
      const body = typeof input.body === 'string' ? input.body.trim() : '';
      if (!body || body.length > 2000) fail(400,'Enter 1–2000 characters.');
      const sent = Date.now();
      const {lastInsertRowid:id} = sql('INSERT INTO messages(sender,recipient,body,sent) VALUES(?,?,?,?)').run(me,peer,body,sent);
      return {id,sender:me,body,sent,mime:null,bytes:null};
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
      const result = await route(req);
      if (result.data instanceof Uint8Array) {
        res.setHeader('Content-Type',result.mime);
        res.setHeader('X-Content-Type-Options','nosniff');
        res.setHeader('Content-Security-Policy',"default-src 'none'; sandbox");
        res.end(result.data);
      } else {
        res.end(JSON.stringify(result));
      }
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
