import {mediaStore} from './media.mjs';
import {installStories} from './stories.mjs';
import {installCalls} from './calls.mjs';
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

function envelope(body) {
  if (typeof body !== 'string' || body.length > 15000 ||
      !/^e1\.[A-Za-z0-9+/]+={0,2}$/.test(body) ||
      Buffer.from(body.slice(3),'base64').length < 30)
    fail(400,'Encrypted message required. Update Ripple.');
  return body;
}

async function readMedia(req, avatar = false, story = false) {
  const bytes = await readBytes(req, (avatar ? 2 : 25) * MiB + (story ? 65536 : 16384));
  let form;
  try {
    form = await new Response(bytes, {headers: {'content-type': req.headers['content-type']}}).formData();
  } catch {
    fail(400, 'Invalid upload.');
  }
  const file = form.get('file');
  if (!(file instanceof File) || form.getAll('file').length !== 1)
    fail(400, 'Choose one file.');
  const data = Buffer.from(await file.arrayBuffer());
  if (avatar) {
    const mime = mediaType(data);
    if (!mime?.startsWith('image/')) fail(415,'Choose a JPEG, PNG or WebP image.');
    if (data.length > 2 * MiB) fail(413,'Image exceeds 2 MiB.');
    return {mime,data};
  }
  if (file.name !== 'sealed.bin' || data.length < 29)
    fail(415,'Encrypted attachment required.');
  if (data.length > 25 * MiB + 28) fail(413,'File exceeds 25 MiB.');
  if (story) return {form,data};
  return {body:envelope(form.get('body')), mime:'application/octet-stream', data, filename:null};
}

// Only archive violations that already existed before the users table rebuild.
// Keep their original columns and values, including BLOBs, out of active queries.
// In particular, a new user must never inherit an orphaned session or chat.
function archiveLegacyOrphans(db) {
  const issues = db.prepare(`SELECT "table" AS child, parent, count(*) AS total
    FROM pragma_foreign_key_check GROUP BY "table", parent`).all();
  if (!issues.length) return [];
  const parents = new Map([
    ['sessions','users'], ['messages','users'], ['avatars','users'],
    ['blocks','users'], ['identities','users'], ['attachments','messages']
  ]);
  for (const {child,parent} of issues) {
    if (parents.get(child) !== parent)
      throw new Error('Unexpected foreign key violation in '+child+' referencing '+parent+'. Migration cancelled.');
  }
  const archive = [];
  function move(table, condition) {
    // Both identifiers and conditions are fixed by the application.
    const count = db.prepare('SELECT count(*) AS n FROM '+table+' WHERE '+condition).get().n;
    if (!count) return;
    const target = 'recovery_'+table;
    db.exec('CREATE TABLE '+target+' AS SELECT * FROM '+table+' WHERE '+condition);
    const copied = db.prepare('SELECT count(*) AS n FROM '+target).get().n;
    if (copied !== count || db.prepare('DELETE FROM '+table+' WHERE '+condition).run().changes !== count)
      throw new Error('Could not preserve all records from '+table);
    archive.push(target+' ('+count+')');
  }
  // Capture attachments whose parent is missing or is itself being archived.
  const missing = column => '('+column+' IS NOT NULL AND NOT EXISTS (SELECT 1 FROM users u WHERE u.name='+column+'))';
  const orphanMessage = missing('messages.sender')+' OR '+missing('messages.recipient');
  move('attachments','NOT EXISTS (SELECT 1 FROM messages WHERE messages.id=attachments.message_id AND NOT ('+orphanMessage+'))');
  move('messages',orphanMessage);
  move('sessions',missing('sessions.name'));
  move('avatars',missing('avatars.owner'));
  move('blocks',missing('blocks.owner')+' OR '+missing('blocks.peer'));
  if (issues.some(row => row.child === 'identities')) move('identities',missing('identities.owner'));
  return archive;
}

