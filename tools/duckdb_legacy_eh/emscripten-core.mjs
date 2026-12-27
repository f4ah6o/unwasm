// Host-neutral ABI for the pinned DuckDB-Wasm modules.
import { splitOk, unwrapSplit, wrapWasmException, unwrapWasmException } from './split-effects.mjs';

const pg = 65536;
const MAX_SHARED_PAGES = 32767;
const mask = (1 << 20) - 1;
// (module (import "" "" (memory 0 32767 shared)))
// Uses Wasm's native import type check to enforce maximum <= 32767 on external
// shared memories (SharedArrayBuffer.maxByteLength is not usable for Wasm memories).
// Lazy-initialized so importing emscripten-core.mjs for non-shared Pure-JS mode
// does not touch WebAssembly when globalThis.WebAssembly === undefined.
let sharedMemoryMaxCheckModule = null;
function getSharedMemoryMaxCheckModule() {
  if (sharedMemoryMaxCheckModule !== null) return sharedMemoryMaxCheckModule;
  if (typeof WebAssembly === 'undefined' || typeof WebAssembly.Module !== 'function') {
    throw new TypeError('shared memory requires WebAssembly.Module');
  }
  sharedMemoryMaxCheckModule = new WebAssembly.Module(new Uint8Array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x02, 0x09, 0x01, 0x00, 0x00, 0x02, 0x03, 0x00, 0xff, 0xff, 0x01,
  ]));
  return sharedMemoryMaxCheckModule;
}
export function assertSharedMemoryMaxPages(memory) {
  if (typeof WebAssembly === 'undefined' || typeof WebAssembly.Memory !== 'function') {
    throw new TypeError('shared memory requires WebAssembly.Memory');
  }
  if (!(memory instanceof WebAssembly.Memory) || !(memory.buffer instanceof SharedArrayBuffer)) {
    throw new TypeError('expected a shared WebAssembly.Memory');
  }
  if (memory.buffer.byteLength > MAX_SHARED_PAGES * pg) {
    throw new WebAssembly.RuntimeError(
      `shared memory exceeds generated 31-bit address range (${MAX_SHARED_PAGES} pages)`,
    );
  }
  try {
    new WebAssembly.Instance(getSharedMemoryMaxCheckModule(), { '': { '': memory } });
  } catch (error) {
    if (error instanceof WebAssembly.LinkError) {
      throw new WebAssembly.RuntimeError(
        `shared memory maximum exceeds generated 31-bit address range (${MAX_SHARED_PAGES} pages)`,
        { cause: error },
      );
    }
    throw error;
  }
}
const signed = (v) => typeof v === 'bigint' ? BigInt.asIntN(64, v) : v;
const internal = (v) => typeof v === 'bigint' ? BigInt.asUintN(64, v) : v;
const convertResult = (v, f) => Array.isArray(v) ? v.map(f) : f(v);
function leb(n) {
  const bytes = [];
  do {
    bytes.push((n & 127) | (n > 127 ? 128 : 0));
    n >>>= 7;
  } while (n);
  return bytes;
}
export function customsOnlyBytes(dylink) {
  const name = new TextEncoder().encode('dylink.0');
  const nameLen = leb(name.length);
  const bodyLen = leb(nameLen.length + name.length + dylink.length);
  const head = [0, 97, 115, 109, 1, 0, 0, 0, 0, ...bodyLen, ...nameLen];
  const bytes = new Uint8Array(head.length + name.length + dylink.length);
  bytes.set(head);
  bytes.set(name, head.length);
  bytes.set(dylink, head.length + name.length);
  return bytes;
}
// The split metadata uses the first occurrence of each Wasm function type
// as its canonical signature ID. Recover the same ordering for JS callbacks
// that Emscripten inserts after Runtime creation.
export function signatureIds(wasm, expected) {
  let p = 8;
  function u32() {
    let out = 0;
    for (let shift = 0; shift < 35 && p < wasm.length; shift += 7) {
      const b = wasm[p++];
      out += (b & 127) * 2 ** shift;
      if (b < 128) return out;
    }
    throw new Error('invalid Wasm u32');
  }
  const codes = new Map([[0x7f,'i'],[0x7e,'j'],[0x7d,'f'],[0x7c,'d'],[0x70,'r'],[0x6f,'e']]);
  const map = new Map();
  const all = new Set();
  while (p < wasm.length) {
    const section = wasm[p++];
    const bytes = u32();
    const end = p + bytes;
    if (end > wasm.length) throw new Error('truncated Wasm section');
    if (section !== 1) { p = end; continue; }
    const count = u32();
    for (let i=0; i<count; i++) {
      if (wasm[p++] !== 0x60) throw new Error('unsupported Wasm type form');
      const args = u32();
      const params = Array.from({length:args},()=>wasm[p++]);
      const results = u32();
      const returns = Array.from({length:results},()=>wasm[p++]);
      const key = JSON.stringify([params,returns]);
      if (all.has(key)) continue;
      const sid = all.size;
      all.add(key);
      if (returns.length <= 1 && [...params,...returns].every(x=>codes.has(x))) {
        const sig = (returns.length ? codes.get(returns[0]) : 'v') + params.map(x=>codes.get(x)).join('');
        map.set(sig,sid);
      }
    }
    break;
  }
  if (all.size !== expected) throw new Error('canonical signature metadata mismatch');
  return map;
}

