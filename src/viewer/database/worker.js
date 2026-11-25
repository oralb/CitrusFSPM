class LocalFile extends VFS.Base {
  name = "citrus-readonly";
  reader = new FileReaderSync();
  cache = new Map();
  xOpen(name, id, flags, out) {
    if (!(flags & VFS.SQLITE_OPEN_MAIN_DB)) return VFS.SQLITE_CANTOPEN;
    out.setInt32(0, VFS.SQLITE_OPEN_READONLY, true);
    return VFS.SQLITE_OK;
  }
  xClose() { return VFS.SQLITE_OK; }
  xAccess(name, flags, out) {
    out.setInt32(0, Number(name.endsWith("results.sqlite")), true);
    return VFS.SQLITE_OK;
  }
  xFileSize(id, out) {
    out.setBigInt64(0, BigInt(this.file.size), true);
    return VFS.SQLITE_OK;
  }
  xRead(id, dest, offset) {
    // SQLite may request any byte range. Read at most 16 cached blocks (2 MiB).
    const size = 131072;
    let copied = 0;
    while (copied < dest.length && offset + copied < this.file.size) {
      const position = offset + copied;
      const block = Math.floor(position / size);
      if (!this.cache.has(block)) {
        if (this.cache.size >= 16) this.cache.delete(this.cache.keys().next().value);
        const bytes = this.reader.readAsArrayBuffer(this.file.slice(block * size, (block + 1) * size));
        this.cache.set(block, new Uint8Array(bytes));
      }
      const bytes = this.cache.get(block);
      const from = position % size;
      const length = Math.min(bytes.length - from, dest.length - copied);
      dest.set(bytes.subarray(from, from + length), copied);
      copied += length;
    }
    if (copied === dest.length) return VFS.SQLITE_OK;
    dest.fill(0, copied);
    return VFS.SQLITE_IOERR_SHORT_READ;
  }
}

let db, sqlite;
async function handle(m) {
  if (m.op === "open") {
    const module = await Module({wasmBinary:m.wasm, locateFile:() => ""});
    sqlite = API.Factory(module);
    const fs = new LocalFile();
    fs.file = m.file;
    sqlite.vfs_register(fs, false);
    db = await sqlite.open_v2("results.sqlite", VFS.SQLITE_OPEN_READONLY, fs.name);
    const pragma = async name => (await sqlite.execWithParams(db, "PRAGMA " + name)).rows[0][0];
    if (await pragma("application_id") !== 0x4353504D || await pragma("user_version") !== 1)
      throw Error("Choose a CitrusFSPM results.sqlite file with schema version 1.");
    await sqlite.exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY");
    return true;
  }
  const {rows, columns} = await sqlite.execWithParams(db, m.sql, m.params);
  return rows.map(row => Object.fromEntries(columns.map((c, i) => [c, row[i]])));
}
// Keep prepared statements and read transactions on one connection in order.
let queue = Promise.resolve();
onmessage = ({data:m}) => {
  queue = queue.then(async () => {
    try { postMessage({id:m.id, value:await handle(m)}); }
    catch (error) { postMessage({id:m.id, error:String(error.message || error)}); }
  });
};
