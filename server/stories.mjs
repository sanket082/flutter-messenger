export function installStories(db, fail, clock) {
  db.exec(`
    CREATE TABLE IF NOT EXISTS stories (
      id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES users(name) ON DELETE CASCADE,
      created INTEGER NOT NULL, expires INTEGER NOT NULL, meta TEXT NOT NULL, data BLOB NOT NULL
    );
    CREATE INDEX IF NOT EXISTS story_expiry ON stories(expires);
    CREATE TABLE IF NOT EXISTS story_access (
      story TEXT REFERENCES stories(id) ON DELETE CASCADE,
      viewer TEXT REFERENCES users(name) ON DELETE CASCADE,
      wrapped TEXT NOT NULL, viewed INTEGER, PRIMARY KEY(story,viewer)
    );
    CREATE INDEX IF NOT EXISTS story_viewer ON story_access(viewer);
    CREATE TRIGGER IF NOT EXISTS revoke_stories AFTER INSERT ON blocks BEGIN
      DELETE FROM story_access WHERE
        (viewer=NEW.peer AND story IN (SELECT id FROM stories WHERE owner=NEW.owner))
        OR (viewer=NEW.owner AND story IN (SELECT id FROM stories WHERE owner=NEW.peer));
    END;
  `);
  const sql = query => db.prepare(query);
  const purge = () => sql('DELETE FROM stories WHERE expires<=?').run(clock());
  purge();
  const timer = setInterval(() => {
    try { purge(); } catch (error) { console.error('Story cleanup failed',error.code); }
  }, 60000);
  timer.unref();

  function audience(me) {
    return sql(`WITH contacts AS (
      SELECT recipient AS name FROM messages WHERE sender=?
      UNION SELECT sender FROM messages WHERE recipient=?
    ) SELECT name, public_key AS publicKey FROM contacts JOIN identities ON owner=name
      WHERE NOT EXISTS (SELECT 1 FROM blocks WHERE (owner=? AND peer=name)
        OR (owner=name AND peer=?)) ORDER BY name`).all(me,me,me,me);
  }

  function post(me, {form,data}) {
    const id = form.get('id'), meta = form.get('meta');
    let keys;
    try { keys = JSON.parse(form.get('keys')); } catch { fail(400,'Invalid audience.'); }
    if (typeof id !== 'string' || !/^[a-f0-9]{32}$/.test(id) ||
        typeof meta !== 'string' || !/^[A-Za-z0-9+/]{40,4096}={0,2}$/.test(meta) ||
        !keys || typeof keys !== 'object' || Array.isArray(keys) || !Object.hasOwn(keys,me) ||
        Object.keys(keys).length > 501 ||
        Object.values(keys).some(k => typeof k !== 'string' || !/^[A-Za-z0-9+/]{80}$/.test(k)))
      fail(400,'Invalid encrypted story.');
    const now = clock();
    db.exec('BEGIN IMMEDIATE');
    try {
      const eligible = new Set(audience(me).map(row=>row.name));
      if (!sql('SELECT 1 FROM identities WHERE owner=?').get(me) ||
          Object.keys(keys).some(name=>name!==me && !eligible.has(name)))
        fail(409,'Your audience changed. Reopen the story editor.');
      if (!sql('INSERT OR IGNORE INTO stories VALUES(?,?,?,?,?,?)')
          .run(id,me,now,now+86400000,meta,data).changes) fail(409,'Story already posted.');
      const add = sql('INSERT INTO story_access(story,viewer,wrapped) VALUES(?,?,?)');
      for (const [name,wrapped] of Object.entries(keys)) add.run(id,name,wrapped);
      db.exec('COMMIT');
      return {id};
    } catch (error) {
      db.exec('ROLLBACK');
      throw error;
    }
  }

  function read(me, path) {
    const now = clock();
    if (path === 'GET /stories/audience') return audience(me);
    if (path === 'GET /stories') return sql(`
      SELECT s.id,s.owner,s.created,s.expires,s.meta,a.wrapped,a.viewed,
        i.public_key AS publicKey,v.version AS avatar
      FROM story_access a JOIN stories s ON a.story=s.id
      JOIN identities i ON i.owner=s.owner LEFT JOIN avatars v ON v.owner=s.owner
      WHERE a.viewer=? AND s.expires>? ORDER BY s.created,s.rowid`).all(me,now);
    const match = /^(GET|POST) \/stories\/([a-f0-9]{32})(?:\/(viewers|delete|seen))?$/.exec(path);
    const missing = () => fail(404,'Story unavailable.');
    if (!match) missing();
    const [,method,id,action] = match;
    const story = sql(`SELECT owner FROM stories JOIN story_access ON story=id
      WHERE id=? AND viewer=? AND expires>?`).get(id,me,now);
    if (!story) missing();
    if (method==='GET' && !action)
      return {mime:'application/octet-stream',data:sql('SELECT data FROM stories WHERE id=?').get(id).data};
    if (method==='POST' && action==='seen' && story.owner!==me) {
      sql('UPDATE story_access SET viewed=? WHERE story=? AND viewer=? AND viewed IS NULL').run(now,id,me);
      return {ok:true};
    }
    if (story.owner!==me) missing();
    if (method==='GET' && action==='viewers')
      return sql('SELECT viewer,viewed FROM story_access WHERE story=? AND viewed IS NOT NULL ORDER BY viewed DESC').all(id);
    if (method==='POST' && action==='delete') {
      sql('DELETE FROM stories WHERE id=?').run(id);
      return {deleted:true};
    }
    missing();
  }
  return {read,post,close:()=>clearInterval(timer)};
}
