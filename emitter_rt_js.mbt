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
fn emit_rt_memory_unchecked_js() -> String {
  (
    #|///|
    #|extern "js" fn js_detect_little_endian() -> Bool =
    #|  #| () => !(typeof globalThis !== "undefined" && globalThis.__UNWASM_FORCE_DATAVIEW__) && new Uint8Array(new Uint16Array([0x0102]).buffer)[0] === 0x02
    #|
    #|///|
    #|let js_is_little_endian : Bool = js_detect_little_endian()
    #|
    #|///|
    #|extern "js" fn js_load_i16_u(data : FixedArray[Byte], addr : Int, is_le : Bool) -> Int =
    #|  #| (data, addr, is_le) => is_le && ((addr >>>= 0) & 1) === 0 && data.byteOffset === 0
    #|  #|   ? (data._w2m_u16 || (data._w2m_u16 = new Uint16Array(data.buffer, 0, data.byteLength >>> 1)))[addr >>> 1]
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getUint16(addr >>> 0, true)
    #|
    #|///|
    #|extern "js" fn js_load_i16_s(data : FixedArray[Byte], addr : Int, is_le : Bool) -> Int =
    #|  #| (data, addr, is_le) => is_le && ((addr >>>= 0) & 1) === 0 && data.byteOffset === 0
    #|  #|   ? (data._w2m_i16 || (data._w2m_i16 = new Int16Array(data.buffer, 0, data.byteLength >>> 1)))[addr >>> 1]
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getInt16(addr >>> 0, true)
    #|
    #|///|
    #|extern "js" fn js_load_i32(data : FixedArray[Byte], addr : Int, is_le : Bool) -> Int =
    #|  #| (data, addr, is_le) => is_le && ((addr >>>= 0) & 3) === 0 && data.byteOffset === 0
    #|  #|   ? (data._w2m_i32 || (data._w2m_i32 = new Int32Array(data.buffer, 0, data.byteLength >>> 2)))[addr >>> 2]
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getInt32(addr >>> 0, true)
    #|
    #|///|
    #|extern "js" fn js_load_i64(data : FixedArray[Byte], addr : Int, is_le : Bool) -> Int64 =
    #|  #| (data, addr, is_le) => is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    #|  #|   ? (data._w2m_i64 || (data._w2m_i64 = new BigInt64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3]
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getBigInt64(addr >>> 0, true)
    #|
    #|///|
    #|extern "js" fn js_load_f32(data : FixedArray[Byte], addr : Int, is_le : Bool) -> Float =
    #|  #| (data, addr, is_le) => is_le && ((addr >>>= 0) & 3) === 0 && data.byteOffset === 0
    #|  #|   ? (data._w2m_f32 || (data._w2m_f32 = new Float32Array(data.buffer, 0, data.byteLength >>> 2)))[addr >>> 2]
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getFloat32(addr >>> 0, true)
    #|
    #|///|
    #|extern "js" fn js_load_f64(data : FixedArray[Byte], addr : Int, is_le : Bool) -> Double =
    #|  #| (data, addr, is_le) => is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    #|  #|   ? (data._w2m_f64 || (data._w2m_f64 = new Float64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3]
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).getFloat64(addr >>> 0, true)
    #|
    #|///|
    #|extern "js" fn js_store_16(data : FixedArray[Byte], addr : Int, val : Int, is_le : Bool) -> Unit =
    #|  #| (data, addr, val, is_le) => is_le && ((addr >>>= 0) & 1) === 0 && data.byteOffset === 0
    #|  #|   ? ((data._w2m_u16 || (data._w2m_u16 = new Uint16Array(data.buffer, 0, data.byteLength >>> 1)))[addr >>> 1] = val & 0xFFFF, undefined)
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setUint16(addr >>> 0, val & 0xFFFF, true)
    #|
    #|///|
    #|extern "js" fn js_store_i32(data : FixedArray[Byte], addr : Int, val : Int, is_le : Bool) -> Unit =
    #|  #| (data, addr, val, is_le) => is_le && ((addr >>>= 0) & 3) === 0 && data.byteOffset === 0
    #|  #|   ? ((data._w2m_i32 || (data._w2m_i32 = new Int32Array(data.buffer, 0, data.byteLength >>> 2)))[addr >>> 2] = val, undefined)
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setInt32(addr >>> 0, val, true)
    #|
    #|///|
    #|extern "js" fn js_store_i64(data : FixedArray[Byte], addr : Int, val : Int64, is_le : Bool) -> Unit =
    #|  #| (data, addr, val, is_le) => is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    #|  #|   ? ((data._w2m_i64 || (data._w2m_i64 = new BigInt64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3] = val, undefined)
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setBigInt64(addr >>> 0, val, true)
    #|
    #|///|
    #|extern "js" fn js_store_f32(data : FixedArray[Byte], addr : Int, val : Float, is_le : Bool) -> Unit =
    #|  #| (data, addr, val, is_le) => is_le && ((addr >>>= 0) & 3) === 0 && data.byteOffset === 0
    #|  #|   ? ((data._w2m_f32 || (data._w2m_f32 = new Float32Array(data.buffer, 0, data.byteLength >>> 2)))[addr >>> 2] = val, undefined)
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setFloat32(addr >>> 0, val, true)
    #|
    #|///|
    #|extern "js" fn js_store_f64(data : FixedArray[Byte], addr : Int, val : Double, is_le : Bool) -> Unit =
    #|  #| (data, addr, val, is_le) => is_le && ((addr >>>= 0) & 7) === 0 && data.byteOffset === 0
    #|  #|   ? ((data._w2m_f64 || (data._w2m_f64 = new Float64Array(data.buffer, 0, data.byteLength >>> 3)))[addr >>> 3] = val, undefined)
    #|  #|   : (data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength))).setFloat64(addr >>> 0, val, true)
    #|
    #|///|
    #|pub fn Memory::load_i16_u_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i16_u(self.data, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_s_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i16_s(self.data, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i32_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i32(self.data, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  js_load_i64(self.data, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f32_unchecked(self : Memory, addr : Int) -> Float {
    #|  js_load_f32(self.data, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f64_unchecked(self : Memory, addr : Int) -> Double {
    #|  js_load_f64(self.data, addr, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_16_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  js_store_16(self.data, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i32_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  js_store_i32(self.data, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i64_unchecked(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  js_store_i64(self.data, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f32_unchecked(self : Memory, addr : Int, val : Float) -> Unit {
    #|  js_store_f32(self.data, addr, val, js_is_little_endian)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f64_unchecked(self : Memory, addr : Int, val : Double) -> Unit {
    #|  js_store_f64(self.data, addr, val, js_is_little_endian)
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
