// MoonBit source generation for the JS runner that wraps a transpiled batch.
// The runner exports one `call_N(p0, p1)` per generated function plus
// observation accessors for memory, globals and the imported host call count.
import { writeFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { GLOBAL_COUNT, HOST_WRITE_MASK, HOST_XOR } from './generator.mjs'

export function runnerExportNames(funcCount) {
  const names = ['reset', 'mem_data', 'mem_len', 'global_get', 'host_calls', 'host_arg_sum']
  for (let i = 0; i < funcCount; i++) names.push('call_' + i)
  return names
}

export function renderRunnerPkg(modName, funcCount) {
  const exports = runnerExportNames(funcCount).map((n) => `"${n}:${n}"`).join(', ')
  return [
    `import { "${modName}/boot" @boot, "${modName}/rt" @rt }`,
    `options("supported-targets": ["js"], link: { "js": { "exports": [${exports}], "format": "esm" } })`,
    '',
  ].join('\n')
}

export function renderRunnerMbt(funcCount) {
  const lines = [
    'let m : Ref[@boot.Module] = { val: @boot.Module::new(host=make_host()) }',
    'let host_call_count : Ref[Int] = { val: 0 }',
    'let host_arg_acc : Ref[Int] = { val: 0 }',
    '',
    'fn host_fn(rt : @rt.Runtime, p0 : Int) -> Int {',
    '  host_call_count.val = host_call_count.val + 1',
    '  host_arg_acc.val = host_arg_acc.val + p0',
    `  rt.mem.store_i32_unchecked(p0 & ${HOST_WRITE_MASK}, p0 * 3 + 1)`,
    `  (p0 ^ ${HOST_XOR}) + host_call_count.val`,
    '}',
    '',
    'fn make_host() -> @rt.Host { { env_host: host_fn } }',
    '',
    'pub fn reset() -> Unit {',
    '  m.val = @boot.Module::new(host=make_host())',
    '  host_call_count.val = 0',
    '  host_arg_acc.val = 0',
    '}',
    '',
  ]
  for (let i = 0; i < funcCount; i++) {
    lines.push(`pub fn call_${i}(a : Int, b : Int) -> Int { m.val.f${i}(a, b) }`)
  }
  lines.push('', 'pub fn mem_data() -> FixedArray[Byte] { m.val.rt.mem.data }')
  lines.push('pub fn mem_len() -> Int { m.val.rt.mem.byte_len }')
  lines.push('pub fn global_get(i : Int) -> Int {')
  for (let i = 0; i < GLOBAL_COUNT; i++) {
    lines.push(`  if i == ${i} { m.val.rt.g_${i} } else`)
  }
  lines.push('  { 0 }', '}')
  lines.push('pub fn host_calls() -> Int { host_call_count.val }')
  lines.push('pub fn host_arg_sum() -> Int { host_arg_acc.val }')
  return lines.join('\n') + '\n'
}

export function writeRunner(outDir, modName, funcCount) {
  const dir = join(outDir, 'runner_js')
  mkdirSync(dir, { recursive: true })
  writeFileSync(join(dir, 'moon.pkg'), renderRunnerPkg(modName, funcCount))
  writeFileSync(join(dir, 'run.mbt'), renderRunnerMbt(funcCount))
  return dir
}
