// Tests the boundary independently of JS link time. The mock chunk functions
// do not implement DuckDB: passing this probe is not a SQL success.
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { resolve, join } from 'node:path';
import { wrapWasmException, unwrapSplit, unwrapWasmException } from './split-effects.mjs';
import { loadDuckDbEngine } from './emscripten-host.mjs';
const [wasmArg, generatedArg] = process.argv.slice(2);
if (!wasmArg || !generatedArg) throw new Error('usage: abi-probe.mjs <official-base.wasm> <generated>');
const path = resolve(wasmArg);
const gen = resolve(generatedArg);
const mod = new WebAssembly.Module(readFileSync(path));
const descriptors = WebAssembly.Module.imports(mod);
const imports = Object.create(null);
let globalIndex = 0;
let firstGlobal;
for (const {kind,module,name} of descriptors) {
  imports[module] ??= Object.create(null);
  if (kind === 'function') imports[module][name] = () => 0;
  else if (kind === 'global') {
    const g = new WebAssembly.Global({value:'i32',mutable:true},globalIndex);
    imports[module][name] = g;
    if (globalIndex++ === 0) firstGlobal = g;
  } else throw new Error('unexpected mock import kind');
}
const scratch = mkdtempSync(join(tmpdir(),'w2m-abi-'));
try {
  writeFileSync(join(scratch,'index.mjs'), `
    import { readFileSync } from 'node:fs';
    const meta = JSON.parse(readFileSync(${JSON.stringify(join(gen,'w2m_meta.json'))}, 'utf8'));
    export function registerAll(rt) {
      for (const [sig,slot,,,idx] of meta.chunkAssigns) rt[sig][slot] = () => ({$tag: 1, _0: idx});
    }
  `);
  const engine = await loadDuckDbEngine(path,gen,scratch);
  const link = engine.instantiate(imports);
  const ex = link.instance.exports;
  assert.equal(WebAssembly.Module.exports(link.module).length, 0);
  assert.equal(WebAssembly.Module.customSections(link.module,'dylink.0').length,1);
  assert.equal(Object.keys(ex).length,WebAssembly.Module.exports(mod).length);
  firstGlobal.value = 43690;
  assert.equal(link.rt.g_0,43690);
  link.rt.g_0 = -7;
  assert.equal(firstGlobal.value,-7);
  assert.equal(Number(ex.__heap_base),ex.__heap_base.value);
  const memory = ex.memory;
  link.rt.mem.data[17] = 0x42;
  assert.equal(new Uint8Array(memory.buffer)[17],0x42);
  memory.grow(1);
  assert.equal(link.rt.mem.pages,257);
  assert.equal(link.rt.mem.data[17],0x42);
  const table = ex.__indirect_function_table;
  const f = table.get(1);
  assert.equal(f,table.get(1));
  const i = table.grow(1);
  table.set(i,f);
  assert.equal(table.get(i),f);
  assert.equal(link.rt.tables[0][i],link.rt.tables[0][1]);
  assert.equal(f(),link.rt.tables[0][1]);
  const cb = n => n+7;
  cb.sig = 'ii';
  const cbSlot = table.grow(1);
  table.set(cbSlot,cb);
  assert.equal(table.get(cbSlot),cb);
  const dynIdx = link.rt.tables[0][cbSlot];
  const packed = link.rt.func_packed[dynIdx];
  assert.equal(link.rt['fn_sig_' + (packed >> 20)][packed & ((1 << 20) - 1)](link.rt,35)._0,42);
  assert.equal(link.calls.dynamicCallbacks,1);

  const tags = [ex.__c_longjmp, ex.__cpp_exception];
  const originalError = new WebAssembly.Exception(tags[1], [12345]);
  const lowered = wrapWasmException(originalError, tags, link.rt.eh_tags);
  assert.throws(
    () => unwrapSplit(lowered, e => unwrapWasmException(e,tags,link.rt.eh_tags)),
    e => e.is(tags[1]) && e.getArg(tags[1],0) === 12345,
  );
  console.log('metadata-only carrier, live GOT, shared memory after grow, and table identity: PASS (mock chunks)');
} finally { rmSync(scratch,{force:true,recursive:true}); }
