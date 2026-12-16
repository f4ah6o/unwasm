import assert from 'node:assert/strict';
import { resolve } from 'node:path';
import { createRequire } from 'node:module';
import { loadDuckDbEngine } from './emscripten-host.mjs';

const [wasmArg, generatedArg, chunksArg] = process.argv.slice(2);
if (!wasmArg || !generatedArg || !chunksArg) {
  throw new Error('usage: sql-smoke.mjs <official-base.wasm> <generated> <split>');
}
const require = createRequire(resolve('package.json'));
const duckdb = require('@duckdb/duckdb-wasm/dist/duckdb-node-blocking.cjs');
const wasmPath = resolve(wasmArg);
const engine = await loadDuckDbEngine(wasmPath, resolve(generatedArg), resolve(chunksArg));
const db = await duckdb.createDuckDB({
  base: {mainModule: wasmPath, mainWorker: ''},
}, new duckdb.VoidLogger(), duckdb.NODE_RUNTIME);
let bindings;
db.instantiateWasm = function instantiateWasm(imports, receive) {
  assert.equal(bindings, undefined, 'unexpected second engine instantiation');
  globalThis.DUCKDB_RUNTIME = Object.create(null);
  for (const key of Object.getOwnPropertyNames(this._runtime)) {
    if (key !== 'constructor') {
      globalThis.DUCKDB_RUNTIME[key] = Object.getOwnPropertyDescriptor(this._runtime, key).value;
    }
  }
  bindings = engine.instantiate(imports);
  receive(bindings.instance, bindings.module);
  return [];
};
try {
  await db.instantiate();
  assert.ok(bindings, 'upstream wrapper bypassed generated engine');
  console.log('generated engine initialized', db.getVersion?.(), bindings.calls);
  const c = db.connect();
  try {
    assert.deepEqual(c.query('SELECT 42::INTEGER AS answer').toArray().map(r=>r.answer), [42]);
    console.log('SELECT 42: PASS');
    assert.deepEqual(c.query("SELECT k, sum(v)::BIGINT AS n FROM (VALUES (1,8),(1,NULL),(1,34),(2,NULL)) t(k,v) GROUP BY k ORDER BY k").toArray().map(r=>[r.k,r.n]), [[1,42n],[2,null]]);
    assert.throws(() => c.query('SELECT * FROM missing_table'), /missing_table/);
    assert.deepEqual(c.query('SELECT 9007199254740993::BIGINT AS n').toArray().map(r=>r.n), [9007199254740993n]);
    console.log('GROUP/NULL, catalog error, and post-error BIGINT: PASS');
  } finally { c.close(); }
} catch (err) {
  console.error('generated call counters:', bindings?.calls, 'last exported function index:', bindings?.lastExport);
  throw err;
}
// This is an isolated CLI. Emscripten timers can keep Node alive after close.
process.exit(0);
