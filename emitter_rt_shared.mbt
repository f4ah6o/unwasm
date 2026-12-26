///|
fn emit_rt_shared_memory_pkg(has_v128_global : Bool) -> String {
  if !has_v128_global {
    return (
      #|options(
      #|  targets: {
      #|    "memory_shared_js.mbt": ["js"],
      #|    "memory_shared_unsupported.mbt": ["not", "js"],
      #|  },
      #|)
      #|
    )
  }
  (
    #|import {
    #|  "moonbitlang/core/simd" @simd,
    #|}
    #|
    #|options(
    #|  "allow-experimental-packages": [ "moonbitlang/core/simd" ],
    #|  targets: {
    #|    "memory_shared_js.mbt": ["js"],
    #|    "memory_shared_unsupported.mbt": ["not", "js"],
    #|  },
    #|)
    #|
    #|warnings = "-alert_experimental"
    #|
  )
}

///|
/// Use one JS intrinsic per Wasm atomic operation. Typed arrays enforce
/// truncation modulo the access width; narrow return values are unsigned.
fn emit_rt_shared_atomic_intrinsic(wide : Bool) -> String {
  let sb = StringBuilder()
  let ty = if wide { "Int64" } else { "Int" }
  let bits = if wide { "64" } else { "32" }
  sb.write_string(
    "///|\nextern \"js\" fn shared_atomic\{bits}(data : FixedArray[Byte], address : Int, width : Int, op : Int, a : \{ty}, b : \{ty}) -> \{ty} =\n",
  )
  sb.write_string(
    (
      #|  #| (data, address, width, op, a, b) => {
      #|  #|   const addr = address >>> 0;
      #|  #|   if (addr % width !== 0) throw new WebAssembly.RuntimeError("wasm trap: unaligned atomic");
      #|  #|   if (addr + width > data.byteLength) throw new WebAssembly.RuntimeError("wasm trap: out of bounds memory access");
      #|  #|   if (typeof SharedArrayBuffer === "undefined" || !(data.buffer instanceof SharedArrayBuffer)) {
      #|  #|     throw new WebAssembly.RuntimeError("shared atomic requires SharedArrayBuffer");
      #|  #|   }
      #|  #|   const byteOffset = data.byteOffset + addr;
    ) +
    "\n",
  )
  if wide {
    sb.write_string(
      (
        #|  #|   let view, idx;
        #|  #|   if (data.byteOffset === 0) {
        #|  #|     if (width === 8) {
        #|  #|       view = data._w2m_si64 || (data._w2m_si64 = new BigInt64Array(data.buffer, 0, data.byteLength >>> 3));
        #|  #|       idx = addr >>> 3;
        #|  #|     } else {
        #|  #|       view = data._w2m_su32 || (data._w2m_su32 = new Uint32Array(data.buffer, 0, data.byteLength >>> 2));
        #|  #|       idx = addr >>> 2;
        #|  #|     }
        #|  #|   } else {
        #|  #|     view = width === 8 ? new BigInt64Array(data.buffer, byteOffset, 1) : new Uint32Array(data.buffer, byteOffset, 1);
        #|  #|     idx = 0;
        #|  #|   }
        #|  #|   if (width === 4) {
        #|  #|     a = Number(BigInt.asUintN(32, a));
        #|  #|     b = Number(BigInt.asUintN(32, b));
        #|  #|   }
      ) +
      "\n",
    )
  } else {
    sb.write_string(
      (
        #|  #|   let view, idx;
        #|  #|   if (data.byteOffset === 0) {
        #|  #|     if (width === 4) {
        #|  #|       view = data._w2m_si32 || (data._w2m_si32 = new Int32Array(data.buffer, 0, data.byteLength >>> 2));
        #|  #|       idx = addr >>> 2;
        #|  #|     } else if (width === 2) {
        #|  #|       view = data._w2m_su16 || (data._w2m_su16 = new Uint16Array(data.buffer, 0, data.byteLength >>> 1));
        #|  #|       idx = addr >>> 1;
        #|  #|     } else {
        #|  #|       view = data;
        #|  #|       idx = addr;
        #|  #|     }
        #|  #|   } else {
        #|  #|     const View = width === 4 ? Int32Array : width === 2 ? Uint16Array : Uint8Array;
        #|  #|     view = new View(data.buffer, byteOffset, 1);
        #|  #|     idx = 0;
        #|  #|   }
      ) +
      "\n",
    )
  }
  sb.write_string(
    (
      #|  #|   let result;
      #|  #|   switch (op) {
      #|  #|     case 0: result = Atomics.load(view, idx); break;
      #|  #|     case 1: result = Atomics.store(view, idx, a); break;
      #|  #|     case 2: result = Atomics.add(view, idx, a); break;
      #|  #|     case 3: result = Atomics.sub(view, idx, a); break;
      #|  #|     case 4: result = Atomics.and(view, idx, a); break;
      #|  #|     case 5: result = Atomics.or(view, idx, a); break;
      #|  #|     case 6: result = Atomics.xor(view, idx, a); break;
      #|  #|     case 7: result = Atomics.exchange(view, idx, a); break;
      #|  #|     case 8: result = Atomics.compareExchange(view, idx, a, b); break;
      #|  #|     default: throw new Error("invalid atomic operation");
      #|  #|   }
    ) +
    "\n",
  )
  if wide {
    sb.write_string("  #|   return BigInt.asUintN(64, BigInt(result));\n")
  } else {
    sb.write_string("  #|   return result | 0;\n")
  }
  sb.write_string("  #| }\n\n")
  sb.to_string()
}

