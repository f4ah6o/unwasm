import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeDuckDbEngine } from '../duckdb_legacy_eh/emscripten-core.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, '../..');
const tmpRoot = join(tmpdir(), 'unwasm_p26_tmp_d');

function makeMeta({ shared = false, initial = 1, max = 4 } = {}) {
  return {
    schema: 2,
    legacyExceptions: true,
    memShared: shared,
    memInitial: initial,
    memMax: max,
    startCall: shared ? ['fn_sig_0', 0] : null,
    dataWrites: [],
    globalsInit: {},
    table0: [],
    funcPacked: [],
    sigLengths: shared ? { fn_sig_0: 1 } : {},
    imports: [],
    exportsFn: {},
    exportsGlobal: {},
  };
}

function makeRegisterAll(shared = false) {
  return (rt) => {
    if (shared) {
      rt.fn_sig_0[0] = () => ({ $tag: 1, _0: undefined });
    }
  };
}

test('emscripten-core non-shared mem uses plain data properties and syncs on external memory.grow', () => {
  const engine = makeDuckDbEngine(
    { descriptors: [], publicNames: [{ name: 'memory', kind: 'memory' }], dylink: [1, 0], signatures: new Map() },
    makeMeta({ shared: false, initial: 1, max: 4 }),
    new Uint8Array(),
    makeRegisterAll(false),
  );
  const { instance, rt } = engine.instantiate({});
  const { mem } = rt;
  const memory = instance.exports.memory;

  for (const prop of ['data', 'pages', 'byte_len']) {
    const desc = Object.getOwnPropertyDescriptor(mem, prop);
    assert.ok(desc, `missing descriptor for ${prop}`);
    assert.equal(desc.get, undefined, `${prop} should not be a getter on non-shared mem`);
    assert.equal(desc.set, undefined, `${prop} should not be a setter on non-shared mem`);
  }

  assert.equal(mem.pages, 1);
  assert.equal(mem.byte_len, 65536);
  assert.equal(mem._w2m_data, mem.data);
  assert.equal(mem._w2m_i32, null);
  assert.equal(mem._w2m_i64, null);
  assert.equal(mem._w2m_f64, null);
  assert.equal(mem._w2m_dv, null);

  const oldBuf = memory.buffer;
  mem._w2m_i32 = new Int32Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 4));
  mem._w2m_f64 = new Float64Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 8));
  mem._w2m_i64 = new BigInt64Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 8));
  mem._w2m_i32[0] = 0x12345678;
  mem._w2m_f64[1] = Math.PI;
  mem._w2m_i64[2] = -0x0102030405060708n;
  assert.equal(new DataView(oldBuf).getInt32(0, true), 0x12345678);

  assert.equal(memory.grow(0), 1);
  assert.equal(mem.pages, 1);
  assert.equal(mem.byte_len, 65536);
  if (memory.buffer !== oldBuf) {
    assert.equal(oldBuf.byteLength, 0);
    assert.equal(mem._w2m_i32, null);
  } else {
    assert.equal(mem._w2m_i32.buffer, oldBuf);
  }

  assert.equal(memory.grow(2), 1);
  assert.equal(mem.pages, 3);
  assert.equal(mem.byte_len, 3 * 65536);
  assert.notEqual(mem.data.buffer, oldBuf);
  assert.equal(mem.data.buffer, memory.buffer);
  assert.equal(mem._w2m_data, mem.data);
  assert.equal(mem._w2m_i32, null);
  assert.equal(mem._w2m_i64, null);
  assert.equal(mem._w2m_f64, null);
  assert.equal(mem._w2m_dv, null);

  const i32 = new Int32Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 4));
  const f64 = new Float64Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 8));
  const i64 = new BigInt64Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 8));
  assert.equal(i32[0], 0x12345678);
  assert.equal(f64[1], Math.PI);
  assert.equal(i64[2], -0x0102030405060708n);

  const newPageIdx = Math.floor((2 * 65536) / 4);
  assert.equal(i32[newPageIdx], 0);
  i32[newPageIdx] = -42;
  assert.equal(new Int32Array(memory.buffer)[newPageIdx], -42);

  mem._w2m_i32 = i32;
  assert.throws(() => memory.grow(5), RangeError);
  assert.equal(mem.pages, 3);
  assert.equal(mem.byte_len, 3 * 65536);
  assert.equal(mem._w2m_i32, i32);
  assert.equal(mem._w2m_i32[newPageIdx], -42);
});

