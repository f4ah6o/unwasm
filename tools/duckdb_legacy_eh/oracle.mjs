import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const bytes = readFileSync(process.argv[2]);
const make = async (host_throw) =>
  (await WebAssembly.instantiate(bytes, {env: {host_throw}})).instance.exports;
let chosen;
const a = await make(() => { throw new WebAssembly.Exception(chosen, [35]); });
const b = await make(() => {});
const values = [a.payload(41), a.wide(), a.rethrow_depth(), a.delegate_skip(), a.normal()];
chosen = a.tag_a;
values.push(a.host_typed());
chosen = b.tag_a;
values.push(a.host_typed());
assert.throws(() => a.uncaught(), e => e.is(a.tag_a) && e.getArg(a.tag_a, 0) === 42);
assert.throws(() => a.trap(), WebAssembly.RuntimeError);
assert.deepEqual(values, [42, 9007199254740993n, 42, 42, 42, 42, 9]);
console.log(values.join(','));
