// Optional cold-start packaging for classic Workers only. Keep the generated
// MoonBit JS (don't switch back to Wasm); load a chunk on its first call.
import {readFileSync, writeFileSync, statSync, existsSync, mkdirSync} from 'node:fs';
import {resolve, join} from 'node:path';
import {spawn} from 'node:child_process';
import {promisify} from 'node:util';
import {brotliCompress, constants} from 'node:zlib';

const [rawArg, compactArg, outputArg] = process.argv.slice(2);
if (!rawArg || !compactArg || !outputArg || existsSync(outputArg)) {
  throw new Error('usage: lazy-split.mjs <raw-split> <compacted-split> <new-lazy-split>');
}
const [raw,compact,out] = [rawArg,compactArg,outputArg].map(p => resolve(p));
const source = readFileSync(join(raw,'index.mjs'),'utf8');
const names = [...source.matchAll(/^import \* as (chunk_\d+) from "\.\/(chunk_\d+)\.mjs";$/gm)]
  .map(([,name,path]) => {
    if (name !== path) throw new Error('split chunk alias mismatch');
    return name;
  });
const ids = new Map(names.map((name,i)=>[name,i]));
const rows = [];
const destinations = new Set();
for (const line of source.split('\n')) {
  if (!line.startsWith('  rt.fn_sig_')) continue;
  const m = /^  rt\.fn_sig_(\d+)\[(\d+)\] = (chunk_\d+)\.f_(\d+)(_eh)?;$/ .exec(line);
  if (!m || !ids.has(m[3])) throw new Error('unsupported index registration: '+line);
  const fnId = Number(m[4]);
  if (!Number.isSafeInteger(fnId) || fnId < 0 || fnId > 0x7fffffff) {
    throw new Error('function index exceeds 31-bit lazy registry limit: ' + m[4]);
  }
  const encodedFn = (fnId | (m[5] ? 0x80000000 : 0)) >>> 0;
  const key = m[1]+':'+m[2];
  if (destinations.has(key)) throw new Error('duplicate index registration '+key);
  destinations.add(key);
  rows.push([Number(m[1]),Number(m[2]),ids.get(m[3]),encodedFn]);
}
if (!names.length || !rows.length) throw new Error('empty split graph');
const registry = Buffer.alloc(rows.length*16);
for (let i=0;i<rows.length;i++) rows[i].forEach((n,j)=>registry.writeUInt32LE(n,i*16+j*4));
mkdirSync(out,{recursive:true});
const br = promisify(brotliCompress);
async function compress(name) {
  const data = readFileSync(join(out,name));
  const encoded = await br(data,{params:{[constants.BROTLI_PARAM_QUALITY]:6}});
  writeFileSync(join(out,name+'.br'),encoded);
  return [data.length,encoded.length];
}
writeFileSync(join(out,'register.bin'),registry);
writeFileSync(join(out,'index.mjs'),`
const names = ${JSON.stringify(names)};
const registry = await fetch(new URL('./register.bin',import.meta.url));
if (!registry.ok) throw new Error('could not load lazy Wasm-to-MoonBit registrations');
const buf = new DataView(await registry.arrayBuffer());
if (buf.byteLength !== ${registry.length}) throw new Error('registry length mismatch');
const byChunk = names.map(() => []);
for (let i=0;i<buf.byteLength;i+=16) {
  const sig = buf.getUint32(i,true), slot = buf.getUint32(i+4,true);
  const chunk = buf.getUint32(i+8,true), rawFn = buf.getUint32(i+12,true);
  const fnName = 'f_' + (rawFn & 0x7fffffff) + ((rawFn & 0x80000000) ? '_eh' : '');
  byChunk[chunk].push(['fn_sig_'+sig,slot,fnName]);
}
const loaded = new Array(names.length);
export function registerAll(rt) {
  if (typeof importScripts !== 'function') throw new Error('lazy split requires a classic Worker');
  for (let chunk=0;chunk<names.length;chunk++) {
    for (const [key,slot,fn] of byChunk[chunk]) {
      rt[key][slot] = (...args) => {
        let exports = loaded[chunk];
        if (exports === undefined) {
          importScripts(new URL('./'+names[chunk]+'.js',import.meta.url).href);
          exports = globalThis.__w2mChunk;
          globalThis.__w2mChunk = undefined;
          if (!exports || typeof exports[fn] !== 'function') throw new Error('chunk omitted '+fn);
          loaded[chunk] = exports;
        }
        for (const [k,s,f] of byChunk[chunk]) rt[k][s] = exports[f];
        return exports[fn](...args);
      };
    }
  }
}
`);
const binary = process.env.ESBUILD || 'esbuild';
const sizes = await Promise.all(['index.mjs','register.bin'].map(compress));
const pending = names.slice();
const jobs = Number(process.env.W2M_COMPACT_JOBS || 2);
if (!Number.isInteger(jobs) || jobs < 1 || jobs > 16) throw new Error('invalid job count');
let done = 0;
await Promise.all(Array.from({length:jobs},async()=>{
  for (;;) {
    const name = pending.shift();
    if (!name) return;
    const input = join(compact,name+'.mjs'), target = join(out,name+'.js');
    await new Promise((ok,err)=>{
      const c = spawn(binary,[input,'--format=iife','--global-name=__w2mChunk','--target=es2022',
        '--minify-whitespace','--log-level=error','--outfile='+target],{stdio:['ignore','ignore','inherit']});
      c.once('error',err); c.once('exit',(code,signal)=>code===0?ok():err(new Error('esbuild '+(signal || code))));
    });
    sizes.push(await compress(name+'.js'));
    if (++done % 32 === 0) console.log('packed lazy',done,'/',names.length);
  }
}));
console.log(JSON.stringify({chunks:names.length,registrations:rows.length,
  identity:sizes.reduce((n,v)=>n+v[0],0),brotli:sizes.reduce((n,v)=>n+v[1],0)}));