test('emscripten-core shared mem keeps cross-worker getters and lazily invalidates views on grow', () => {
  const sharedMemory = new WebAssembly.Memory({ initial: 1, maximum: 4, shared: true });
  const engine = makeDuckDbEngine(
    {
      descriptors: [{ module: 'env', name: 'memory', kind: 'memory' }],
      publicNames: [{ name: 'memory', kind: 'memory' }],
      dylink: [1, 0],
      signatures: new Map(),
      passiveData: [[0, 0]],
    },
    makeMeta({ shared: true, initial: 1, max: 4 }),
    new Uint8Array(),
    makeRegisterAll(true),
  );
  const { instance, rt } = engine.instantiate({ env: { memory: sharedMemory } });
  const { mem } = rt;
  assert.equal(instance.exports.memory, sharedMemory);
  assert.ok(mem.data.buffer instanceof SharedArrayBuffer);

  assert.equal(typeof Object.getOwnPropertyDescriptor(mem, 'data').get, 'function');
  assert.equal(typeof Object.getOwnPropertyDescriptor(mem, 'byte_len').get, 'function');
  assert.equal(typeof Object.getOwnPropertyDescriptor(mem, 'pages').get, 'function');
  assert.equal(mem._w2m_i32, null);

  mem._w2m_i32 = new Int32Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 4));
  Atomics.store(mem._w2m_i32, 0, 777);
  assert.equal(sharedMemory.grow(1), 1);
  assert.equal(mem.pages, 2);
  assert.equal(mem.byte_len, 2 * 65536);
  assert.equal(mem._w2m_i32, null);
  const refreshedI32 = new Int32Array(mem.data.buffer, 0, Math.floor(mem.data.byteLength / 4));
  assert.equal(Atomics.load(refreshedI32, 0), 777);
  assert.equal(refreshedI32.length, Math.floor((2 * 65536) / 4));
});

