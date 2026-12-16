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
        #|  #|   const view = width === 8 ? new BigInt64Array(data.buffer, byteOffset, 1) : new Uint32Array(data.buffer, byteOffset, 1);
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
        #|  #|   const View = width === 4 ? Int32Array : width === 2 ? Uint16Array : Uint8Array;
        #|  #|   const view = new View(data.buffer, byteOffset, 1);
      ) +
      "\n",
    )
  }
  sb.write_string(
    (
      #|  #|   let result;
      #|  #|   switch (op) {
      #|  #|     case 0: result = Atomics.load(view, 0); break;
      #|  #|     case 1: result = Atomics.store(view, 0, a); break;
      #|  #|     case 2: result = Atomics.add(view, 0, a); break;
      #|  #|     case 3: result = Atomics.sub(view, 0, a); break;
      #|  #|     case 4: result = Atomics.and(view, 0, a); break;
      #|  #|     case 5: result = Atomics.or(view, 0, a); break;
      #|  #|     case 6: result = Atomics.xor(view, 0, a); break;
      #|  #|     case 7: result = Atomics.exchange(view, 0, a); break;
      #|  #|     case 8: result = Atomics.compareExchange(view, 0, a, b); break;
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
    #|  #|   if (initial > 32767) throw new WebAssembly.RuntimeError("shared memory exceeds generated 31-bit address range");
    #|  #|   const memory = new WebAssembly.Memory({initial, maximum, shared: true});
    #|  #|   let bytes;
    #|  #|   return {
    #|  #|     w2m_memory: memory,
    #|  #|     get data() {
    #|  #|       const buffer = memory.buffer;
    #|  #|       if (!bytes || bytes.buffer !== buffer) bytes = new Uint8Array(buffer);
    #|  #|       return bytes;
    #|  #|     },
    #|  #|     get pages() { return memory.buffer.byteLength / 65536; },
    #|  #|     get byte_len() { return memory.buffer.byteLength; },
    #|  #|     max_pages: maximum,
    #|  #|   };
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
    #|  #|   if (d + mem.pages > Math.min(mem.max_pages, 32767)) return -1;
    #|  #|   try { return memory.grow(d); } catch (e) {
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
fn emit_rt_shared_memory_unsupported() -> String {
  (
    #|///|
    #|fn[A] refuse_shared_memory() -> A {
    #|  abort("wasm2moon shared memory is supported only on the JS target")
    #|}
    #|
    #|///|
    #|pub fn Memory::new(_min_pages : Int, _max_pages : Int) -> Memory {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|pub fn Memory::grow(_self : Memory, _delta : Int) -> Int {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|fn shared_fence(_data : FixedArray[Byte]) -> Unit {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|fn shared_notify(_data : FixedArray[Byte], _addr : Int, _count : Int) -> Int {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|fn shared_wait32(_data : FixedArray[Byte], _addr : Int, _expected : Int, _timeout : Int64) -> Int {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|fn shared_wait64(_data : FixedArray[Byte], _addr : Int, _expected : Int64, _timeout : Int64) -> Int {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|fn shared_atomic32(_data : FixedArray[Byte], _addr : Int, _width : Int, _op : Int, _a : Int, _b : Int) -> Int {
    #|  refuse_shared_memory()
    #|}
    #|
    #|///|
    #|fn shared_atomic64(_data : FixedArray[Byte], _addr : Int, _width : Int, _op : Int, _a : Int64, _b : Int64) -> Int64 {
    #|  refuse_shared_memory()
    #|}
    #|
  ) +
  emit_rt_shared_wait_methods() +
  emit_rt_shared_atomic_methods()
}
