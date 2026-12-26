///|
/// JS ターゲット向けの高速 unchecked メモリアクセス実装（`rt/memory_js.mbt`）。
///
/// ランタイム初期化時に 1 回だけホストのエンディアンを判定し（ホットループでは
/// 再検出しない）、リトルエンディアンかつアライン済み・`byteOffset === 0` の
/// 場合のみ `FixedArray[Byte]`（JS では `Uint8Array`）に遅延キャッシュした
/// TypedArray ビューを使用する。非リトルエンディアン環境、テスト強制
/// フォールバック（`globalThis.__UNWASM_FORCE_DATAVIEW__ = true`）、または
/// 非アラインアクセスでは明示的 little-endian `DataView` を使用する。
/// `Memory::grow` / `Runtime::restore` / shared `WebAssembly.Memory` 拡張で
/// `self.data` の `Uint8Array` インスタンスが差し替わると自動的に新しいビューが
/// 作られるため、キャッシュ不整合は起きない。
/// V8 のインライン展開予算を圧迫しないよう、各ヘルパを単一三項式で簡潔に記述する。
fn emit_rt_memory_unchecked_js_core() -> String {
  (
    #|///|
    #|extern "js" fn js_detect_little_endian() -> Bool =
    #|  #| () => !(typeof globalThis !== "undefined" && globalThis.__UNWASM_FORCE_DATAVIEW__) && new Uint8Array(new Uint16Array([0x0102]).buffer)[0] === 0x02
    #|
    #|///|
    #|let js_is_little_endian : Bool = js_detect_little_endian()
    #|
    #|///|
    #|extern "js" fn js_sync_mem_views(mem : Memory, data : FixedArray[Byte]) -> Unit =
    #|  #| (mem, data) => {
    #|  #|   const buf = data.buffer;
    #|  #|   const len = data.byteLength;
    #|  #|   if (data.byteOffset === 0) {
    #|  #|     mem._w2m_data = data;
    #|  #|     mem._w2m_dv_data = data;
    #|  #|     mem._w2m_u16 = new Uint16Array(buf, 0, len >>> 1);
    #|  #|     mem._w2m_i16 = new Int16Array(buf, 0, len >>> 1);
    #|  #|     mem._w2m_i32 = new Int32Array(buf, 0, len >>> 2);
    #|  #|     mem._w2m_i64 = new BigInt64Array(buf, 0, len >>> 3);
    #|  #|     mem._w2m_f32 = new Float32Array(buf, 0, len >>> 2);
    #|  #|     mem._w2m_f64 = new Float64Array(buf, 0, len >>> 3);
    #|  #|     mem._w2m_dv = new DataView(buf, 0, len);
    #|  #|   } else {
    #|  #|     mem._w2m_data = null;
    #|  #|     mem._w2m_dv_data = data;
    #|  #|     mem._w2m_u16 = null;
    #|  #|     mem._w2m_i16 = null;
    #|  #|     mem._w2m_i32 = null;
    #|  #|     mem._w2m_i64 = null;
    #|  #|     mem._w2m_f32 = null;
    #|  #|     mem._w2m_f64 = null;
    #|  #|     mem._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
    #|  #|   }
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i16_u(mem : Memory, addr : Int, is_le : Bool) -> Int =
    #|  #| (mem, addr, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 1) === 0 && mem._w2m_data === d) return mem._w2m_u16[a >>> 1];
    #|  #|   return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getUint16(a, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i16_s(mem : Memory, addr : Int, is_le : Bool) -> Int =
    #|  #| (mem, addr, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 1) === 0 && mem._w2m_data === d) return mem._w2m_i16[a >>> 1];
    #|  #|   return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getInt16(a, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i32(mem : Memory, addr : Int, is_le : Bool) -> Int =
    #|  #| (mem, addr, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 3) === 0 && mem._w2m_data === d) return mem._w2m_i32[a >>> 2];
    #|  #|   return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getInt32(a, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i64(mem : Memory, addr : Int, is_le : Bool) -> Int64 =
    #|  #| (mem, addr, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 7) === 0 && mem._w2m_data === d) return mem._w2m_i64[a >>> 3];
    #|  #|   return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getBigInt64(a, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_f32(mem : Memory, addr : Int, is_le : Bool) -> Float =
    #|  #| (mem, addr, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 3) === 0 && mem._w2m_data === d) return mem._w2m_f32[a >>> 2];
    #|  #|   return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getFloat32(a, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_f64(mem : Memory, addr : Int, is_le : Bool) -> Double =
    #|  #| (mem, addr, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 7) === 0 && mem._w2m_data === d) return mem._w2m_f64[a >>> 3];
    #|  #|   return (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).getFloat64(a, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_16(mem : Memory, addr : Int, val : Int, is_le : Bool) -> Unit =
    #|  #| (mem, addr, val, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 1) === 0 && mem._w2m_data === d) { mem._w2m_u16[a >>> 1] = val & 0xFFFF; return; }
    #|  #|   (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setUint16(a, val & 0xFFFF, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_i32(mem : Memory, addr : Int, val : Int, is_le : Bool) -> Unit =
    #|  #| (mem, addr, val, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 3) === 0 && mem._w2m_data === d) { mem._w2m_i32[a >>> 2] = val; return; }
    #|  #|   (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setInt32(a, val, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_i64(mem : Memory, addr : Int, val : Int64, is_le : Bool) -> Unit =
    #|  #| (mem, addr, val, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 7) === 0 && mem._w2m_data === d) { mem._w2m_i64[a >>> 3] = val; return; }
    #|  #|   (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setBigInt64(a, val, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_f32(mem : Memory, addr : Int, val : Float, is_le : Bool) -> Unit =
    #|  #| (mem, addr, val, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 3) === 0 && mem._w2m_data === d) { mem._w2m_f32[a >>> 2] = val; return; }
    #|  #|   (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setFloat32(a, val, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_f64(mem : Memory, addr : Int, val : Double, is_le : Bool) -> Unit =
    #|  #| (mem, addr, val, is_le) => {
    #|  #|   const a = addr >>> 0;
    #|  #|   const d = mem.data;
    #|  #|   if (is_le && (a & 7) === 0 && mem._w2m_data === d) { mem._w2m_f64[a >>> 3] = val; return; }
    #|  #|   (mem._w2m_dv_data === d ? mem._w2m_dv : (mem._w2m_dv_data = d, mem._w2m_dv = new DataView(d.buffer, d.byteOffset, d.byteLength))).setFloat64(a, val, true);
    #|  #| }
    #|
    #|///|
    #|pub fn Memory::load_i16_u_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i16_u(self, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_s_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i16_s(self, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i32_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i32(self, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  js_load_i64(self, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f32_unchecked(self : Memory, addr : Int) -> Float {
    #|  js_load_f32(self, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f64_unchecked(self : Memory, addr : Int) -> Double {
    #|  js_load_f64(self, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_16_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  js_store_16(self, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i32_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  js_store_i32(self, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i64_unchecked(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  js_store_i64(self, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f32_unchecked(self : Memory, addr : Int, val : Float) -> Unit {
    #|  js_store_f32(self, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f64_unchecked(self : Memory, addr : Int, val : Double) -> Unit {
    #|  js_store_f64(self, addr, val, js_is_little_endian)
    #|}
    #|
  )
}