test('fast-path helper semantics: aligned, unaligned, byteOffset, non-multiple-of-8, and restore invalidation', () => {
  const js_sync_mem_views = (mem, data) => {
    const buf = data.buffer;
    const len = data.byteLength;
    if (data.byteOffset === 0) {
      mem._w2m_data = data;
      mem._w2m_dv_data = data;
      mem._w2m_u16 = new Uint16Array(buf, 0, len >>> 1);
      mem._w2m_i16 = new Int16Array(buf, 0, len >>> 1);
      mem._w2m_i32 = new Int32Array(buf, 0, len >>> 2);
      mem._w2m_i64 = new BigInt64Array(buf, 0, len >>> 3);
      mem._w2m_f32 = new Float32Array(buf, 0, len >>> 2);
      mem._w2m_f64 = new Float64Array(buf, 0, len >>> 3);
      mem._w2m_dv = new DataView(buf, 0, len);
    } else {
      mem._w2m_data = null;
      mem._w2m_dv_data = data;
      mem._w2m_u16 = null;
      mem._w2m_i16 = null;
      mem._w2m_i32 = null;
      mem._w2m_i64 = null;
      mem._w2m_f32 = null;
      mem._w2m_f64 = null;
      mem._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
    }
  };

  const loadI16U = (mem, addr, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 1) === 0 && mem._w2m_data === d) return mem._w2m_u16[a >>> 1];
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    return mem._w2m_dv.getUint16(a, true);
  };
  const loadI16S = (mem, addr, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 1) === 0 && mem._w2m_data === d) return mem._w2m_i16[a >>> 1];
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    return mem._w2m_dv.getInt16(a, true);
  };
  const loadI32 = (mem, addr, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 3) === 0 && mem._w2m_data === d) return mem._w2m_i32[a >>> 2];
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    return mem._w2m_dv.getInt32(a, true);
  };
  const loadI64 = (mem, addr, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 7) === 0 && mem._w2m_data === d) return mem._w2m_i64[a >>> 3];
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    return mem._w2m_dv.getBigInt64(a, true);
  };
  const loadF32 = (mem, addr, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 3) === 0 && mem._w2m_data === d) return mem._w2m_f32[a >>> 2];
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    return mem._w2m_dv.getFloat32(a, true);
  };
  const loadF64 = (mem, addr, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 7) === 0 && mem._w2m_data === d) return mem._w2m_f64[a >>> 3];
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    return mem._w2m_dv.getFloat64(a, true);
  };
  const store16 = (mem, addr, val, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 1) === 0 && mem._w2m_data === d) { mem._w2m_u16[a >>> 1] = val & 0xFFFF; return; }
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    mem._w2m_dv.setUint16(a, val & 0xFFFF, true);
  };
  const storeI32 = (mem, addr, val, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 3) === 0 && mem._w2m_data === d) { mem._w2m_i32[a >>> 2] = val; return; }
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    mem._w2m_dv.setInt32(a, val, true);
  };
  const storeI64 = (mem, addr, val, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 7) === 0 && mem._w2m_data === d) { mem._w2m_i64[a >>> 3] = val; return; }
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    mem._w2m_dv.setBigInt64(a, val, true);
  };
  const storeF32 = (mem, addr, val, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 3) === 0 && mem._w2m_data === d) { mem._w2m_f32[a >>> 2] = val; return; }
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    mem._w2m_dv.setFloat32(a, val, true);
  };
  const storeF64 = (mem, addr, val, le = true) => {
    const a = addr >>> 0;
    const d = mem.data;
    if (le && (a & 7) === 0 && mem._w2m_data === d) { mem._w2m_f64[a >>> 3] = val; return; }
    if (mem._w2m_dv_data !== d) js_sync_mem_views(mem, d);
    mem._w2m_dv.setFloat64(a, val, true);
  };

  const mem = { data: new Uint8Array(64) };
  store16(mem, 0, 0x8001);
  assert.equal(loadI16U(mem, 0), 0x8001);
  assert.equal(loadI16S(mem, 0), -32767);
  store16(mem, 1, 0xBEEF);
  assert.equal(loadI16U(mem, 1), 0xBEEF);
  assert.equal(loadI16S(mem, 1), -16657);

  for (const off of [0, 1, 2, 3, 5, 7, 8]) {
    storeI32(mem, off, -0x76543210);
    assert.equal(loadI32(mem, off), -0x76543210);
    storeI64(mem, off, -0x0123456789ABCDEFn);
    assert.equal(loadI64(mem, off), -0x0123456789ABCDEFn);
    storeF32(mem, off, 1.5);
    assert.equal(loadF32(mem, off), 1.5);
    storeF64(mem, off, -3.25);
    assert.equal(loadF64(mem, off), -3.25);
    assert.equal(loadI32(mem, off, false), loadI32(mem, off, true));
    assert.equal(loadI64(mem, off, false), loadI64(mem, off, true));
  }

  const replaced = new Uint8Array(64);
  new Int32Array(replaced.buffer)[0] = 0x55AA55AA;
  mem.data = replaced;
  assert.equal(loadI32(mem, 0), 0x55AA55AA);
  assert.equal(mem._w2m_data, replaced);

  mem.data = new Uint8Array(10);
  storeI64(mem, 0, 0x0102030405060708n);
  assert.equal(loadI64(mem, 0), 0x0102030405060708n);
  store16(mem, 8, 0xCAFE);
  assert.equal(loadI16U(mem, 8), 0xCAFE);

  const backing = new Uint8Array(32);
  mem.data = backing.subarray(3, 19);
  storeI32(mem, 0, 0x11223344);
  assert.equal(loadI32(mem, 0), 0x11223344);
  assert.equal(mem._w2m_data, null);
  assert.equal(new DataView(backing.buffer, 3, 16).getInt32(0, true), 0x11223344);
});