///|
fn emit_rt_shared_atomic_methods() -> String {
  let sb = StringBuilder()
  for
    (name, width, bits) in [
      ("atomic_load_i32", 4, 32),
      ("atomic_load_i64", 8, 64),
      ("atomic_load_i8_u", 1, 32),
      ("atomic_load_i16_u", 2, 32),
      ("atomic_load_i64_8_u", 1, 32),
      ("atomic_load_i64_16_u", 2, 32),
      ("atomic_load_i64_32_u", 4, 64),
    ] {
    let widen = name == "atomic_load_i64_8_u" || name == "atomic_load_i64_16_u"
    let ty = if bits == 64 || widen { "Int64" } else { "Int" }
    let zero = if bits == 64 { "0L" } else { "0" }
    let expr = "shared_atomic\{bits}(self.data, addr, \{width}, 0, \{zero}, \{zero})"
    let expr = if widen { "\{expr}.to_int64()" } else { expr }
    sb.write_string(
      "///|\npub fn Memory::\{name}(self : Memory, addr : Int) -> \{ty} {\n  \{expr}\n}\n\n",
    )
  }
  for
    (name, width, bits) in [
      ("atomic_store_i32", 4, 32),
      ("atomic_store_i64", 8, 64),
      ("atomic_store_8", 1, 32),
      ("atomic_store_16", 2, 32),
    ] {
    let ty = if bits == 64 { "Int64" } else { "Int" }
    let zero = if bits == 64 { "0L" } else { "0" }
    sb.write_string(
      "///|\npub fn Memory::\{name}(self : Memory, addr : Int, val : \{ty}) -> Unit {\n  ignore(shared_atomic\{bits}(self.data, addr, \{width}, 1, val, \{zero}))\n}\n\n",
    )
  }
  for op, mnemonic in ["add", "sub", "and", "or", "xor", "xchg", "cmpxchg"] {
    for
      (width, bits, narrow) in [
        (4, 32, 0),
        (8, 64, 0),
        (1, 32, 8),
        (2, 32, 16),
        (4, 64, 32),
      ] {
      let name = if narrow == 0 {
        "atomic_rmw_\{mnemonic}_i\{bits}"
      } else {
        "atomic_rmw\{narrow}_\{mnemonic}_u"
      }
      let ty = if bits == 64 { "Int64" } else { "Int" }
      let zero = if bits == 64 { "0L" } else { "0" }
      let code = op + 2
      let args = if code == 8 {
        "expected : \{ty}, replacement : \{ty}"
      } else {
        "val : \{ty}"
      }
      let operands = if code == 8 {
        "expected, replacement"
      } else {
        "val, \{zero}"
      }
      sb.write_string(
        "///|\npub fn Memory::\{name}(self : Memory, addr : Int, \{args}) -> \{ty} {\n  shared_atomic\{bits}(self.data, addr, \{width}, \{code}, \{operands})\n}\n\n",
      )
    }
  }
  sb.to_string()
}

