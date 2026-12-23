///|
/// JS ターゲット向けの高速 unchecked メモリアクセス実装（`rt/memory_js.mbt`）。
///
/// `FixedArray[Byte]`（JS では `Uint8Array`）に `DataView` を 1 回だけ遅延キャッシュし、
/// multi-byte load/store（i16/i32/i64/f32/f64）を直接 `DataView` メソッドで実行する。
/// `Memory::grow` / `Runtime::restore` / shared `WebAssembly.Memory` 拡張で
/// `self.data` の `Uint8Array` インスタンスが差し替わると自動的に新しい `DataView` が
/// 作られるため、キャッシュ不整合は起きない。
fn emit_rt_memory_unchecked_js() -> String {
  (
    #|///|
    #|extern "js" fn js_load_i16_u(data : FixedArray[Byte], addr : Int) -> Int =
    #|  #| (data, addr) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   return dv.getUint16(addr >>> 0, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i16_s(data : FixedArray[Byte], addr : Int) -> Int =
    #|  #| (data, addr) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   return dv.getInt16(addr >>> 0, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i32(data : FixedArray[Byte], addr : Int) -> Int =
    #|  #| (data, addr) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   return dv.getInt32(addr >>> 0, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_i64(data : FixedArray[Byte], addr : Int) -> Int64 =
    #|  #| (data, addr) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   return dv.getBigInt64(addr >>> 0, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_f32(data : FixedArray[Byte], addr : Int) -> Float =
    #|  #| (data, addr) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   return dv.getFloat32(addr >>> 0, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_load_f64(data : FixedArray[Byte], addr : Int) -> Double =
    #|  #| (data, addr) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   return dv.getFloat64(addr >>> 0, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_16(data : FixedArray[Byte], addr : Int, val : Int) -> Unit =
    #|  #| (data, addr, val) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   dv.setUint16(addr >>> 0, val & 0xFFFF, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_i32(data : FixedArray[Byte], addr : Int, val : Int) -> Unit =
    #|  #| (data, addr, val) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   dv.setInt32(addr >>> 0, val, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_i64(data : FixedArray[Byte], addr : Int, val : Int64) -> Unit =
    #|  #| (data, addr, val) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   dv.setBigInt64(addr >>> 0, val, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_f32(data : FixedArray[Byte], addr : Int, val : Float) -> Unit =
    #|  #| (data, addr, val) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   dv.setFloat32(addr >>> 0, val, true);
    #|  #| }
    #|
    #|///|
    #|extern "js" fn js_store_f64(data : FixedArray[Byte], addr : Int, val : Double) -> Unit =
    #|  #| (data, addr, val) => {
    #|  #|   const dv = data._w2m_dv || (data._w2m_dv = new DataView(data.buffer, data.byteOffset, data.byteLength));
    #|  #|   dv.setFloat64(addr >>> 0, val, true);
    #|  #| }
    #|
    #|///|
    #|pub fn Memory::load_i16_u_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i16_u(self.data, addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i16_s_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i16_s(self.data, addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i32_unchecked(self : Memory, addr : Int) -> Int {
    #|  js_load_i32(self.data, addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  js_load_i64(self.data, addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f32_unchecked(self : Memory, addr : Int) -> Float {
    #|  js_load_f32(self.data, addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::load_f64_unchecked(self : Memory, addr : Int) -> Double {
    #|  js_load_f64(self.data, addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_16_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  js_store_16(self.data, addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i32_unchecked(self : Memory, addr : Int, val : Int) -> Unit {
    #|  js_store_i32(self.data, addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_i64_unchecked(self : Memory, addr : Int, val : Int64) -> Unit {
    #|  js_store_i64(self.data, addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f32_unchecked(self : Memory, addr : Int, val : Float) -> Unit {
    #|  js_store_f32(self.data, addr, val)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_f64_unchecked(self : Memory, addr : Int, val : Double) -> Unit {
    #|  js_store_f64(self.data, addr, val)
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
