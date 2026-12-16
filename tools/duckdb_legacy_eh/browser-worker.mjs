// This Worker serves the converted base engine only. The upstream browser
// Emscripten host stays intact; a native-engine fallback is not available.
import { BROWSER_RUNTIME, VoidLogger, createDuckDB } from '/upstream/duckdb-browser-blocking.mjs';
import { makeDuckDbEngine } from './emscripten-core.mjs';
import { registerAll } from '/split/index.mjs';
import { checkBaseQueries } from './browser-sql.mjs';

async function fetchAsset(path, type) {
  const r = await fetch(path);
  if (!r.ok) throw new Error(path + ' returned ' + r.status);
  return r[type]();
}
try {
  const [meta, descriptor, data] = await Promise.all([
    fetchAsset('/meta/w2m_meta.json', 'json'),
    fetchAsset('/meta/descriptor.json', 'json'),
    fetchAsset('/meta/data.bin', 'arrayBuffer'),
  ]);
  const engine = makeDuckDbEngine({...descriptor, signatures: new Map(descriptor.signatures)},
    meta, new Uint8Array(data), registerAll);
  const db = await createDuckDB({base: {mainModule: '/original-not-served.wasm', mainWorker: ''}},
    new VoidLogger(), BROWSER_RUNTIME);
  let bindings;
  db.instantiateWasm = function(imports, receive) {
    if (bindings) throw new Error('duplicate engine instantiation');
    globalThis.DUCKDB_RUNTIME = this._runtime;
    bindings = engine.instantiate(imports);
    receive(bindings.instance, bindings.module);
    return [];
  };
  await db.instantiate();
  if (!bindings) throw new Error('upstream bypassed generated engine');
  const conn = db.connect();
  try {
    const checks = await checkBaseQueries(conn);
    postMessage({ok:true, version:db.getVersion(), checks, calls:bindings.calls});
  } finally { conn.close(); }
} catch (e) {
  postMessage({ok:false, error:String(e), stack:e?.stack});
}