export function messenger(file = 'ripple.sqlite', {ringMs, storyClock = Date.now, mediaDir = file === ":memory:" ? undefined : process.env.MEDIA_DIR} = {}) {
  const db = new DatabaseSync(file);
  db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL;');
  db.exec([
    'CREATE TABLE IF NOT EXISTS users (name TEXT PRIMARY KEY, email TEXT UNIQUE, salt TEXT NOT NULL, password BLOB NOT NULL)',
    'CREATE TABLE IF NOT EXISTS retired_names (digest TEXT PRIMARY KEY)',
    'CREATE TABLE IF NOT EXISTS sessions (key TEXT PRIMARY KEY, name TEXT REFERENCES users, expires INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, sender TEXT REFERENCES users, recipient TEXT REFERENCES users, body TEXT NOT NULL, sent INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS attachments (message_id INTEGER PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE, mime TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS avatars (owner TEXT PRIMARY KEY REFERENCES users(name), version TEXT NOT NULL, mime TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL)',
    'CREATE TABLE IF NOT EXISTS blocks (owner TEXT REFERENCES users(name), peer TEXT REFERENCES users(name), PRIMARY KEY(owner,peer), CHECK(owner<>peer))',
    'CREATE INDEX IF NOT EXISTS outgoing ON messages(sender,recipient,id)',
    'CREATE INDEX IF NOT EXISTS incoming ON messages(recipient,sender,id)'
  ].join(';'));
  const sql = query => db.prepare(query);
  // Older installations required an email. Preserve existing identifiers and
  // foreign keys while allowing multiple accounts with NULL email.
  if (sql('PRAGMA table_info(users)').all().some(c => c.name === 'email' && c.notnull)) {
    db.exec('PRAGMA foreign_keys=OFF');
    try {
      db.exec('BEGIN IMMEDIATE');
      const archive = archiveLegacyOrphans(db);
      db.exec(`CREATE TABLE users_new (name TEXT PRIMARY KEY, email TEXT UNIQUE, salt TEXT NOT NULL, password BLOB NOT NULL);
        INSERT INTO users_new(name,email,salt,password) SELECT name,email,salt,password FROM users;
        DROP TABLE users;
        ALTER TABLE users_new RENAME TO users;`);
      const violation = sql('PRAGMA foreign_key_check').get();
      if (violation) throw new Error('Migration rolled back. Invalid reference in '+violation.table+' to '+violation.parent);
      db.exec('COMMIT');
      if (archive.length) console.warn('Preserved disconnected records in SQLite recovery tables:',archive.join(', '));
    } catch (error) {
      if (db.isTransaction) db.exec('ROLLBACK');
      throw error;
    } finally {
      db.exec('PRAGMA foreign_keys=ON');
    }
  }
  if (!sql('PRAGMA table_info(attachments)').all().some(c => c.name === 'filename')) {
    db.exec('ALTER TABLE attachments ADD COLUMN filename TEXT');
  }
  db.exec('CREATE TABLE IF NOT EXISTS identities (owner TEXT PRIMARY KEY REFERENCES users(name) ON DELETE CASCADE, public_key TEXT UNIQUE NOT NULL)');
  if (!sql('PRAGMA table_info(messages)').all().some(c => c.name === 'encrypted')) {
    db.exec('ALTER TABLE messages ADD COLUMN encrypted INTEGER NOT NULL DEFAULT 0');
  }
  const identity = name => sql('SELECT public_key FROM identities WHERE owner=?').get(name)?.public_key ?? null;
  function status(me, peer) {
    const blocked = !!sql('SELECT 1 FROM blocks WHERE owner=? AND peer=?').get(me,peer);
    const unavailable = blocked || !!sql('SELECT 1 FROM blocks WHERE owner=? AND peer=?').get(peer,me);
    const avatar = unavailable ? null : sql('SELECT version FROM avatars WHERE owner=?').get(peer)?.version ?? null;
    return {blocked, unavailable, avatar};
  }
  function requireOpen(me, peer) {
    if (status(me,peer).unavailable) fail(403, 'Messaging is unavailable for this conversation.');
  }
  function decorate(me, items) {
    return items.map(item => {
      const {avatar, blocked} = status(me,item.name);
      return {...item, ...(avatar && {avatar}), ...(blocked && {blocked})};
    });
  }
  // Run inside the authenticated deletion transaction. Recovery tables have
  // no foreign keys and can reuse the same IDs as unrelated live messages.
  function removeAccountData(name) {
    const tables = new Set(sql("SELECT name FROM sqlite_schema WHERE type='table'").all().map(r=>r.name));
    for (const prefix of ['', 'recovery_']) {
      const messages = prefix+'messages';
      const attachments = prefix+'attachments';
      const related = 'sender=? OR recipient=?';
      if (tables.has(messages)) {
        if (tables.has(attachments)) {
          sql('DELETE FROM '+attachments+' WHERE message_id IN (SELECT id FROM '+messages+
              ' WHERE '+related+')').run(name,name);
        }
        sql('DELETE FROM '+messages+' WHERE '+related).run(name,name);
      }
      for (const [table,column] of [['sessions','name'],['avatars','owner'],['identities','owner']]) {
        if (tables.has(prefix+table)) {
          sql('DELETE FROM '+prefix+table+' WHERE '+column+'=?').run(name);
        }
      }
      if (tables.has(prefix+'blocks')) {
        sql('DELETE FROM '+prefix+'blocks WHERE owner=? OR peer=?').run(name,name);
      }
    }
    if (sql('DELETE FROM users WHERE name=?').run(name).changes !== 1)
      throw new Error('Account deletion did not complete.');
  }
  db.exec(`CREATE TABLE IF NOT EXISTS stories (
    id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES users(name) ON DELETE CASCADE,
    created INTEGER NOT NULL, expires INTEGER NOT NULL, meta TEXT NOT NULL,
    path TEXT NOT NULL, bytes INTEGER NOT NULL
  )`);
  let media;
  try { media = mediaStore(db,file,mediaDir,fail); }
  catch (e) { db.close(); throw e; }
  const stories = installStories(db,fail,storyClock,media);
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
      const password = input.password;
      if (typeof password !== 'string' || password.length < 8 || password.length > 128)
        fail(400, 'Use 8–128 characters for your password.');
      let name;
      if (path === 'POST /signup') {
        name = typeof input.name === 'string' ? input.name.trim().toLowerCase() : '';
        if (!/^[a-z0-9_]{3,24}$/.test(name)) fail(400, 'Use 3–24 letters, digits or underscores.');
        const salt = randomBytes(16).toString('hex');
        const hash = await derive(password, salt, 64);
        if (sql('SELECT 1 FROM retired_names WHERE digest=?').get(digest(name)) ||
            !sql('INSERT OR IGNORE INTO users(name,salt,password) VALUES(?,?,?)').run(name,salt,hash).changes)
          fail(409, 'Username already in use.');
      } else {
        const value = input.name ?? input.email;
        const login = typeof value === 'string' ? value.trim().toLowerCase() : '';
        const user = login.includes('@')
          ? sql('SELECT * FROM users WHERE email=?').get(login)
          : sql('SELECT * FROM users WHERE name=?').get(login);
        const hash = await derive(password, user?.salt ?? 'unknown', 64);
        if (!user || !timingSafeEqual(hash,user.password) || !sql('SELECT 1 FROM users WHERE name=?').get(user.name)) fail(401, 'Incorrect username or password.');
        name = user.name;
      }
      const token = randomBytes(32).toString('hex');
      sql('DELETE FROM sessions WHERE expires<=?').run(now);
      sql('INSERT INTO sessions VALUES(?,?,?)').run(digest(token),name,now+86400000);
      return {name, token, publicKey:identity(name)};
    }
    const key = digest(/^Bearer ([a-f0-9]{64})$/.exec(req.headers.authorization)?.[1] ?? '');
    const me = sql('SELECT name FROM sessions WHERE key=? AND expires>?').get(key,Date.now())?.name;
    if (!me) fail(401, 'Please sign in again.');
    if (path === 'POST /session') {
      // Only persist sessions saved by the browser. Keep the existing schema
      // and expiry checks for older clients and abandoned sign-ins.
      sql('UPDATE sessions SET expires=? WHERE key=?').run(Number.MAX_SAFE_INTEGER,key);
      return {name:me,publicKey:identity(me)};
    }
    if (path === 'POST /keys') {
      const {publicKey} = await readBody(req);
      if (typeof publicKey !== 'string' || !/^[A-Za-z0-9+/]{43}=$/.test(publicKey) ||
          Buffer.from(publicKey,'base64').toString('base64') !== publicKey ||
          Buffer.from(publicKey,'base64').equals(Buffer.alloc(32))) fail(400,'Invalid public key.');
      if (!sql('SELECT 1 FROM sessions WHERE key=? AND expires>?').get(key,Date.now()))
        fail(401,'Please sign in again.');
      sql('INSERT OR IGNORE INTO identities VALUES(?,?)').run(me,publicKey);
      if (identity(me) !== publicKey) fail(409,'Restore your original chat key.');
      return {publicKey};
    }
    if (path === 'POST /account/delete') {
      const {password, confirm} = await readBody(req);
      if (confirm !== true || typeof password !== 'string' || !password || password.length > 128)
        fail(400, 'Enter your current password and confirm deletion.');
      const now = Date.now();
      const id = 'delete:' + me;
      const prior = limits.get(id);
      const entry = prior && prior.until > now ? prior : {count:0, until:now+60000};
      limits.set(id,entry);
      if (++entry.count > 5) fail(429,'Try again in a minute.');
      const user = sql('SELECT salt,password FROM users WHERE name=?').get(me);
      if (!user) fail(401,'Please sign in again.');
      const hash = await derive(password,user.salt,64);
      if (!timingSafeEqual(hash,user.password)) fail(403,'Incorrect password.');
      // Use only the authenticated account. Check the session again after scrypt.
      db.exec('BEGIN IMMEDIATE');
      try {
        if (!sql('SELECT 1 FROM sessions WHERE key=? AND name=? AND expires>?').get(key,me,Date.now()))
          fail(401,'Please sign in again.');
        sql('INSERT INTO retired_names VALUES(?)').run(digest(me));
        removeAccountData(me);
        db.exec('COMMIT');
      } catch (error) {
        db.exec('ROLLBACK');
        throw error;
      }
      media.clean();
      calls.revoke(me);
      limits.delete(id);
      return {deleted:true};
    }
    if (path === 'POST /logout') {
      sql('DELETE FROM sessions WHERE key=?').run(key);
      calls.revoke(me,key);
      return {};
    }
    if (path === 'GET /calls') return calls.history(me);
    if (path === 'GET /calls/missed') return {count:calls.missed(me)};
    if (path === 'POST /calls/seen') {
      calls.seen(me,(await readBody(req)).through);
      return {};
    }
    if (path === 'GET /profile') {
      const blocked = sql('SELECT peer FROM blocks WHERE owner=? ORDER BY peer').all(me).map(r=>r.peer);
      return {avatar:status(me,me).avatar, blocked};
    }
    if (path === 'GET /avatar') {
      const name = url.searchParams.get('name');
      if (!name || status(me,name).unavailable) fail(404,'No picture.');
      const picture = sql('SELECT mime,path,bytes FROM avatars WHERE owner=?').get(name);
      if (!picture) fail(404,'No picture.');
      return media.read(picture);
    }
    if (path === 'POST /avatar/remove') {
      sql('DELETE FROM avatars WHERE owner=?').run(me);
      media.clean();
      return {avatar:null};
    }
    function checkSession() {
      if (!sql('SELECT 1 FROM sessions WHERE key=? AND name=? AND expires>?').get(key,me,Date.now()))
        fail(401,'Sign in again.');
    }
    if (path === 'POST /stories') {
      if (uploads >= 3) fail(503,'Server busy. Please retry.');
      uploads++;
      try {
        const upload = await readMedia(req,false,true);
        return await stories.post(me,upload,checkSession);
      } finally { uploads--; }
    }
    if (url.pathname === '/stories' || url.pathname.startsWith('/stories/'))
      return stories.read(me,path);
    if (path === 'POST /avatar') {
      if (uploads >= 3) fail(503,'Server busy. Please retry.');
      uploads++;
      try {
        const {mime,data} = await readMedia(req,true);
        const avatar = randomBytes(12).toString('hex');
        return await media.save(data,path=>{
          checkSession();
          sql(`INSERT INTO avatars(owner,version,mime,path,bytes) VALUES(?,?,?,?,?)
            ON CONFLICT(owner) DO UPDATE SET version=excluded.version,mime=excluded.mime,
              path=excluded.path,bytes=excluded.bytes`).run(me,avatar,mime,path,data.length);
          return {avatar};
        });
      } finally {
        uploads--;
      }
    }
    if (path === 'GET /people') {
      const q = (url.searchParams.get('q') ?? '').trim().toLowerCase().replace(/^@/,'');
      if (!/^[a-z0-9_]{1,24}$/.test(q)) return [];
      return decorate(me, sql('SELECT name FROM users WHERE name GLOB ? AND name<>? ORDER BY name LIMIT 25').all(q+'*',me));
    }
    if (path === 'GET /inbox') {
      return decorate(me,sql(`WITH mine AS (
        SELECT *, CASE WHEN sender=? THEN recipient ELSE sender END AS name
        FROM messages WHERE sender=? OR recipient=?
      ) SELECT name,body,sent,sender,mime,filename,encrypted FROM mine
        LEFT JOIN attachments ON message_id=id
        WHERE id IN (SELECT max(id) FROM mine GROUP BY name) ORDER BY id DESC`).all(me,me,me));
    }
    if (req.method === 'GET' && /^\/media\/[0-9]+$/.test(url.pathname)) {
      const file = sql(`SELECT mime,path,bytes,filename FROM messages JOIN attachments ON message_id=id
        WHERE id=? AND (sender=? OR recipient=?)`).get(url.pathname.slice(7),me,me);
      if (!file) fail(404, 'Attachment unavailable.');
      return media.read(file);
    }
    const peer = url.searchParams.get('peer');
    if (!peer || peer === me || !sql('SELECT 1 FROM users WHERE name=?').get(peer))
      fail(404,'User not found.');
    if (path === 'POST /block' || path === 'POST /unblock') {
      if (path === 'POST /block') sql('INSERT OR IGNORE INTO blocks VALUES(?,?)').run(me,peer);
      else sql('DELETE FROM blocks WHERE owner=? AND peer=?').run(me,peer);
      if (path === 'POST /block') calls.block(me,peer);
      return status(me,peer);
    }
    if (path === 'GET /messages') {
      const before = Number(url.searchParams.get('before') ?? Number.MAX_SAFE_INTEGER);
      if (!Number.isSafeInteger(before)) fail(400,'Invalid cursor.');
      const messages = sql('SELECT id,sender,body,sent,mime,filename,encrypted,bytes FROM messages LEFT JOIN attachments ON message_id=id WHERE id<? AND ((sender=? AND recipient=?) OR (sender=? AND recipient=?)) ORDER BY id DESC LIMIT 50').all(before,me,peer,peer,me);
      return url.searchParams.has('details') ? {...status(me,peer),publicKey:identity(peer),messages} : messages;
    }
    requireOpen(me,peer);
    if (!identity(me) || !identity(peer)) fail(409,'Both accounts need chat keys.');
    if (path === 'POST /media') {
      if (!req.headers['content-type']?.startsWith('multipart/form-data;'))
        fail(415, 'Expected a file upload.');
      if (uploads >= 3) fail(503, 'Server busy. Please retry.');
      uploads++;
      try {
        const {body,mime,data,filename} = await readMedia(req);
        requireOpen(me,peer);
        const saved = await media.save(data,path=>{
          checkSession();
          requireOpen(me,peer);
          const sent = Date.now();
          const {lastInsertRowid:id} = sql('INSERT INTO messages(sender,recipient,body,sent,encrypted) VALUES(?,?,?,?,1)').run(me,peer,body,sent);
          sql('INSERT INTO attachments(message_id,mime,path,bytes,filename) VALUES(?,?,?,?,?)').run(id,mime,path,data.length,filename);
          return {id,sender:me,body,sent,encrypted:1,mime,filename,bytes:data.length};
        });
        calls.message(peer);
        return saved;
      } finally {
        uploads--;
      }
    }
    if (path === 'POST /messages') {
      const input = await readBody(req);
      checkSession();
      requireOpen(me,peer);
      const body = envelope(input.body);
      const sent = Date.now();
      const {lastInsertRowid:id} = sql('INSERT INTO messages(sender,recipient,body,sent,encrypted) VALUES(?,?,?,?,1)').run(me,peer,body,sent);
      calls.message(peer);
      return {id,sender:me,body,sent,encrypted:1,mime:null,filename:null,bytes:null};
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
        if (result.filename) res.setHeader('Content-Disposition', "attachment; filename*=UTF-8''" + encodeURIComponent(result.filename));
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
  const calls = installCalls(server, {
    sql, digest, identity, ringMs,
    auth: key => sql('SELECT name FROM sessions WHERE key=? AND expires>?').get(key,Date.now())?.name,
    blocked: (me,peer) => status(me,peer).unavailable,
  });
  server.on('close',()=>{ stories.close(); media.close(); db.close(); });
  return server;
}

if (import.meta.main) {
  messenger().listen(8787,'127.0.0.1',()=>console.log('Ripple API on http://127.0.0.1:8787'));
}
