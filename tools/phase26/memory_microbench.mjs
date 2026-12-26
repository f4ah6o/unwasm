import { performance } from 'node:perf_hooks';

const ITERS = 5_000_000;
const SLOTS = 1024;
const MASK = SLOTS - 1;
const PG = 65536;

function makeBaselineMem() {
  const memory = new WebAssembly.Memory({ initial: 2, maximum: 8 });
  let view = new Uint8Array(memory.buffer);
  return {
    w2m_memory: memory,
    get data() {
      if (view.buffer !== memory.buffer) view = new Uint8Array(memory.buffer);
      return view;
    },
    get byte_len() {
      return memory.buffer.byteLength;
    },
    get pages() {
      return memory.buffer.byteLength / PG;
    },
  };
}

const baseLoadI32 = (data, addr, is_le) =>
  is_le && ((addr >>>= 0) & 3) === 0 && data.byteOffset === 0
    ? (data._w2m_i32 || (data._w2m_i32 = new Int32Array(data.buffer, 0, data.byteLength >>> 2)))[addr >>> 2]
    : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getInt32(addr >>> 0, true);
const baseStoreI32 = (data, addr, val, is_le) =>
  is_le && ((addr >>>= 0) & 3) === 0 && data.byteOffset === 0
    ? ((data._w2m_i32 || (data._w2m_i32 = new Int32Array(data.buffer, 0, data.byteLength >>> 2)))[addr >>> 2] = val, undefined)
    : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setInt32(addr >>> 0, val, true);
