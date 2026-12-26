import {randomBytes} from 'node:crypto';
import {mkdirSync,mkdtempSync,rmSync,writeFileSync,readFileSync,lstatSync,unlinkSync,
  openSync,closeSync,fsyncSync} from 'node:fs';
import {open,lstat} from 'node:fs/promises';
import {join,resolve} from 'node:path';
import {tmpdir} from 'node:os';

const randomName = () => randomBytes(24).toString('hex')+'.bin';
const tables = ['attachments','avatars','stories','recovery_attachments','recovery_avatars'];

// One API process owns this directory. A committed intent precedes file creation.
// Publishing the path and removing the intent happen in the same SQL transaction.
export function mediaStore(db, file, directory, fail) {
  const temporary = file === ':memory:' && !directory;
  const root = temporary ? mkdtempSync(join(tmpdir(),'ripple-media-')) :
    resolve(directory || file+'.media');
  const sql = query => db.prepare(query);
  const location = path => {
    if (typeof path !== 'string' || !/^[a-f0-9]{48}\.bin$/.test(path))
      throw new Error('Invalid media path');
    return join(root,path);
  };
  function syncDirectory() {
    if (process.platform==='win32') return;
    const fd = openSync(root,'r');
    try { fsyncSync(fd); } finally { closeSync(fd); }
  }

  db.exec(`CREATE TABLE IF NOT EXISTS media_root (id TEXT PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS media_cleanup (path TEXT PRIMARY KEY, staging INTEGER NOT NULL);`);
  const marker = join(root,'.ripple-store');
  const existing = sql('SELECT id FROM media_root').get();
  if (!existing) {
    mkdirSync(root,{recursive:true,mode:0o700});
    const id = randomBytes(24).toString('hex');
    writeFileSync(marker,id,{flag:'wx',mode:0o600,flush:true});
    syncDirectory();
    sql('INSERT INTO media_root VALUES(?)').run(id);
  }
  const id = sql('SELECT id FROM media_root').get().id;
  function verify() {
    try {
      if (lstatSync(marker).isFile() && readFileSync(marker,'utf8')===id) return;
    } catch (error) {
      if (error.code!=='ENOENT') throw error;
    }
    throw new Error('Missing or incorrect media directory. Restore the matching folder at '+root);
  }
  verify();

  const reserve = sql('INSERT INTO media_cleanup VALUES(?,1)');
  const forget = sql('DELETE FROM media_cleanup WHERE path=?');
  function discard(path) {
    try {
      try { unlinkSync(location(path)); } catch (e) { if (e.code!=='ENOENT') throw e; }
      forget.run(path);
    } catch (e) {
      console.warn('Media deletion queued for retry',e.code);
    }
  }
  function clean() {
    try {
      if (!sql('SELECT 1 FROM media_cleanup WHERE staging=0').get()) return;
      verify();
      for (const {path} of sql('SELECT path FROM media_cleanup WHERE staging=0').all()) discard(path);
    } catch (e) { console.warn('Media cleanup deferred',e.code); }
  }
  // Interrupted uploads cannot be referenced by committed rows.
  db.exec('UPDATE media_cleanup SET staging=0 WHERE staging=1');
  clean();

  function migrate(table) {
    const columns = sql('PRAGMA table_info('+table+')').all();
    if (!columns.length) return;
    if (columns.some(c=>c.name==='data')) {
      const rows = sql('SELECT rowid AS rid FROM '+table).all();
      db.exec('BEGIN IMMEDIATE');
      try {
        for (const row of rows) {
          row.path = randomName();
          reserve.run(row.path);
        }
        db.exec('COMMIT');
        db.exec('BEGIN IMMEDIATE');
        db.exec('ALTER TABLE '+table+' ADD COLUMN path TEXT; ALTER TABLE '+table+' ADD COLUMN bytes INTEGER');
        const get = sql('SELECT data FROM '+table+' WHERE rowid=?');
        const set = sql('UPDATE '+table+' SET path=?,bytes=? WHERE rowid=?');
        for (const {rid,path} of rows) {
          const data = Buffer.from(get.get(rid).data);
          try { writeFileSync(location(path),data,{flag:'wx',mode:0o600,flush:true}); }
          catch (error) {
            if (error.code==='EEXIST') error.conflict = path;
            throw error;
          }
          if (!readFileSync(location(path)).equals(data)) throw new Error('Failed to verify media copy.');
          set.run(path,data.length,rid);
          forget.run(path);
        }
        syncDirectory();
        db.exec('ALTER TABLE '+table+' DROP COLUMN data');
        db.exec('COMMIT');
      } catch (error) {
        if (db.isTransaction) db.exec('ROLLBACK');
        if (error.conflict) forget.run(error.conflict);
        db.exec('UPDATE media_cleanup SET staging=0 WHERE staging=1');
        clean();
        throw error;
      }
    }
    // Includes cascades from account deletion. Rollbacks also roll back cleanup.
    db.exec(`CREATE TRIGGER IF NOT EXISTS ${table}_remove_file AFTER DELETE ON ${table}
      BEGIN INSERT OR IGNORE INTO media_cleanup VALUES(OLD.path,0); END;
      CREATE TRIGGER IF NOT EXISTS ${table}_replace_file AFTER UPDATE OF path ON ${table}
      WHEN OLD.path<>NEW.path
      BEGIN INSERT OR IGNORE INTO media_cleanup VALUES(OLD.path,0); END;`);
  }
  for (const table of tables) migrate(table);

  async function save(data, publish) {
    verify();
    const path = randomName();
    reserve.run(path);
    try {
      const handle = await open(location(path),'wx',0o600);
      try {
        await handle.writeFile(data);
        await handle.sync();
      } finally { await handle.close(); }
      syncDirectory();
      db.exec('BEGIN IMMEDIATE');
      if (sql('DELETE FROM media_cleanup WHERE path=? AND staging=1').run(path).changes!==1)
        throw new Error('Upload interrupted. Retry with a single server process.');
      const result = publish(path);
      db.exec('COMMIT');
      clean();
      return result;
    } catch (error) {
      if (db.isTransaction) db.exec('ROLLBACK');
      if (error.code==='EEXIST') forget.run(path);
      else sql('UPDATE media_cleanup SET staging=0 WHERE path=?').run(path);
      clean();
      throw error;
    }
  }

  async function read({path,bytes,mime,filename}) {
    try {
      verify();
      const name = location(path);
      const info = await lstat(name);
      if (!info.isFile() || info.size!==bytes) fail(404,'Media unavailable.');
      const handle = await open(name,'r');
      try {
        const data = await handle.readFile();
        if (data.length!==bytes) fail(404,'Media unavailable.');
        return {data,mime,filename};
      } finally { await handle.close(); }
    } catch (error) {
      if (error.code==='ENOENT') fail(404,'Media unavailable.');
      throw error;
    }
  }
  const timer = setInterval(clean,60000);
  timer.unref();
  return {save,read,clean,close() {
    clearInterval(timer);
    if (temporary) rmSync(root,{recursive:true,force:true});
  }};
}