///|
fn emit_rt_memory_unchecked_js() -> String {
  emit_rt_memory_unchecked_js_core() +
  (
    #|///|
    #|extern "js" fn js_grow_backing(mem : Memory, delta : Int) -> Int =
    #|  #| (mem, delta) => {
    #|  #|   const wm = mem.w2m_memory;
    #|  #|   if (!wm) return -2;
    #|  #|   try {
    #|  #|     const prev = wm.grow(delta >>> 0);
    #|  #|     if (mem.data.buffer !== wm.buffer) {
    #|  #|       if (mem._w2m_sync) mem._w2m_sync();
    #|  #|     }
    #|  #|     return prev;
    #|  #|   } catch (e) {
    #|  #|     if (e instanceof RangeError) return -1;
    #|  #|     throw e;
    #|  #|   }
    #|  #| }
    #|
    #|///|
    #|fn Memory::grow_backing(self : Memory, delta : Int) -> Int {
    #|  js_grow_backing(self, delta)
    #|}
    #|
    #|///|
    #|fn Memory::sync_views(self : Memory) -> Unit {
    #|  js_sync_mem_views(self, self.data)
    #|}
    #|
  )
}

///|
/// 非 JS ターゲット（native / wasm / wasm-gc）向けの unchecked メモリアクセス実装
/// （`rt/memory_native.mbt`）。
fn emit_rt_memory_unchecked_native() -> String {
  (
    #|///|
    #|fn Memory::grow_backing(_self : Memory, _delta : Int) -> Int {
    #|  -2
    #|}
    #|
    #|///|
    #|fn Memory::sync_views(_self : Memory) -> Unit {
    #|  ()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_u_unchecked(self : Memory, addr : Int) -> Int {
    #|  self.data.unsafe_reinterpret_as_bytes().unsafe_read_uint16_le(addr).to_int()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_s_unchecked(self : Memory, addr : Int) -> Int {
    #|  (self.load_i16_u_unchecked(addr) << 16) >> 16
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i32_unchecked(self : Memory, addr : Int) -> Int {
    #|  self.data.unsafe_reinterpret_as_bytes().unsafe_read_uint32_le(addr).reinterpret_as_int()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.data.unsafe_reinterpret_as_bytes().unsafe_read_uint64_le(addr).reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f32_unchecked(self : Memory, addr : Int) -> Float {
    #|  Float::reinterpret_from_int(self.load_i32_unchecked(addr))
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f64_unchecked(self : Memory, addr : Int) -> Double {
    #|  self.load_i64_unchecked(addr).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn Memory::store_16_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  self.data.unsafe_write_uint16_le(addr, (val & 0xFFFF).to_uint16())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i32_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  self.data.unsafe_write_uint32_le(addr, val.reinterpret_as_uint())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i64_unchecked(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  self.data.unsafe_write_uint64_le(addr, val.reinterpret_as_uint64())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f32_unchecked(self : Memory, addr : Int, val : Float) -> Unit {
    #|  self.store_i32_unchecked(addr, val.reinterpret_as_int())
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f64_unchecked(self : Memory, addr : Int, val : Double) -> Unit {
    #|  self.store_i64_unchecked(addr, val.reinterpret_as_int64())
    #|}
    #|
  )
}
