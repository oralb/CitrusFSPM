"use strict";

// Each selected file owns its SQLite connection, worker and bounded page cache.
// The two workers never share a transaction or an implicit attachment.
const ViewerSource = (() => {
  const assets = JSON.parse(document.getElementById("sqliteAssets").textContent);
  const bytes = name => Uint8Array.from(atob(assets[name]), ch => ch.charCodeAt(0));
  const entry = URL.createObjectURL(new Blob([bytes("worker.js")], {type:"text/javascript"}));

  async function open(file) {
    if (!file || file.size < 100) throw Error("Choose a non-empty CitrusFSPM SQLite database.");
    const worker = new Worker(entry);
    const pending = new Map();
    let sequence = 0, closed, digest;
    function stop(reason) {
      if (closed) return;
      closed = reason;
      worker.terminate();
      for (const p of pending.values()) p.reject(reason);
      pending.clear();
    }
    function close() { stop(new DOMException("Database closed.", "AbortError")); }
    worker.onmessage = ({data}) => {
      const p = pending.get(data.id);
      if (!p) return;
      pending.delete(data.id);
      if (data.error) p.reject(Error(data.error));
      else p.resolve(data.value);
    };
    worker.onerror = e => stop(Error(e.message || "The offline SQLite worker could not start."));
    worker.onmessageerror = () => stop(Error("The database worker returned an unreadable message."));
    function request(message) {
      return new Promise((resolve, reject) => {
        if (closed) return reject(closed);
        const id = ++sequence;
        worker.postMessage({...message, id});
        pending.set(id, {resolve, reject});
      });
    }
    const query = (sql, params = []) => request({op:"query", sql, params});
    async function hash() {
      if (closed) throw closed;
      if (!digest) digest = fileDigest(file, () => { if (closed) throw closed; });
      return digest;
    }
    try {
      await request({op:"open", file, wasm:bytes("wa-sqlite.wasm")});
      const info = await query("SELECT key,value FROM run_info");
      const tables = await query("SELECT * FROM catalog ORDER BY name");
      const meta = Object.fromEntries(info.map(r => [r.key, r.value]));
      const records = Object.fromEntries(tables.map(r => [r.name, r]));
      const total = Number(meta.hours);
      if (!/^\d+$/.test(meta.hours) || !Number.isSafeInteger(total) || records.hours?.row_count !== total)
        throw Error("The recorded hour count and database catalog disagree.");
      return {file, meta, records, total, query, close, hash};
    } catch (error) {
      close();
      throw Error("Cannot open " + file.name + ". " + error.message);
    }
  }

  // Read only identifiers. A missing thermal record does not change organ identity.
  const lineage = {
    fruit: `SELECT e.hour_id,e.fruit_id AS id,e.flower_id,e.parent_id,s.shoot_id,e.node_rank
      FROM fruit_exchange_hourly e
      LEFT JOIN organ_hourly s ON s.hour_id=e.hour_id AND s.kind='stem' AND s.organ_id=e.parent_id
      WHERE e.hour_id BETWEEN ? AND ? ORDER BY e.hour_id,e.fruit_id`,
    leaf: `SELECT hour_id,organ_id AS id,parent_id,shoot_id,node_rank FROM organ_hourly
      WHERE kind='leaf' AND hour_id BETWEEN ? AND ? ORDER BY hour_id,organ_id`,
    stem: `SELECT hour_id,organ_id AS id,parent_id,shoot_id,node_rank FROM organ_hourly
      WHERE kind='stem' AND hour_id BETWEEN ? AND ? ORDER BY hour_id,organ_id`,
    root: `SELECT hour_id,organ_id AS id FROM organ_hourly
      WHERE kind='root' AND hour_id BETWEEN ? AND ? ORDER BY hour_id,organ_id`,
    flower: `SELECT hour_id,flower_id AS id,parent_id,shoot_id,node_rank,fruit_id FROM flower_hourly
      WHERE hour_id BETWEEN ? AND ? ORDER BY hour_id,flower_id`
  };

  async function validatePair(a,b) {
    const hash = a.meta.branch_tree_sha256;
    if (!/^[a-f0-9]{64}$/i.test(hash) || hash !== b.meta.branch_tree_sha256)
      throw Error("Comparison requires the same recorded parent tree SHA-256.");
    if (!a.total || a.total !== b.total || a.meta.first_kst !== b.meta.first_kst ||
        a.meta.end_exclusive_kst !== b.meta.end_exclusive_kst)
      throw Error("The runs cover different accepted KST intervals.");
    if (![a,b].every(d => d.meta.run_kind === "canopy" && d.records.fruit_exchange_hourly?.row_count > 0))
      throw Error("Comparison requires two fruit-bearing canopy branches.");

    const both = (sql, params) => Promise.all([a.query(sql,params), b.query(sql,params)]);
    const counts = await both(`SELECT count(*) AS n,min(hour_id) AS first,max(hour_id) AS last FROM hours`);
    if (counts.some(([r]) => r.n !== a.total || r.first !== 1 || r.last !== a.total))
      throw Error("The accepted hour IDs are incomplete.");
    const checks = {...lineage};
    if ([a,b].some(d => d.records.organ_frost_hourly?.row_count)) {
      for (const kind of ["leaf","root","shoot","bud"]) {
        checks["frost " + kind] = `SELECT hour_id,organ_id AS id FROM organ_frost_hourly
          WHERE kind='${kind}' AND hour_id BETWEEN ? AND ? ORDER BY hour_id,organ_id`;
      }
    }
    let expected = a.meta.first_kst, fruitCount = 0;
    // Compare at most one day at a time. Preserve unmatched hours and reject
    // duplicate IDs even when both files contain the same duplicate.
    for (let start=1; start<=a.total; start+=24) {
      const end = Math.min(a.total,start+23);
      const [x,y] = await both(`SELECT h.hour_id,h.interval_start_kst AS t,h.interval_end_kst AS u,c.fruit_count
        FROM hours h LEFT JOIN clock_hourly c USING(hour_id,interval_start_kst,interval_end_kst)
        WHERE h.hour_id BETWEEN ? AND ? ORDER BY h.hour_id`,[start,end]);
      if (x.length !== end-start+1 || y.length !== x.length)
        throw Error("Incomplete clock at h" + start + ".");
      const remaining = new Map();
      for (let i=0; i<x.length; i++) {
        const {hour_id:h,t,u,fruit_count:n} = x[i];
        if (h !== start+i || t !== expected || Date.parse(u+"+09:00") - Date.parse(t+"+09:00") !== 3600000 ||
            h !== y[i].hour_id || t !== y[i].t || u !== y[i].u || !Number.isInteger(n) || n !== y[i].fruit_count)
          throw Error("Clock or fruit count mismatch at h" + (start+i) + ".");
        expected = u;
        remaining.set(h,n);
      }
      for (const [kind,sql] of Object.entries(checks)) {
        const [left,right] = await both(sql,[start,end]);
        if (left.length !== right.length) throw Error("Different " + kind + " coverage at h" + start + "–" + end + ".");
        for (let i=0; i<left.length; i++) {
          const r = left[i], prev = left[i-1];
          if (prev && prev.hour_id === r.hour_id && prev.id === r.id)
            throw Error("Duplicate " + kind + " ID at h" + r.hour_id + ".");
          for (const key of Object.keys(r)) {
            // Flowers need not have set fruit yet.
            if (r[key] !== right[i][key] || (!Number.isSafeInteger(r[key]) &&
                !(kind === "flower" && key === "fruit_id" && r[key] === null)))
              throw Error("Missing or mismatched " + kind + " lineage (" + key + ") at h" + r.hour_id + ".");
          }
          if (kind === "fruit") {
            remaining.set(r.hour_id,remaining.get(r.hour_id)-1);
            fruitCount++;
          }
        }
      }
      if ([...remaining.values()].some(n => n !== 0))
        throw Error("Fruit records do not cover the accepted clock at h" + start + "–" + end + ".");
    }
    if (!fruitCount || expected !== a.meta.end_exclusive_kst)
      throw Error("The paired runs lack complete fruit or clock records.");
    return true;
  }

  // FIPS 180-4 SHA-256. Web Crypto digest requires the entire input in memory.
  // Hash fixed-size file slices only when the user exports a selection.
  async function fileDigest(file, checkOpen) {
    const h = new Uint32Array([
      0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19
    ]);
    const k = new Uint32Array([
      0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
      0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
      0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
      0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
      0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
      0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
      0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
      0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    ]);
    const rotr = (x,n) => (x >>> n) | (x << (32-n));
    const w = new Uint32Array(64), size = 1024*1024;
    for (let pos=0; pos<=file.size; pos+=size) {
      const bytes = await file.slice(pos,pos+size).arrayBuffer();
      checkOpen();
      let view = new DataView(bytes);
      if (bytes.byteLength < size) {
        const padded = new Uint8Array(Math.ceil((bytes.byteLength+9)/64)*64);
        padded.set(new Uint8Array(bytes));
        padded[bytes.byteLength] = 0x80;
        view = new DataView(padded.buffer);
        view.setBigUint64(padded.length-8, BigInt(file.size)*8n);
      }
      for (let block=0; block<view.byteLength; block+=64) {
        for (let i=0; i<16; i++) w[i] = view.getUint32(block+i*4);
        for (let i=16; i<64; i++) {
          const x=w[i-15], y=w[i-2];
          w[i] = w[i-16] + (rotr(x,7)^rotr(x,18)^(x>>>3)) + w[i-7] + (rotr(y,17)^rotr(y,19)^(y>>>10));
        }
        let a=h[0], b=h[1], c=h[2], d=h[3], e=h[4], f=h[5], g=h[6], last=h[7];
        for (let i=0; i<64; i++) {
          const t1 = last + (rotr(e,6)^rotr(e,11)^rotr(e,25)) + ((e&f)^(~e&g)) + k[i] + w[i];
          const t2 = (rotr(a,2)^rotr(a,13)^rotr(a,22)) + ((a&b)^(a&c)^(b&c));
          last=g; g=f; f=e; e=(d+t1)|0; d=c; c=b; b=a; a=(t1+t2)|0;
        }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=last;
      }
    }
    return Array.from(h, word => word.toString(16).padStart(8,"0")).join("");
  }

  return {open,validatePair};
})();
