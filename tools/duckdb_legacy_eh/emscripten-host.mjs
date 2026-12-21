// Narrow host for the pinned, single-threaded DuckDB-Wasm bundle.
// The Emscripten runtime stays upstream; only its engine entrypoint is replaced.
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { makeDuckDbEngine, signatureIds } from './emscripten-core.mjs';

const threadsDigest = 'a5d97cd38500219dcd2b446d29c37988193103c93944441a2714d8c663facee3';
const baseDigest = '76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119';

// All data segments in the exact pinned threads module are passive. The
// compiler places their bytes in order in data.bin, and its start method
// performs the atomic/one-time initialization against the imported memory.
function passiveSegments(wasm) {
  let off = 8;
  function leb() {
    let n = 0;
    for (let shift=0; shift<35 && off<wasm.length; shift+=7) {
      const byte = wasm[off++];
      n += (byte & 127) * 2**shift;
      if (byte < 128) return n;
    }
    throw new Error('invalid data-section LEB');
  }
  while (off < wasm.length) {
    const id = wasm[off++];
    const size = leb();
    const end = off + size;
    if (end > wasm.length) throw new Error('truncated section');
    if (id !== 11) { off = end; continue; }
    const count = leb();
    let start = 0;
    const ranges = [];
    for (let i=0; i<count; i++) {
      if (leb() !== 1) throw new Error('expected passive data segment');
      const len = leb();
      ranges.push([start, len]);
      start += len;
      off += len;
    }
    if (off !== end) throw new Error('invalid data-section size');
    return ranges;
  }
  throw new Error('threads lacks passive data section');
}

function reflectPinned(wasm, meta, shared) {
  const digest = createHash('sha256').update(wasm).digest('hex');
  if (digest !== (shared ? threadsDigest : baseDigest)) throw new Error('expected pinned dev128 WebAssembly');
  // Only used at packaging time in the browser path. The original executable
  // module is never instantiated or served there.
  const original = new WebAssembly.Module(wasm);
  const descriptors = WebAssembly.Module.imports(original);
  const publicNames = WebAssembly.Module.exports(original);
  const dylink = WebAssembly.Module.customSections(original, 'dylink.0');
  if (dylink.length !== 1) throw new Error('expected one dylink.0 section');
  return {descriptors, publicNames, dylink: Array.from(new Uint8Array(dylink[0])),
          signatures: signatureIds(wasm, Object.keys(meta.sigLengths).length),
          passiveData: shared ? passiveSegments(wasm) : null};
}

export const reflectPinnedBase = (wasm, meta) => reflectPinned(wasm, meta, false);
export const reflectPinnedThreads = (wasm, meta) => reflectPinned(wasm, meta, true);

export async function loadDuckDbEngine(wasmPath, generatedDir, chunksDir) {
  const wasm = readFileSync(wasmPath);
  const meta = JSON.parse(readFileSync(join(generatedDir, 'w2m_meta.json'), 'utf8'));
  const data = readFileSync(join(generatedDir, 'data.bin'));
  const { registerAll } = await import(pathToFileURL(join(chunksDir, 'index.mjs')));
  return makeDuckDbEngine(reflectPinnedBase(wasm, meta), meta, data, registerAll);
}