test('transpiled Wasm module preserves exact OOB traps, wraparound, size=0, unaligned, and grow semantics on JS target', () => {
  mkdirSync(tmpRoot, { recursive: true });
  const scratch = mkdtempSync(join(tmpRoot, 'mem-e2e-'));
  try {
    const cli = join(repoRoot, '_build/native/debug/build/cmd/main/main.exe');
    if (!existsSync(cli)) {
      execFileSync('moon', ['build', '--target', 'native', 'cmd/main'], { cwd: repoRoot, stdio: 'inherit' });
    }
    const wasmBytes = Uint8Array.from([
      0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
      0x05, 0x04, 0x01, 0x01, 0x01, 0x03,
      0x07, 0x07, 0x01, 0x03, 0x6d, 0x65, 0x6d, 0x02, 0x00,
    ]);
    const wasmPath = join(scratch, 'mem.wasm');
    const genDir = join(scratch, 'gen');
    writeFileSync(wasmPath, wasmBytes);
    execFileSync(cli, [wasmPath, genDir, 'audit/mem']);

    mkdirSync(join(genDir, 'probe'), { recursive: true });
    writeFileSync(
      join(genDir, 'probe/moon.pkg'),
      `import {\n  "audit/mem/boot" @boot,\n  "audit/mem/rt" @rt,\n}\npkgtype(kind: "executable")\n`,
    );
    writeFileSync(
      join(genDir, 'probe/main.mbt'),
      `fn main {
  let rt = @boot.Module::new().rt
  let mem = rt.mem
  mem.store_16(0, 0x8002)
  if mem.load_i16_u(0) != 0x8002 { abort("i16u aligned") }
  if mem.load_i16_s(0) != -32766 { abort("i16s aligned") }
  mem.store_16(1, 0xBEEF)
  if mem.load_i16_u(1) != 0xBEEF { abort("i16u unaligned") }
  mem.store_i32(4, 0x12345678)
  if mem.load_i32(4) != 0x12345678 { abort("i32 aligned") }
  mem.store_i32(5, -987654321)
  if mem.load_i32(5) != -987654321 { abort("i32 unaligned") }
  mem.store_i64(8, -0x0102030405060708L)
  if mem.load_i64(8) != -0x0102030405060708L { abort("i64 aligned") }
  mem.store_i64(11, 0x0FEDCBA987654321L)
  if mem.load_i64(11) != 0x0FEDCBA987654321L { abort("i64 unaligned") }
  mem.store_f64(24, 3.141592653589793)
  if mem.load_f64(24) != 3.141592653589793 { abort("f64 aligned") }
  mem.store_f64(27, -2.718281828)
  if mem.load_f64(27) != -2.718281828 { abort("f64 unaligned") }

  mem.store_i32(65532, 0xCAFEBABE)
  if mem.load_i32(65532) != 0xCAFEBABE { abort("i32 boundary") }
  mem.fill(65536, 0xAA, 0)
  mem.copy(65536, 65536, 0)

  if mem.grow(0) != 1 { abort("grow 0") }
  if mem.grow(1) != 1 { abort("grow 1") }
  if mem.size() != 2 { abort("size after grow") }
  if mem.load_i32(65532) != 0xCAFEBABE { abort("old byte after grow") }
  mem.store_i32(131068, 0x0D0E0F10)
  if mem.load_i32(131068) != 0x0D0E0F10 { abort("new page after grow") }
  if mem.grow(5) != -1 { abort("grow over max") }

  mem.store_i32(64, 0x12345678)
  let snap = rt.snapshot()
  mem.store_i32(64, 0)
  if mem.grow(1) != 2 { abort("grow to 3") }
  rt.restore(snap)
  if mem.size() != 2 { abort("size after restore") }
  if mem.load_i32(64) != 0x12345678 { abort("data after restore") }

  println("OK")
}
`,
    );
    execFileSync('moon', ['run', '--target', 'js', 'probe'], { cwd: genDir, stdio: 'pipe' });

    const trapCases = [
      ['oob_i32_boundary_plus_1', 'ignore(mem.load_i32(65533))'],
      ['oob_i32_max_u32', 'ignore(mem.load_i32(-1))'],
      ['oob_mem_addr_wrap', 'ignore(mem.load_i32(@rt.mem_addr(0x7FFFFFF0, 0x10)))'],
      ['oob_mem_addr_neg', 'ignore(mem.load_i32(@rt.mem_addr(-1, 1)))'],
      ['oob_i64_boundary_plus_1', 'ignore(mem.load_i64(65529))'],
      ['oob_fill_zero_past_end', 'mem.fill(65537, 0, 0)'],
      ['oob_copy_past_end', 'mem.copy(65535, 0, 2)'],
    ];
    for (const [name, stmt] of trapCases) {
      writeFileSync(
        join(genDir, 'probe/main.mbt'),
        `fn main {\n  let rt = @boot.Module::new().rt\n  let mem = rt.mem\n  ${stmt}\n  println("NO_TRAP")\n}\n`,
      );
      let trapped = false;
      let output = '';
      try {
        execFileSync('moon', ['run', '--target', 'js', 'probe'], { cwd: genDir, stdio: 'pipe' });
      } catch (e) {
        output = String(e.stdout ?? '') + String(e.stderr ?? '');
        trapped = output.includes('wasm trap: out of bounds memory access');
      }
      assert.ok(trapped, `expected OOB trap for ${name}, got: ${output}`);
    }
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
});

test('D1: 4GiB boundary element-count math avoids >>> 1/2/3 ToUint32 wraparound without allocating 4GiB', () => {
  const cases = [
    { byteLength: 0, u16: 0, i32: 0, i64: 0 },
    { byteLength: 65536, u16: 32768, i32: 16384, i64: 8192 },
    { byteLength: 2147483648, u16: 1073741824, i32: 536870912, i64: 268435456 },
    { byteLength: 4294967295, u16: 2147483647, i32: 1073741823, i64: 536870911 },
    { byteLength: 4294967296, u16: 2147483648, i32: 1073741824, i64: 536870912 },
  ];

  // Confirm why >>> 1/2/3 is broken at 4 GiB (2^32 bytes = 65536 Wasm pages)
  assert.equal(4294967296 >>> 1, 0);
  assert.equal(4294967296 >>> 2, 0);
  assert.equal(4294967296 >>> 3, 0);

  for (const c of cases) {
    assert.equal(Math.floor(c.byteLength / 2), c.u16, `u16 count for ${c.byteLength}`);
    assert.equal(Math.floor(c.byteLength / 4), c.i32, `i32 count for ${c.byteLength}`);
    assert.equal(Math.floor(c.byteLength / 8), c.i64, `i64 count for ${c.byteLength}`);
  }
});

test('D2: lazy per-type view refresh covers all 13 memory correctness cases', () => {
  const syncMemViews = (mem, data) => {
    mem._w2m_data = data.byteOffset === 0 ? data : null;
    mem._w2m_dv_data = null;
    mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f32 = mem._w2m_f64 = mem._w2m_dv = null;
  };
  const makeLazyAccessors = () => ({
    loadI32(mem, addr, le = true) {
      const a = addr >>> 0;
      const d = mem.data;
      let v;
      if (le && (a & 3) === 0) {
        if (mem._w2m_data === d) {
          if ((v = mem._w2m_i32) != null) return v[a >>> 2];
          return (mem._w2m_i32 = new Int32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2];
        }
        if (d.byteOffset === 0) {
          mem._w2m_data = d;
          mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i64 = mem._w2m_f32 = mem._w2m_f64 = null;
          return (mem._w2m_i32 = new Int32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2];
        }
      }
      return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getInt32(a, true);
    },
    storeI32(mem, addr, val, le = true) {
      const a = addr >>> 0;
      const d = mem.data;
      let v;
      if (le && (a & 3) === 0) {
        if (mem._w2m_data === d) {
          if ((v = mem._w2m_i32) != null) { v[a >>> 2] = val; return; }
          (mem._w2m_i32 = new Int32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2] = val;
          return;
        }
        if (d.byteOffset === 0) {
          mem._w2m_data = d;
          mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i64 = mem._w2m_f32 = mem._w2m_f64 = null;
          (mem._w2m_i32 = new Int32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2] = val;
          return;
        }
      }
      (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setInt32(a, val, true);
    },
    loadF32(mem, addr, le = true) {
      const a = addr >>> 0;
      const d = mem.data;
      let v;
      if (le && (a & 3) === 0) {
        if (mem._w2m_data === d) {
          if ((v = mem._w2m_f32) != null) return v[a >>> 2];
          return (mem._w2m_f32 = new Float32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2];
        }
        if (d.byteOffset === 0) {
          mem._w2m_data = d;
          mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f64 = null;
          return (mem._w2m_f32 = new Float32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2];
        }
      }
      return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getFloat32(a, true);
    },
    storeF32(mem, addr, val, le = true) {
      const a = addr >>> 0;
      const d = mem.data;
      let v;
      if (le && (a & 3) === 0) {
        if (mem._w2m_data === d) {
          if ((v = mem._w2m_f32) != null) { v[a >>> 2] = val; return; }
          (mem._w2m_f32 = new Float32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2] = val;
          return;
        }
        if (d.byteOffset === 0) {
          mem._w2m_data = d;
          mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f64 = null;
          (mem._w2m_f32 = new Float32Array(d.buffer, 0, Math.floor(d.byteLength / 4)))[a >>> 2] = val;
          return;
        }
      }
      (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setFloat32(a, val, true);
    },
    loadF64(mem, addr, le = true) {
      const a = addr >>> 0;
      const d = mem.data;
      let v;
      if (le && (a & 7) === 0) {
        if (mem._w2m_data === d) {
          if ((v = mem._w2m_f64) != null) return v[a >>> 3];
          return (mem._w2m_f64 = new Float64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3];
        }
        if (d.byteOffset === 0) {
          mem._w2m_data = d;
          mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f32 = null;
          return (mem._w2m_f64 = new Float64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3];
        }
      }
      return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getFloat64(a, true);
    },
    storeF64(mem, addr, val, le = true) {
      const a = addr >>> 0;
      const d = mem.data;
      let v;
      if (le && (a & 7) === 0) {
        if (mem._w2m_data === d) {
          if ((v = mem._w2m_f64) != null) { v[a >>> 3] = val; return; }
          (mem._w2m_f64 = new Float64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3] = val;
          return;
        }
        if (d.byteOffset === 0) {
          mem._w2m_data = d;
          mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f32 = null;
          (mem._w2m_f64 = new Float64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3] = val;
          return;
        }
      }
      (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setFloat64(a, val, true);
    },
  });
  const ops = makeLazyAccessors();

  // Case 1, 2, 3, 8, 9: successful growth, failed growth, grow(0), external growth, detached old buffer
  const engine = makeDuckDbEngine(
    { descriptors: [], publicNames: [{ name: 'memory', kind: 'memory' }], dylink: [1, 0], signatures: new Map() },
    makeMeta({ shared: false, initial: 1, max: 3 }),
    new Uint8Array(),
    makeRegisterAll(false),
  );
  const { instance, rt } = engine.instantiate({});
  const mem = rt.mem;
  const wasmMem = instance.exports.memory;
  assert.equal(mem._w2m_i32, null);
  ops.storeI32(mem, 0, 0x11223344);
  assert.ok(mem._w2m_i32 instanceof Int32Array);
  assert.equal(mem._w2m_f64, null); // only i32 was materialized
  assert.equal(mem._w2m_i64, null);

  const bufBefore = wasmMem.buffer;
  assert.equal(wasmMem.grow(0), 1); // grow(0)
  if (wasmMem.buffer !== bufBefore) {
    assert.equal(bufBefore.byteLength, 0);
    assert.equal(mem._w2m_i32, null);
  }
  assert.equal(ops.loadI32(mem, 0), 0x11223344);
  const bufAfterGrow0 = wasmMem.buffer;
  const i32BeforeFail = mem._w2m_i32;

  assert.throws(() => wasmMem.grow(10), RangeError); // failed growth
  assert.equal(mem._w2m_i32, i32BeforeFail);
  assert.equal(mem._w2m_i32.buffer, bufAfterGrow0);
  assert.equal(ops.loadI32(mem, 0), 0x11223344);

  assert.equal(wasmMem.grow(1), 1); // successful + external growth
  assert.equal(bufAfterGrow0.byteLength, 0); // old buffer is detached
  assert.equal(mem._w2m_i32, null); // invalidated lazily
  assert.equal(ops.loadI32(mem, 0), 0x11223344);
  assert.equal(mem._w2m_i32.buffer, wasmMem.buffer);
  assert.equal(mem._w2m_f64, null); // untouched view stays unallocated

  // Case 4 & 6: imported shared memory (SharedArrayBuffer)
  const sharedMem = new WebAssembly.Memory({ initial: 1, maximum: 3, shared: true });
  const sharedEngine = makeDuckDbEngine(
    {
      descriptors: [{ module: 'env', name: 'memory', kind: 'memory' }],
      publicNames: [{ name: 'memory', kind: 'memory' }],
      dylink: [1, 0],
      signatures: new Map(),
      passiveData: [[0, 0]],
    },
    makeMeta({ shared: true, initial: 1, max: 3 }),
    new Uint8Array(),
    makeRegisterAll(true),
  );
  const sharedInst = sharedEngine.instantiate({ env: { memory: sharedMem } });
  const sMem = sharedInst.rt.mem;
  ops.storeI32(sMem, 0, 42);
  assert.equal(sharedMem.grow(1), 1);
  assert.equal(ops.loadI32(sMem, 0), 42);
  assert.equal(sMem._w2m_i32.buffer, sharedMem.buffer);

  // Case 5: host-side replacement without calling syncViews
  const hostBuf = new Uint8Array(128);
  new Int32Array(hostBuf.buffer)[0] = 0x55667788;
  mem.data = hostBuf;
  assert.equal(ops.loadI32(mem, 0), 0x55667788);
  assert.equal(mem._w2m_data, hostBuf);
  assert.equal(mem._w2m_i32.buffer, hostBuf.buffer);

  // Case 7: callback reentry that grows memory mid-sequence
  const cbEngine = makeDuckDbEngine(
    { descriptors: [], publicNames: [{ name: 'memory', kind: 'memory' }], dylink: [1, 0], signatures: new Map() },
    makeMeta({ shared: false, initial: 1, max: 3 }),
    new Uint8Array(),
    makeRegisterAll(false),
  );
  const cbInst = cbEngine.instantiate({});
  const cMem = cbInst.rt.mem;
  const cWasm = cbInst.instance.exports.memory;
  ops.storeI32(cMem, 4, 123);
  const reenter = () => {
    cWasm.grow(1);
    ops.storeI32(cMem, 65536, 999);
  };
  reenter();
  assert.equal(ops.loadI32(cMem, 4), 123);
  assert.equal(ops.loadI32(cMem, 65536), 999);

  // Case 10: snapshot/restore (suspension/resumption) simulation
  const snapData = cMem.data.slice();
  cWasm.grow(1);
  ops.storeI32(cMem, 4, 0);
  cMem.data = snapData;
  syncMemViews(cMem, snapData);
  assert.equal(ops.loadI32(cMem, 4), 123);
  assert.equal(cMem._w2m_i32.buffer, snapData.buffer);

  // Case 11: unaligned accesses
  ops.storeI32(cMem, 5, -13579);
  assert.equal(ops.loadI32(cMem, 5), -13579);
  ops.storeF64(cMem, 3, -6.25);
  assert.equal(ops.loadF64(cMem, 3), -6.25);

  // Case 12: OOB traps via DataView fallback
  assert.throws(() => new DataView(cMem.data.buffer).getInt32(cMem.data.byteLength - 3, true), RangeError);
  assert.throws(() => new DataView(cMem.data.buffer).getFloat64(cMem.data.byteLength - 7, true), RangeError);

  // Case 13: sNaN exact bits preserved across aligned TypedArray fast path, unaligned DataView, and grow.
  // Note: JS DataView.getFloat32 converts f32->f64 Number which quiets f32 sNaN (0x7f800001 -> 0x7fc00001);
  // raw f32 bit preservation uses integer 32-bit storage, while f64 sNaN preserves all 64 bits directly.
  const f32SnanBits = 0x7f800001; // f32 signaling NaN
  ops.storeI32(cMem, 16, f32SnanBits | 0); // aligned fast path
  ops.storeI32(cMem, 21, f32SnanBits | 0); // unaligned DataView fallback
  const f32Bits = new DataView(cMem.data.buffer);
  assert.equal(f32Bits.getUint32(16, true), f32SnanBits);
  assert.equal(f32Bits.getUint32(21, true), f32SnanBits);
  const f32Tmp = new DataView(new ArrayBuffer(4));
  f32Tmp.setUint32(0, f32SnanBits, true);
  const f32Number = f32Tmp.getFloat32(0, true);
  ops.storeF32(cMem, 24, f32Number);
  assert.ok(Number.isNaN(ops.loadF32(cMem, 24)));

  const f64SnanBits = 0x7ff0000000000001n; // f64 signaling NaN
  const f64Tmp = new DataView(new ArrayBuffer(8));
  f64Tmp.setBigUint64(0, f64SnanBits, true);
  const f64Snan = f64Tmp.getFloat64(0, true);
  ops.storeF64(cMem, 32, f64Snan); // aligned fast path
  ops.storeF64(cMem, 43, f64Snan); // unaligned DataView fallback
  const f64Bits = new DataView(cMem.data.buffer);
  assert.equal(f64Bits.getBigUint64(32, true), f64SnanBits);
  assert.equal(f64Bits.getBigUint64(43, true), f64SnanBits);
});
