import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { unwrapSplit } from './split-effects.mjs';

const [gen, split] = process.argv.slice(2);
const meta = JSON.parse(readFileSync(resolve(gen,'w2m_meta.json'),'utf8'));
const {registerAll} = await import(pathToFileURL(resolve(split,'index.mjs')));
function build(hostThrow) {
  const rt = {
    eh_tags: [0,1,2].map(index=>({index,identity:{val:undefined}})),
    func_packed: meta.funcPacked,
  };
  for(const [sig,len] of Object.entries(meta.sigLengths)) rt[sig] = new Array(len);
  for(const [sig,slot,name] of meta.hostAssigns) {
    assert.equal(name,'env_host_throw');
    rt[sig][slot] = hostThrow;
  }
  registerAll(rt);
  return Object.fromEntries(Object.entries(meta.exportsFn).map(([name,[sig,slot]])=>
    [name,(...args)=>rt[sig][slot](rt,...args)]));
}
const unwrap = value => unwrapSplit(value, () => new Error('guest tag escaped'));
let throwRoot;
const rawOne = build(()=>throwRoot.uncaught());
const other = build(()=>{throw Error('unexpected host entry');});
const one = Object.fromEntries(Object.entries(rawOne).map(([k,f])=>[k,(...a)=>unwrap(f(...a))]));
throwRoot = rawOne;
assert.deepEqual(
  [one.payload(41),one.wide(),one.rethrow_depth(),one.delegate_skip(),one.normal(),one.host_typed()],
  [42,9007199254740993n,42,42,42,49],
);
throwRoot = other;
assert.equal(one.host_typed(),9);
assert.throws(()=>one.uncaught());
assert.throws(()=>one.trap(),/wasm trap: unreachable/);
console.log('Split ESM real MoonBit calls: typed/catch-all, rethrow, delegate, tag identity, uncaught and trap PASS');