///|
fn emit_rt_shared_memory_js() -> String {
  let js =
    #|///|
    #|pub extern "js" fn Memory::new(min_pages : Int, max_pages : Int) -> Memory =
    #|  #| (initial, maximum) => {
    #|  #|   const init = initial >>> 0;
    #|  #|   const max = maximum >>> 0;
    #|  #|   if (init > 32767) throw new WebAssembly.RuntimeError("shared memory exceeds generated 31-bit address range");
    #|  #|   const cappedMax = Math.min(max, 32767);
    #|  #|   const memory = new WebAssembly.Memory({initial: init, maximum: cappedMax, shared: true});
    #|  #|   let cachedBuf = null;
    #|  #|   let bytes = null;
    #|  #|   let cachedLen = 0;
    #|  #|   let cachedPages = 0;
    #|  #|   const mem = {
    #|  #|     w2m_memory: memory,
    #|  #|     max_pages: cappedMax,
    #|  #|     _w2m_data: null,
    #|  #|     _w2m_dv_data: null,
    #|  #|     _w2m_u16: null,
    #|  #|     _w2m_i16: null,
    #|  #|     _w2m_i32: null,
    #|  #|     _w2m_i64: null,
    #|  #|     _w2m_f32: null,
    #|  #|     _w2m_f64: null,
    #|  #|     _w2m_dv: null,
    #|  #|     _w2m_sync: null,
    #|  #|     get data() {
    #|  #|       if (memory.buffer !== cachedBuf) syncViews();
    #|  #|       return bytes;
    #|  #|     },
    #|  #|     get pages() {
    #|  #|       if (memory.buffer !== cachedBuf) syncViews();
    #|  #|       return cachedPages;
    #|  #|     },
    #|  #|     get byte_len() {
    #|  #|       if (memory.buffer !== cachedBuf) syncViews();
    #|  #|       return cachedLen;
    #|  #|     },
    #|  #|   };
    #|  #|   const syncViews = () => {
    #|  #|     const buffer = memory.buffer;
    #|  #|     if (buffer === cachedBuf && bytes !== null) return;
    #|  #|     cachedBuf = buffer;
    #|  #|     cachedLen = buffer.byteLength;
    #|  #|     cachedPages = cachedLen / 65536;
    #|  #|     bytes = new Uint8Array(buffer);
    #|  #|     mem._w2m_data = bytes;
    #|  #|     mem._w2m_dv_data = bytes;
    #|  #|     mem._w2m_u16 = new Uint16Array(buffer, 0, cachedLen >>> 1);
    #|  #|     mem._w2m_i16 = new Int16Array(buffer, 0, cachedLen >>> 1);
    #|  #|     mem._w2m_i32 = new Int32Array(buffer, 0, cachedLen >>> 2);
    #|  #|     mem._w2m_i64 = new BigInt64Array(buffer, 0, cachedLen >>> 3);
    #|  #|     mem._w2m_f32 = new Float32Array(buffer, 0, cachedLen >>> 2);
    #|  #|     mem._w2m_f64 = new Float64Array(buffer, 0, cachedLen >>> 3);
    #|  #|     mem._w2m_dv = new DataView(buffer, 0, cachedLen);
    #|  #|   };
    #|  #|   mem._w2m_sync = syncViews;
    #|  #|   syncViews();
    #|  #|   return mem;
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::grow(self : Memory, delta : Int) -> Int =
    #|  #| (mem, delta) => {
    #|  #|   const d = delta >>> 0;
    #|  #|   const memory = mem.w2m_memory;
    #|  #|   if (!(memory instanceof WebAssembly.Memory) ||
    #|  #|       typeof SharedArrayBuffer === "undefined" || !(memory.buffer instanceof SharedArrayBuffer)) {
    #|  #|     throw new WebAssembly.RuntimeError("shared memory.grow requires a shared WebAssembly.Memory");
    #|  #|   }
    #|  #|   const cap = mem.max_pages === undefined ? 32767 : Math.min(mem.max_pages >>> 0, 32767);
    #|  #|   if (d + mem.pages > cap) return -1;
    #|  #|   try {
    #|  #|     const prev = memory.grow(d);
    #|  #|     if (prev + d > 32767 || memory.buffer.byteLength > 32767 * 65536) {
    #|  #|       throw new WebAssembly.RuntimeError("shared memory exceeds generated 31-bit address range");
    #|  #|     }
    #|  #|     if (mem._w2m_sync) mem._w2m_sync();
    #|  #|     return prev;
    #|  #|   } catch (e) {
    #|  #|     if (e instanceof RangeError) return -1;
    #|  #|     throw e;
    #|  #|   }
    #|  #| }
    #|
    #|///|
    #|extern "js" fn shared_fence(data : FixedArray[Byte]) -> Unit =
    #|  #| (() => {
    #|  #|   let emptyFence;
    #|  #|   return (data) => {
    #|  #|     if (typeof SharedArrayBuffer === "undefined" || !(data.buffer instanceof SharedArrayBuffer)) {
    #|  #|       throw new WebAssembly.RuntimeError("shared atomic requires SharedArrayBuffer");
    #|  #|     }
    #|  #|     // An SC atomic load acts as a fence without modifying guest memory.
    #|  #|     if (data.byteLength) Atomics.load(data, 0);
    #|  #|     else Atomics.load(emptyFence ??= new Uint8Array(new SharedArrayBuffer(1)), 0);
    #|  #|   };
    #|  #| })()
    #|
    #|///|
    #|extern "js" fn shared_notify(data : FixedArray[Byte], address : Int, count : Int) -> Int =
    #|  #| (data, address, count) => {
    #|  #|   const addr = address >>> 0;
    #|  #|   if (addr % 4) throw new WebAssembly.RuntimeError("wasm trap: unaligned atomic");
    #|  #|   if (addr + 4 > data.byteLength) throw new WebAssembly.RuntimeError("wasm trap: out of bounds memory access");
    #|  #|   if (typeof SharedArrayBuffer === "undefined" || !(data.buffer instanceof SharedArrayBuffer)) {
    #|  #|     throw new WebAssembly.RuntimeError("shared atomic requires SharedArrayBuffer");
    #|  #|   }
    #|  #|   return Atomics.notify(new Int32Array(data.buffer, data.byteOffset + addr, 1), 0, count >>> 0) | 0;
    #|  #| }
    #|
  let sb = StringBuilder()
  sb.write_string(js + "\n")
  for
    (width, bits, ty, view, val) in [
      (4, 32, "Int", "Int32Array", "expected"),
      (8, 64, "Int64", "BigInt64Array", "BigInt.asIntN(64, expected)"),
    ] {
    sb.write_string(
      "///|\nextern \"js\" fn shared_wait\{bits}(data : FixedArray[Byte], address : Int, expected : \{ty}, timeout : Int64) -> Int =\n",
    )
    sb.write_string(
      (
        #|  #| (data, address, expected, timeout) => {
        #|  #|   const addr = address >>> 0;
      ) +
      "\n",
    )
    sb.write_string(
      "  #|   if (addr % \{width}) throw new WebAssembly.RuntimeError(\"wasm trap: unaligned atomic\");\n",
    )
    sb.write_string(
      "  #|   if (addr + \{width} > data.byteLength) throw new WebAssembly.RuntimeError(\"wasm trap: out of bounds memory access\");\n",
    )
    sb.write_string(
      (
        #|  #|   if (typeof SharedArrayBuffer === "undefined" || !(data.buffer instanceof SharedArrayBuffer)) {
        #|  #|     throw new WebAssembly.RuntimeError("shared atomic requires SharedArrayBuffer");
        #|  #|   }
        #|  #|   const ns = BigInt.asIntN(64, timeout);
        #|  #|   const ms = ns < 0n ? Infinity : Number(ns) / 1e6;
      ) +
      "\n",
    )
    sb.write_string(
      "  #|   const view = new \{view}(data.buffer, data.byteOffset + addr, 1);\n  #|   try {\n  #|     const status = Atomics.wait(view, 0, \{val}, ms);\n  #|     return status === \"ok\" ? 0 : status === \"not-equal\" ? 1 : 2;\n",
    )
    sb.write_string(
      (
        #|  #|   } catch (e) {
        #|  #|     if (e instanceof TypeError) throw new WebAssembly.RuntimeError("atomic wait is not available on this agent");
        #|  #|     throw e;
        #|  #|   }
        #|  #| }
        #|
      ) +
      "\n",
    )
  }
  sb.to_string() +
  emit_rt_memory_unchecked_js_core() +
  emit_rt_shared_atomic_intrinsic(false) +
  emit_rt_shared_atomic_intrinsic(true) +
  emit_rt_shared_wait_methods() +
  emit_rt_shared_atomic_methods()
}

///|
fn emit_rt_shared_wait_methods() -> String {
  (
    #|///|
    #|pub fn Memory::atomic_fence(self : Memory) -> Unit {
    #|  shared_fence(self.data)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_notify(self : Memory, addr : Int, count : Int) -> Int {
    #|  shared_notify(self.data, addr, count)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_wait32(self : Memory, addr : Int, expected : Int, timeout : Int64) -> Int {
    #|  shared_wait32(self.data, addr, expected, timeout)
    #|}
    #|
    #|///|
    #|pub fn Memory::atomic_wait64(self : Memory, addr : Int, expected : Int64, timeout : Int64) -> Int {
    #|  shared_wait64(self.data, addr, expected, timeout)
    #|}
    #|
  )
}

///|
/// Non-JS targets (native / wasm) do not have SharedArrayBuffer; fall back to
/// the single-threaded scalar memory and atomics implementation so native/wasm
/// tests and single-threaded builds continue to work.
fn emit_rt_shared_memory_unsupported() -> String {
  emit_rt_memory_unchecked_native() +
  emit_rt_memory_alloc() +
  emit_rt_memory_atomics_scalar()
}
