// Store one remembered login per API endpoint in this browser profile.
// The key is non-exportable. Same-origin scripts can still use it, like the app.
(() => {
  const bytes = text => new TextEncoder().encode(text);
  async function access(endpoint, action, value) {
    const db = await new Promise((resolve,reject)=>{
      const request = indexedDB.open('ripple-sessions',1);
      request.onupgradeneeded = () => request.result.createObjectStore('sessions');
      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);
    });
    try {
      return await new Promise((resolve,reject)=>{
        const tx = db.transaction('sessions',action==='read'?'readonly':'readwrite');
        const store = tx.objectStore('sessions');
        const request = store.get(endpoint);
        let result;
        request.onsuccess = () => {
          result = request.result;
          if (action==='save' || (action==='update' && result?.id===value.id)) {
            store.put(value,endpoint);
          } else if (action==='remove' && result?.id===value) {
            store.delete(endpoint);
          }
        };
        tx.oncomplete = () => resolve(result);
        tx.onabort = () => reject(tx.error);
      });
    } finally { db.close(); }
  }
  window.rippleSession = async (action,endpoint,id,payload) => {
    if (action==='remove') {
      await access(endpoint,action,id);
      return '';
    }
    const params = {name:'AES-GCM',additionalData:bytes(endpoint)};
    if (action==='read') {
      const record = await access(endpoint,action);
      if (!record) return '';
      const {key,iv,data} = record;
      const clear = await crypto.subtle.decrypt({...params,iv},key,data);
      return new TextDecoder().decode(clear);
    }
    const key = await crypto.subtle.generateKey({name:'AES-GCM',length:256},
      false,['encrypt','decrypt']);
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const data = await crypto.subtle.encrypt({...params,iv},key,bytes(payload));
    await access(endpoint,action,{key,iv,data,id});
    return '';
  };
})();
