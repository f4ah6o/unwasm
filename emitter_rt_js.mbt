///|
fn emit_rt_memory_js_pkg(has_v128_global : Bool) -> String {
  if !has_v128_global {
    return (
      #|options(
      #|  targets: {
      #|    "memory_js.mbt": ["js"],
      #|    "memory_native.mbt": ["not", "js"],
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
    #|    "memory_js.mbt": ["js"],
    #|    "memory_native.mbt": ["not", "js"],
    #|  },
    #|)
    #|
    #|warnings = "-alert_experimental"
    #|
  )
}

///|
fn emit_rt_memory_js() -> String {
  let js =
    #|///|
    #|pub extern "js" fn Memory::new(min_pages : Int, max_pages : Int) -> Memory =
    #|  #| (min_pages, max_pages) => {
    #|  #|   const size = (min_pages * 65536) | 0;
    #|  #|   const data = new Uint8Array(size);
    #|  #|   return {
    #|  #|     data,
    #|  #|     pages: min_pages,
    #|  #|     byte_len: size,
    #|  #|     max_pages,
    #|  #|     _dv: new DataView(data.buffer),
    #|  #|   };
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::grow(self : Memory, delta : Int) -> Int =
    #|  #| (self, delta) => {
    #|  #|   const old_pages = self.pages;
    #|  #|   const d = delta >>> 0;
    #|  #|   const new_pages_u = old_pages + d;
    #|  #|   if (new_pages_u > (self.max_pages >>> 0) || new_pages_u > 32767) {
    #|  #|     return -1;
    #|  #|   }
    #|  #|   if (delta === 0) {
    #|  #|     return old_pages;
    #|  #|   }
    #|  #|   const new_len = (new_pages_u * 65536) | 0;
    #|  #|   const new_data = new Uint8Array(new_len);
    #|  #|   if (self.byte_len > 0) {
    #|  #|     new_data.set(self.data.subarray(0, self.byte_len));
    #|  #|   }
    #|  #|   self.data = new_data;
    #|  #|   self.pages = new_pages_u | 0;
    #|  #|   self.byte_len = new_len;
    #|  #|   self._dv = new DataView(new_data.buffer);
    #|  #|   return old_pages;
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::load_i8_u_unchecked(self : Memory, addr : Int) -> Int =
    #|  #| (self, addr) => self.data[addr]
    #|
    #|///|
    #|pub extern "js" fn Memory::load_i8_s_unchecked(self : Memory, addr : Int) -> Int =
    #|  #| (self, addr) => (self.data[addr] << 24) >> 24
    #|
    #|///|
    #|pub extern "js" fn Memory::load_i16_u_unchecked(self : Memory, addr : Int) -> Int =
    #|  #| (self, addr) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   return dv.getUint16(addr, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::load_i16_s_unchecked(self : Memory, addr : Int) -> Int =
    #|  #| (self, addr) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   return dv.getInt16(addr, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::load_i32_unchecked(self : Memory, addr : Int) -> Int =
    #|  #| (self, addr) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   return dv.getInt32(addr, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::load_i64_unchecked(self : Memory, addr : Int) -> Int64 =
    #|  #| (self, addr) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   return dv.getBigInt64(addr, true);
    #|  #| }
    #|
    #|///|
    #|pub fn Memory::load_i64_8_u_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i8_u_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_8_s_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i8_s_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_16_u_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i16_u_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_16_s_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i16_s_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_32_u_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i32_unchecked(addr).reinterpret_as_uint().to_uint64().reinterpret_as_int64()
    #|}
    #|
    #|///|
    #|pub fn Memory::load_i64_32_s_unchecked(self : Memory, addr : Int) -> Int64 {
    #|  self.load_i32_unchecked(addr).to_int64()
    #|}
    #|
    #|///|
    #|pub extern "js" fn Memory::load_f32_unchecked(self : Memory, addr : Int) -> Float =
    #|  #| (self, addr) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   return dv.getFloat32(addr, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::load_f64_unchecked(self : Memory, addr : Int) -> Double =
    #|  #| (self, addr) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   return dv.getFloat64(addr, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::store_8_unchecked(self : Memory, addr : Int, val : Int) -> Unit =
    #|  #| (self, addr, val) => { self.data[addr] = val & 0xFF; }
    #|
    #|///|
    #|pub extern "js" fn Memory::store_16_unchecked(self : Memory, addr : Int, val : Int) -> Unit =
    #|  #| (self, addr, val) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   dv.setInt16(addr, val, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::store_i32_unchecked(self : Memory, addr : Int, val : Int) -> Unit =
    #|  #| (self, addr, val) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   dv.setInt32(addr, val, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::store_i64_unchecked(self : Memory, addr : Int, val : Int64) -> Unit =
    #|  #| (self, addr, val) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   dv.setBigInt64(addr, val, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::store_f32_unchecked(self : Memory, addr : Int, val : Float) -> Unit =
    #|  #| (self, addr, val) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   dv.setFloat32(addr, val, true);
    #|  #| }
    #|
    #|///|
    #|pub extern "js" fn Memory::store_f64_unchecked(self : Memory, addr : Int, val : Double) -> Unit =
    #|  #| (self, addr, val) => {
    #|  #|   const d = self.data;
    #|  #|   let dv = self._dv;
    #|  #|   if (!dv || dv.buffer !== d.buffer) {
    #|  #|     dv = new DataView(d.buffer, d.byteOffset, d.byteLength);
    #|  #|     self._dv = dv;
    #|  #|   }
    #|  #|   dv.setFloat64(addr, val, true);
    #|  #| }
    #|
  js + emit_rt_memory_atomics_scalar()
}
