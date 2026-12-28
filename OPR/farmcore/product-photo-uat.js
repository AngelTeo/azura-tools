/* Owner test site only. No external connection from this store. */
const fcPhotoUat = (() => {
  let database;
  const stores = ['reference', 'evidence', 'count'];
  function open() {
    if (!database) database = new Promise((resolve, reject) => {
      const request = indexedDB.open('farmcore-owner-photo-uat', 1);
      request.onupgradeneeded = () => {
        for (const name of stores) request.result.createObjectStore(name);
      };
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(new Error('测试照片储存区打不开'));
      request.onblocked = () => reject(new Error('请关闭旧测试页面再重试'));
    }).catch(error => { database = undefined; throw error; });
    return database;
  }
  async function access(name, mode, run) {
    const db = await open();
    return new Promise((resolve, reject) => {
      const tx = db.transaction(name, mode);
      const result = run(tx.objectStore(name));
      tx.oncomplete = () => resolve(result?.result);
      tx.onabort = tx.onerror = () => reject(new Error('测试照片储存失败'));
    });
  }
  function readData(blob) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result);
      reader.onerror = () => reject(new Error('测试图读取失败'));
      reader.readAsDataURL(blob);
    });
  }
  async function request(type, arg, page, day, hasProduct) {
    const reference = path => {
      const match = /^prod\/([\w.-]+)\.jpg$/.exec(path ?? '');
      return match && hasProduct(match[1]);
    };
    const countPath = path => {
      const match = /^count\/(\d{4}-\d{2}-\d{2})\/(AD[123])\/([\w.-]+)\.jpg$/.exec(path ?? '');
      return match && match[1] === day && hasProduct(match[3]);
    };
    if (type === 'photo-read' && ['StoreGo','SprayGo','DripGo','CountGo'].includes(page)) {
      if (!Array.isArray(arg) || arg.length > 100) throw Error('测试照片读取资料不正确');
      const data = await Promise.all(arg.map(async path => {
        if (!reference(path)) return {path, error:'无参考图'};
        const blob = await access('reference','readonly',s => s.get(path));
        return blob ? {path,signedUrl:await readData(blob)} : {path,error:'无测试图'};
      }));
      return {data,error:null};
    }
    if (type === 'photo-write') {
      const {path,blob} = arg || {};
      const name = page === 'StoreGo' && reference(path) ? 'reference' :
        page === 'CountGo' && countPath(path) ? 'evidence' : null;
      if (!name || !(blob instanceof Blob) || blob.type !== 'image/jpeg' || blob.size < 4 || blob.size > 2000000) {
        throw Error('测试照片路径或格式不正确');
      }
      const start = new Uint8Array(await blob.slice(0,3).arrayBuffer());
      if (start[0] !== 255 || start[1] !== 216 || start[2] !== 255) throw Error('测试照片不是 JPEG');
      await access(name,'readwrite',s => s.put(blob,path));
      return {data:{path},error:null};
    }
    if (type === 'photo-count' && page === 'CountGo') {
      if (!Array.isArray(arg) || !arg.length || arg.length > 100) throw Error('测试盘点资料不正确');
      for (const {col,id,doc} of arg) {
        if (col !== 'sg16_ledger' || doc?.t !== 'count' || doc.date !== day || !hasProduct(doc.pid) ||
            !/^AD[123]$/.test(doc.farm) || id !== 'Lc_'+day.replaceAll('-','')+'_'+doc.pid+'_'+doc.farm ||
            (doc.photo && doc.photo !== `count/${day}/${doc.farm}/${doc.pid}.jpg`)) throw Error('测试盘点资料不正确');
      }
      await access('count','readwrite',s => { for (const row of arg) s.put(row.doc,row.id); });
      return {data:null,error:null};
    }
    throw Error('测试照片权限不足');
  }
  return {request};
})();