function initializer(source, runtime) {
  if (typeof source === 'number') return source;
  if (Array.isArray(source)) return source.map(x => internal(BigInt(x.slice(0, -1))));
  if (/^g_\d+$/.test(source)) return runtime[source];
  if (/^-?\d+n$/.test(source)) return internal(BigInt(source.slice(0, -1)));
  const view = new DataView(new ArrayBuffer(8));
  const [kind, bits] = source.split(':');
  if (kind === 'f32') {
    view.setInt32(0, Number(bits), true);
    return view.getFloat32(0, true);
  }
  if (kind === 'f64') {
    view.setBigInt64(0, BigInt(bits), true);
    return view.getFloat64(0, true);
  }
  throw new Error('unhandled global initializer: ' + source);
}

export function makeDuckDbEngine({
  descriptors, publicNames, dylink, signatures, passiveData = null,
}, meta, data, registerAll, options = {}) {
  const metadataBytes = customsOnlyBytes(Uint8Array.from(dylink));
  const shared = passiveData !== null;
  const hasWebAssembly =
    typeof WebAssembly !== 'undefined' && typeof WebAssembly.Module === 'function';
  if (shared && !hasWebAssembly) {
    throw new TypeError('shared DuckDB mode requires WebAssembly');
  }
  const pureJs = !shared ? (options?.pureJs ?? null) : null;
  const metadataOnly = hasWebAssembly ? new WebAssembly.Module(metadataBytes) : null;
  if (meta.schema !== 2 || !meta.legacyExceptions || meta.memShared !== shared ||
      (meta.startCall !== null) !== shared || (shared && meta.dataWrites.length !== 0)) {
    throw new Error('unexpected generated ABI/wasm profile');
  }
  if (shared && passiveData.at(-1)?.reduce((a,b)=>a+b,0) !== data.length) {
    throw new Error('passive data metadata length mismatch');
  }

  function instantiate(imports) {
    let memory;
    if (shared) {
      memory = imports.env?.memory;
      if (!(memory instanceof WebAssembly.Memory) || !(memory.buffer instanceof SharedArrayBuffer)) {
        throw new Error('threads needs Emscripten’s imported shared env.memory');
      }
      assertSharedMemoryMaxPages(memory);
    } else if (hasWebAssembly && !pureJs) {
      memory = new WebAssembly.Memory({initial: meta.memInitial, maximum: meta.memMax});
    } else if (pureJs && typeof pureJs.createMemory === 'function') {
      memory = pureJs.createMemory({initial: meta.memInitial, maximum: meta.memMax});
      if (!memory || !(memory.buffer instanceof ArrayBuffer) || typeof memory.grow !== 'function') {
        throw new TypeError('pureJs.createMemory must return an ArrayBuffer-backed memory with grow()');
      }
    } else {
      throw new TypeError('non-shared instantiation without WebAssembly requires a pureJs adapter');
    }
    let cachedBuf = null;
    let view = null;
    let cachedLen = 0;
    let cachedPages = 0;
    const mem = {
      w2m_memory: memory,
      data: null,
      pages: 0,
      byte_len: 0,
      max_pages: shared ? Math.min(meta.memMax, MAX_SHARED_PAGES) : meta.memMax,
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
      if (buf === cachedBuf && view !== null) return;
      cachedBuf = buf;
      cachedLen = buf.byteLength;
      cachedPages = cachedLen / pg;
      view = new Uint8Array(buf);
      mem._w2m_data = view;
      mem._w2m_dv_data = null;
      mem._w2m_u16 = mem._w2m_i16 = mem._w2m_i32 = mem._w2m_i64 = mem._w2m_f32 = mem._w2m_f64 = mem._w2m_dv = null;
      if (!shared) {
        mem.data = view;
        mem.pages = cachedPages;
        mem.byte_len = cachedLen;
      }
    };
    mem._w2m_sync = syncViews;
    syncViews();
    if (shared) {
      Object.defineProperties(mem, {
        data: {
          configurable: true,
          enumerable: true,
          get() {
            if (memory.buffer !== cachedBuf) syncViews();
            return view;
          },
        },
        pages: {
          configurable: true,
          enumerable: true,
          get() {
            if (memory.buffer !== cachedBuf) syncViews();
            return cachedPages;
          },
        },
        byte_len: {
          configurable: true,
          enumerable: true,
          get() {
            if (memory.buffer !== cachedBuf) syncViews();
            return cachedLen;
          },
        },
      });
    }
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
    const rt = {
      mem,
      host: Object.create(null),
      tables: [meta.table0.slice()],
      table_maxs: [0x7fff_ffff],
      func_packed: meta.funcPacked.slice(),
      data_segs: shared
        ? passiveData.map(([src, len]) => data.subarray(src, src + len))
        : Array.from(meta.dataWrites, () => new Uint8Array()),
      elem_segs: [new Int32Array()],
      eh_tags: [{index: 0, identity: {val: undefined}}, {index: 1, identity: {val: undefined}}],
    };
    const nativeTags =
      hasWebAssembly && !pureJs
        ? [0, 1].map(() => new WebAssembly.Tag({parameters: ['i32']}))
        : [0, 1].map(() => pureJs.createTag({parameters: ['i32']}));
    let g = 0;
    for (const desc of descriptors) {
      if (desc.kind === 'function' || (shared && desc.kind === 'memory' &&
          desc.module === 'env' && desc.name === 'memory')) continue;
      if (desc.kind !== 'global') throw new Error('unsupported import: ' + JSON.stringify(desc));
      const linked = imports[desc.module]?.[desc.name];
      const isWasmGlobal =
        typeof WebAssembly !== 'undefined' &&
        typeof WebAssembly.Global === 'function' &&
        linked instanceof WebAssembly.Global;
      const isPureGlobal =
        !isWasmGlobal &&
        pureJs !== null &&
        linked !== null &&
        typeof linked === 'object' &&
        'value' in linked;
      if (!isWasmGlobal && !isPureGlobal) throw new Error('unlinked global: ' + desc.name);
      Object.defineProperty(rt, 'g_' + g++, {
        configurable: false, enumerable: true,
        get: () => internal(linked.value),
        set: value => { linked.value = signed(value); },
      });
    }
    for (const [name, initial] of Object.entries(meta.globalsInit)) {
      rt[name] = initializer(initial, rt);
    }
    for (const [dst, src, len] of meta.dataWrites) {
      if (dst < 0 || src < 0 || len < 0 || src + len > data.length) {
        throw new Error('invalid data segment placement');
      }
      mem.data.set(data.subarray(src, src + len), dst);
    }
    for (const [sig, length] of Object.entries(meta.sigLengths)) {
      rt[sig] = new Array(length);
    }
    const calls = {export: 0, host: 0, dynamicCallbacks: 0};
    let lastExport;
    for (const [module, name, field, sig, slot] of meta.imports) {
      const fn = imports[module]?.[name];
      if (typeof fn !== 'function') throw new Error('unlinked function: ' + module + '.' + name);
      rt.host[field] = rt['fn_sig_' + sig][slot] = bindHost(fn);
    }
    registerAll(rt);

    const usePureJsExceptions = !shared && (!hasWebAssembly || pureJs !== null);
    const wrapExceptionOptions = {
      allowPureJs: usePureJsExceptions,
      isPureJsException: usePureJsExceptions ? (pureJs?.isException ?? null) : null,
    };
    const createEscapingException =
      usePureJsExceptions ? (pureJs?.createException ?? null) : null;
    const unwrapGuestError = error =>
      unwrapWasmException(error, nativeTags, rt.eh_tags, createEscapingException);
    function bindHost(fn) {
      return function(_rt, a0, a1, a2, a3) {
        calls.host++;
        try {
          let r;
          const n = arguments.length - 1;
          if (n === 0) r = fn();
          else if (n === 1) r = fn(signed(a0));
          else if (n === 2) r = fn(signed(a0), signed(a1));
          else if (n === 3) r = fn(signed(a0), signed(a1), signed(a2));
          else if (n === 4) r = fn(signed(a0), signed(a1), signed(a2), signed(a3));
          else {
            const args = new Array(n);
            for (let i = 0; i < n; i++) args[i] = signed(arguments[i + 1]);
            r = fn.apply(undefined, args);
          }
          if (r === undefined) return splitOk(undefined);
          return splitOk(convertResult(r, internal));
        } catch (error) {
          return wrapWasmException(error, nativeTags, rt.eh_tags, wrapExceptionOptions);
        }
      };
    }
    const activeSignatures = new Map(signatures);
    let nextSignature = Object.keys(meta.sigLengths).length;
    const wrappers = new Map();
    const indices = new WeakMap();
    function registerCallback(fn) {
      const sig = fn.sig?.replaceAll('p','i');
      if (typeof sig !== 'string' || !/^[vijfdre][ijfdre]*$/.test(sig)) {
        throw new Error('unsupported dynamic host funcref signature: ' + fn.name + ' / ' + sig);
      }
      let sid = activeSignatures.get(sig);
      if (sid === undefined) {
        // The upstream runtime interns even callbacks without a matching
        // guest call_indirect type. Give them their own signature IDs so
        // JS can use them but guest type checks cannot accept them by error.
        sid = nextSignature++;
        if (sid >= 2048) throw new RangeError('guest signature ID space full');
        activeSignatures.set(sig,sid);
        rt['fn_sig_' + sid] = [];
      }
      const ib = rt['fn_sig_' + sid];
      const slot = ib.length;
      if (slot > mask) throw new RangeError('guest signature table full');
      const idx = rt.func_packed.length;
      ib.push(bindHost(fn));
      rt.func_packed.push((sid << 20) | slot);
      wrappers.set(idx,fn);
      indices.set(fn,idx);
      calls.dynamicCallbacks++;
      return idx;
    }
    function wrapper(idx) {
      if (idx < 0) return null;
      if (wrappers.has(idx)) return wrappers.get(idx);
      const packed = rt.func_packed[idx];
      if (typeof packed !== 'number' || packed < 0) throw new Error('function not registered: ' + idx);
      const fn = rt['fn_sig_' + (packed >> 20)]?.[packed & mask];
      if (typeof fn !== 'function') throw new Error('unresolved guest function: ' + idx);
      const exported = function(a0, a1, a2, a3) {
        calls.export++;
        lastExport = idx;
        let result;
        const n = arguments.length;
        if (n === 0) result = fn(rt);
        else if (n === 1) result = fn(rt, internal(a0));
        else if (n === 2) result = fn(rt, internal(a0), internal(a1));
        else if (n === 3) result = fn(rt, internal(a0), internal(a1), internal(a2));
        else if (n === 4) result = fn(rt, internal(a0), internal(a1), internal(a2), internal(a3));
        else {
          const args = new Array(n + 1);
          args[0] = rt;
          for (let i = 0; i < n; i++) args[i + 1] = internal(arguments[i]);
          result = fn.apply(undefined, args);
        }
        const value = unwrapSplit(result, unwrapGuestError);
        return value === undefined ? undefined : convertResult(value, signed);
      };
      wrappers.set(idx, exported);
      indices.set(exported, idx);
      return exported;
    }
    const table = {
      get length() { return rt.tables[0].length; },
      get(i) {
        if (!Number.isInteger(i) || i < 0 || i >= this.length) throw new RangeError('table get');
        return wrapper(rt.tables[0][i]);
      },
      set(i, value) {
        if (!Number.isInteger(i) || i < 0 || i >= this.length) throw new RangeError('table set');
        if (value !== null && typeof value !== 'function') throw new TypeError('invalid funcref');
        rt.tables[0][i] = value === null ? -1 : (indices.get(value) ?? registerCallback(value));
      },
      grow(n) {
        if (!Number.isInteger(n) || n < 0) throw new RangeError('table grow');
        const old = this.length;
        for (let i = 0; i < n; i++) rt.tables[0].push(-1);
        return old;
      },
    };
    const out = Object.create(null);
    for (const {name, kind} of publicNames) {
      switch (kind) {
        case 'function': out[name] = wrapper(meta.exportsFn[name][2]); break;
        case 'global': {
          const key = meta.exportsGlobal[name];
          if (!(key in rt)) throw new Error('unlinked exported global: ' + name);
          out[name] = {
            get value() { return signed(rt[key]); },
            set value(v) { rt[key] = internal(v); },
            valueOf() { return signed(rt[key]); },
          };
          break;
        }
        case 'memory':
          if (name !== 'memory') throw new Error('unknown memory export ' + name);
          out[name] = memory;
          break;
        case 'table':
          if (name !== '__indirect_function_table') throw new Error('unknown table export ' + name);
          out[name] = table;
          break;
        case 'tag':
          if (name !== '__cpp_exception' && name !== '__c_longjmp') throw new Error('unknown tag export ' + name);
          out[name] = nativeTags[name === '__cpp_exception' ? 1 : 0];
          break;
        default: throw new Error('unsupported export: ' + kind);
      }
    }
    if (shared) {
      const [sig, slot] = meta.startCall;
      const start = rt[sig]?.[slot];
      if (typeof start !== 'function') throw new Error('unresolved Wasm start function');
      unwrapSplit(start(rt), unwrapGuestError);
    }
    return {instance: {exports: out}, module: metadataOnly, calls, rt, get lastExport() {return lastExport;}};
  }
  return {instantiate, metadataBytes};
}
