// Preserve the split ESM graph; transform each file without bundling or
// changing public export names. Compress both JS and data as HTTP assets.
import {createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync} from 'node:fs';
import {resolve, join} from 'node:path';
import {spawn} from 'node:child_process';
import {pipeline} from 'node:stream/promises';
import {createBrotliCompress, createGzip, constants} from 'node:zlib';
import { browserMeta } from './browser-meta.mjs';

const [splitArg, generatedArg, stageArg] = process.argv.slice(2);
if (!splitArg || !generatedArg || !stageArg || existsSync(stageArg)) {
  throw new Error('usage: compact-split.mjs <raw-split> <generated> <new-output-dir>');
}
const [split,generated,stage] = [splitArg,generatedArg,stageArg].map(p=>resolve(p));
const inputs = readdirSync(split).filter(name => /^[a-zA-Z0-9_]+\.mjs$/.test(name));
if (!inputs.includes('index.mjs')) throw new Error('no split index.mjs');
const esbuild = process.env.ESBUILD || 'esbuild';
const limit = Number(process.env.W2M_COMPACT_JOBS || 2);
if (!Number.isInteger(limit) || limit < 1 || limit > 16) throw new Error('invalid job count');
const js = join(stage,'split');
const meta = join(stage,'meta');
mkdirSync(js,{recursive:true}); mkdirSync(meta);
function run(args) {
  return new Promise((r,j)=>{
    const child = spawn(esbuild,args,{stdio:['ignore','ignore','inherit']});
    child.once('error',j); child.once('exit',(code,signal) => code === 0 ? r() : j(new Error('esbuild exit '+(signal || code))));
  });
}
const bytes = p => statSync(p).size;
async function compressors(file, quality) {
  await Promise.all([
    pipeline(createReadStream(file),createGzip({level:9}),createWriteStream(file+'.gz')),
    pipeline(createReadStream(file),createBrotliCompress({params:{
      [constants.BROTLI_PARAM_QUALITY]:quality,
      [constants.BROTLI_PARAM_MODE]: file.endsWith('.mjs') ? constants.BROTLI_MODE_TEXT : constants.BROTLI_MODE_GENERIC,
    }}),createWriteStream(file+'.br')),
  ]);
  return {gzip:bytes(file+'.gz'),brotli:bytes(file+'.br')};
}
const queue = inputs.slice().sort((a,b)=>bytes(join(split,b))-bytes(join(split,a)));
let done = 0;
const totals = {raw:0,minified:0,gzip:0,brotli:0};
const quality = Number(process.env.W2M_BROTLI_QUALITY || 6);
if (!Number.isInteger(quality) || quality < 0 || quality > 11) throw new Error('invalid Brotli quality');
await Promise.all(Array.from({length:limit},async()=>{
  for (;;) {
    const name = queue.shift();
    if (!name) return;
    const input = join(split,name), file = join(js,name);
    // The index is a single function with tens of thousands of assignments;
    // leave it intact and compress it rather than taxing the minifier for a
    // tiny additional transfer saving.
    if (name === 'index.mjs') await pipeline(createReadStream(input),createWriteStream(file));
    else await run([input,'--format=esm','--target=es2022','--minify','--legal-comments=eof','--log-level=error','--outfile='+file]);
    const sizes = await compressors(file,quality);
    totals.raw += bytes(input);
    totals.minified += bytes(file);
    totals.gzip += sizes.gzip;
    totals.brotli += sizes.brotli;
    if (++done % 32 === 0) console.log('compacted',done,'/',inputs.length);
  }
}));
const data = {};
for (const name of ['data.bin','w2m_meta.json']) {
  const source = join(generated,name);
  const target = join(meta,name);
  if (name === 'w2m_meta.json') {
    writeFileSync(target, JSON.stringify(browserMeta(JSON.parse(readFileSync(source,'utf8')))));
  } else await pipeline(createReadStream(source),createWriteStream(target));
  data[name] = {raw:bytes(target), ...await compressors(target,quality)};
}
console.log(JSON.stringify({modules:done,brotliQuality:quality,js:totals,assets:data}));
