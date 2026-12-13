// Narrow host for the pinned, single-threaded DuckDB-Wasm bundle.
// The Emscripten runtime stays upstream; only its engine entrypoint is replaced.
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { makeDuckDbEngine, signatureIds } from './emscripten-core.mjs';

const baseDigest = '76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119';

export function reflectPinnedBase(wasm, meta) {
  const digest = createHash('sha256').update(wasm).digest('hex');
  if (digest !== baseDigest) throw new Error('expected pinned dev128 base WebAssembly');
  // Only used at packaging time in the browser path. The original executable
  // module is never instantiated or served there.
  const original = new WebAssembly.Module(wasm);
  const descriptors = WebAssembly.Module.imports(original);
  const publicNames = WebAssembly.Module.exports(original);
  const dylink = WebAssembly.Module.customSections(original, 'dylink.0');
  if (dylink.length !== 1) throw new Error('expected one dylink.0 section');
  return {descriptors, publicNames, dylink: Array.from(new Uint8Array(dylink[0])),
          signatures: signatureIds(wasm, Object.keys(meta.sigLengths).length)};
}

export async function loadDuckDbEngine(wasmPath, generatedDir, chunksDir) {
  const wasm = readFileSync(wasmPath);
  const meta = JSON.parse(readFileSync(join(generatedDir, 'w2m_meta.json'), 'utf8'));
  const data = readFileSync(join(generatedDir, 'data.bin'));
  const { registerAll } = await import(pathToFileURL(join(chunksDir, 'index.mjs')));
  return makeDuckDbEngine(reflectPinnedBase(wasm, meta), meta, data, registerAll);
}