const baseLoadI64 = (data, addr, is_le) =>
  is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    ? (data._w2m_i64 || (data._w2m_i64 = new BigInt64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3]
    : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getBigInt64(addr >>> 0, true);
const baseStoreI64 = (data, addr, val, is_le) =>
  is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    ? ((data._w2m_i64 || (data._w2m_i64 = new BigInt64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3] = val, undefined)
    : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setBigInt64(addr >>> 0, val, true);
const baseLoadF64 = (data, addr, is_le) =>
  is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    ? (data._w2m_f64 || (data._w2m_f64 = new Float64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3]
    : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getFloat64(addr >>> 0, true);
const baseStoreF64 = (data, addr, val, is_le) =>
  is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    ? ((data._w2m_f64 || (data._w2m_f64 = new Float64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3] = val, undefined)
    : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setFloat64(addr >>> 0, val, true);

function makeFastMem() {
  const memory = new WebAssembly.Memory({ initial: 2, maximum: 8 });
  let cachedBuf = null;
  const mem = {
    w2m_memory: memory,
    data: null,
    pages: 0,
    byte_len: 0,
    _w2m_data: null,
    _w2m_dv_data: null,
    _w2m_u16: null,
    _w2m_i16: null,
    _w2m_i32: null,
    _w2m_i64: null,
    _w2m_f32: null,
    _w2m_f64: null,
    _w2m_dv: null,
    _w2m_sync: null,
  };
  const syncViews = () => {
    const buf = memory.buffer;
    if (buf === cachedBuf) return;
    cachedBuf = buf;
    const len = buf.byteLength;
    const view = new Uint8Array(buf);
    mem.data = view;
    mem.pages = len / PG;
    mem.byte_len = len;
    mem._w2m_data = view;
    mem._w2m_dv_data = null;
    mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f32 = mem._w2m_f64 = mem._w2m_dv = null;
  };
  mem._w2m_sync = syncViews;
  syncViews();
  const rawGrow = memory.grow.bind(memory);
  Object.defineProperty(memory, 'grow', {
    configurable: true,
    writable: true,
    value(delta) {
      const prev = rawGrow(delta);
      syncViews();
      return prev;
    },
  });
  return mem;
}

const fastLoadI32 = (mem, addr, is_le) => {
  const a = addr >>> 0;
  const d = mem.data;
  let v;
  if (is_le && (a & 3) === 0) {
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
};
const fastStoreI32 = (mem, addr, val, is_le) => {
  const a = addr >>> 0;
  const d = mem.data;
  let v;
  if (is_le && (a & 3) === 0) {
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
};
const fastLoadI64 = (mem, addr, is_le) => {
  const a = addr >>> 0;
  const d = mem.data;
  let v;
  if (is_le && (a & 7) === 0) {
    if (mem._w2m_data === d) {
      if ((v = mem._w2m_i64) != null) return v[a >>> 3];
      return (mem._w2m_i64 = new BigInt64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3];
    }
    if (d.byteOffset === 0) {
      mem._w2m_data = d;
      mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_f32 = mem._w2m_f64 = null;
      return (mem._w2m_i64 = new BigInt64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3];
    }
  }
  return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getBigInt64(a, true);
};
const fastStoreI64 = (mem, addr, val, is_le) => {
  const a = addr >>> 0;
  const d = mem.data;
  let v;
  if (is_le && (a & 7) === 0) {
    if (mem._w2m_data === d) {
      if ((v = mem._w2m_i64) != null) { v[a >>> 3] = val; return; }
      (mem._w2m_i64 = new BigInt64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3] = val;
      return;
    }
    if (d.byteOffset === 0) {
      mem._w2m_data = d;
      mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_f32 = mem._w2m_f64 = null;
      (mem._w2m_i64 = new BigInt64Array(d.buffer, 0, Math.floor(d.byteLength / 8)))[a >>> 3] = val;
      return;
    }
  }
  (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setBigInt64(a, val, true);
};
const fastLoadF64 = (mem, addr, is_le) => {
  const a = addr >>> 0;
  const d = mem.data;
  let v;
  if (is_le && (a & 7) === 0) {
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
};
const fastStoreF64 = (mem, addr, val, is_le) => {
  const a = addr >>> 0;
  const d = mem.data;
  let v;
  if (is_le && (a & 7) === 0) {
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
};

function bench(name, fn) {
  fn(50_000);
  const t0 = performance.now();
  const sink = fn(ITERS);
  const ms = performance.now() - t0;
  return { name, ms, sink };
}

const rows = [];
function compare(label, baseFn, fastFn) {
  const b = bench(`${label} (baseline)`, baseFn);
  const f = bench(`${label} (fast)`, fastFn);
  const speedup = b.ms / f.ms;
  rows.push({
    case: label,
    baseline_ms: b.ms.toFixed(1),
    fast_ms: f.ms.toFixed(1),
    speedup: `${speedup.toFixed(2)}x`,
  });
}

const bm = makeBaselineMem();
const fm = makeFastMem();

compare(
  'i32 aligned checked load+store',
  (n) => {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const a = (i & MASK) << 2;
      if ((a >>> 0) > ((bm.byte_len - 4) >>> 0)) throw new Error('oob');
      baseStoreI32(bm.data, a, acc + i, true);
      acc = baseLoadI32(bm.data, a, true);
    }
    return acc;
  },
  (n) => {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const a = (i & MASK) << 2;
      if ((a >>> 0) > ((fm.byte_len - 4) >>> 0)) throw new Error('oob');
      fastStoreI32(fm, a, acc + i, true);
      acc = fastLoadI32(fm, a, true);
    }
    return acc;
  },
);

compare(
  'i32 unaligned checked load+store',
  (n) => {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const a = ((i & MASK) << 2) + 1;
      if ((a >>> 0) > ((bm.byte_len - 4) >>> 0)) throw new Error('oob');
      baseStoreI32(bm.data, a, acc + i, true);
      acc = baseLoadI32(bm.data, a, true);
    }
    return acc;
  },
  (n) => {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const a = ((i & MASK) << 2) + 1;
      if ((a >>> 0) > ((fm.byte_len - 4) >>> 0)) throw new Error('oob');
      fastStoreI32(fm, a, acc + i, true);
      acc = fastLoadI32(fm, a, true);
    }
    return acc;
  },
);

compare(
  'i64 aligned checked load+store',
  (n) => {
    let acc = 0n;
    for (let i = 0; i < n; i++) {
      const a = (i & MASK) << 3;
      if ((a >>> 0) > ((bm.byte_len - 8) >>> 0)) throw new Error('oob');
      baseStoreI64(bm.data, a, acc + 1n, true);
      acc = baseLoadI64(bm.data, a, true);
    }
    return acc;
  },
  (n) => {
    let acc = 0n;
    for (let i = 0; i < n; i++) {
      const a = (i & MASK) << 3;
      if ((a >>> 0) > ((fm.byte_len - 8) >>> 0)) throw new Error('oob');
      fastStoreI64(fm, a, acc + 1n, true);
      acc = fastLoadI64(fm, a, true);
    }
    return acc;
  },
);

compare(
  'f64 aligned checked load+store',
  (n) => {
    let acc = 0.0;
    for (let i = 0; i < n; i++) {
      const a = (i & MASK) << 3;
      if ((a >>> 0) > ((bm.byte_len - 8) >>> 0)) throw new Error('oob');
      baseStoreF64(bm.data, a, acc + 0.5, true);
      acc = baseLoadF64(bm.data, a, true);
    }
    return acc;
  },
  (n) => {
    let acc = 0.0;
    for (let i = 0; i < n; i++) {
      const a = (i & MASK) << 3;
      if ((a >>> 0) > ((fm.byte_len - 8) >>> 0)) throw new Error('oob');
      fastStoreF64(fm, a, acc + 0.5, true);
      acc = fastLoadF64(fm, a, true);
    }
    return acc;
  },
);

compare(
  'f64 unaligned checked load+store',
  (n) => {
    let acc = 0.0;
    for (let i = 0; i < n; i++) {
      const a = ((i & MASK) << 3) + 3;
      if ((a >>> 0) > ((bm.byte_len - 8) >>> 0)) throw new Error('oob');
      baseStoreF64(bm.data, a, acc + 0.5, true);
      acc = baseLoadF64(bm.data, a, true);
    }
    return acc;
  },
  (n) => {
    let acc = 0.0;
    for (let i = 0; i < n; i++) {
      const a = ((i & MASK) << 3) + 3;
      if ((a >>> 0) > ((fm.byte_len - 8) >>> 0)) throw new Error('oob');
      fastStoreF64(fm, a, acc + 0.5, true);
      acc = fastLoadF64(fm, a, true);
    }
    return acc;
  },
);

const GROW_ITERS = 200;
const tGrow0 = performance.now();
for (let i = 0; i < GROW_ITERS; i++) {
  const m = makeBaselineMem();
  baseStoreI32(m.data, 0, i, true);
  m.w2m_memory.grow(1);
  if (baseLoadI32(m.data, 0, true) !== i) throw new Error('grow mismatch');
}
const growBaseMs = performance.now() - tGrow0;
const tGrow1 = performance.now();
for (let i = 0; i < GROW_ITERS; i++) {
  const m = makeFastMem();
  fastStoreI32(m, 0, i, true);
  m.w2m_memory.grow(1);
  if (fastLoadI32(m, 0, true) !== i) throw new Error('grow mismatch');
}
const growFastMs = performance.now() - tGrow1;
rows.push({
  case: `grow invalidation (${GROW_ITERS}x)`,
  baseline_ms: growBaseMs.toFixed(1),
  fast_ms: growFastMs.toFixed(1),
  speedup: `${(growBaseMs / growFastMs).toFixed(2)}x`,
});

console.log(`Memory Fast-Path Microbenchmark (Node ${process.version}, ${ITERS.toLocaleString()} iters/case):`);
console.table(rows);
