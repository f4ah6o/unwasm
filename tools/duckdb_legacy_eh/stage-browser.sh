#!/usr/bin/env bash
set -euo pipefail
upstream="$(realpath "${1:?usage: stage-browser.sh <run-sql-work-dir> <new-stage-dir>}")/node_modules/@duckdb/duckdb-wasm/dist"
stage="${2:?usage: stage-browser.sh <run-sql-work-dir> <new-stage-dir>}"
[[ ! -e "$stage" ]] || { echo "Stage already exists: $stage" >&2; exit 2; }
mkdir -p "$stage"
stage="$(realpath "$stage")"
(
  cd "$upstream"
  # Pin tool via npx or supply an equivalent, pinned local esbuild path.
  if [[ -n "${ESBUILD:-}" ]]; then builder=("$ESBUILD")
  else builder=(npx --yes esbuild@0.25.12)
  fi
  for module in duckdb-browser duckdb-browser-blocking; do
    "${builder[@]}" "$module.mjs" --bundle --platform=browser --format=esm --outfile="$stage/$module.mjs"
  done
  cp duckdb-base.wasm duckdb-threads.wasm duckdb-browser-threads.worker.js "$stage"
)
# Keep four pthreads ready for the converted SQL run. One is supported
# only for reproducing the earlier boot-size measurement: SQL can block
# while waiting for a newly created Worker. The official control remains
# unchanged. Fail closed if upstream code or the requested profile changes.
node --input-type=module - "$stage" <<'JS'
import {readFileSync,writeFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {join} from 'node:path';
import {brotliCompressSync,gzipSync,constants} from 'node:zlib';
const stage = process.argv[2];
const js = readFileSync(join(stage, 'duckdb-browser-threads.worker.js'), 'utf8');
if (createHash('sha256').update(js).digest('hex') !==
    '775fb540fdae80ae3f2d06189e7883b0d41a03ccf2fc2889d1cec783520c85cd') {
  throw new Error('threads host does not match the pinned package');
}
const stock = 'initMainThread(){for(var e=8;e--;)PThread.allocateUnusedWorker()';
if (js.split(stock).length !== 2) throw new Error('unknown pthread pool initializer');
const warmPool = process.env.W2M_PTHREAD_POOL || '4';
if (!['1','4'].includes(warmPool)) throw new Error('W2M_PTHREAD_POOL must be 1 or 4');
writeFileSync(join(stage, 'duckdb-browser-threads-converted-host.worker.js'),
  js.replace(stock, 'initMainThread(){for(var e='+warmPool+';e--;)PThread.allocateUnusedWorker()'));
for (const name of ['duckdb-browser.mjs', 'duckdb-browser-blocking.mjs',
                    'duckdb-browser-threads.worker.js', 'duckdb-browser-threads-converted-host.worker.js']) {
  const file = join(stage,name), data = readFileSync(file);
  writeFileSync(file+'.br',brotliCompressSync(data,{params:{[constants.BROTLI_PARAM_QUALITY]:6,
    [constants.BROTLI_PARAM_MODE]:constants.BROTLI_MODE_TEXT}}));
  writeFileSync(file+'.gz',gzipSync(data,{level:9}));
}
JS
