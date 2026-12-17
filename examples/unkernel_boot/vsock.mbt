///|
/// Pure MoonBit AF_VSOCK Host Bridge for unkernel (`kwvsock`, IRQ 6).
///
/// Built-in host services (CID 2):
///   - Port 1000: echo (bidirectional stream echo)
///   - Port 1001: moon-crc32 (streaming IEEE CRC32 offload, returns hex on EOF)
///   - Port 1002: moon-info (returns Pure MoonBit runtime metadata)

const VSOCK_HOST_CID : Int64 = 2L
const VSOCK_GUEST_CID : Int64 = 3L
const VSOCK_TYPE_STREAM : Int = 1
const VSOCK_OP_REQUEST : Int = 1
const VSOCK_OP_RESPONSE : Int = 2
const VSOCK_OP_RST : Int = 3
const VSOCK_OP_SHUTDOWN : Int = 4
const VSOCK_OP_RW : Int = 5
const VSOCK_OP_CREDIT_UPDATE : Int = 6
const VSOCK_OP_CREDIT_REQUEST : Int = 7
const VSOCK_SHUTDOWN_RCV : Int = 1
const VSOCK_SHUTDOWN_SEND : Int = 2
const VSOCK_BUF_ALLOC : Int = 262144
const VSOCK_IRQ_BIT : Int = 64 // 1 << 6

///|
priv struct VsockConn {
  guest_port : Int
  host_port : Int
  mut fwd_cnt : Int
  mut crc : UInt
  mut closed : Bool
}

///|
priv struct VsockHost {
  crc_table : FixedArray[UInt]
  rx_queue : Array[Bytes]
  mut rx_head : Int
  conns : Array[VsockConn]
}

///|
fn make_crc32_table() -> FixedArray[UInt] {
  let tbl = FixedArray::make(256, 0U)
  for i = 0; i < 256; i = i + 1 {
    let mut c = i.reinterpret_as_uint()
    for _j = 0; _j < 8; _j = _j + 1 {
      if (c & 1U) != 0U {
        c = 0xEDB88320U ^ (c >> 1)
      } else {
        c = c >> 1
      }
    }
    tbl[i] = c
  }
  tbl
}

///|
fn VsockHost::new() -> VsockHost {
  { crc_table: make_crc32_table(), rx_queue: [], rx_head: 0, conns: [] }
}

///|
fn put_u16_le(buf : FixedArray[Byte], off : Int, v : Int) -> Unit {
  buf[off] = (v & 0xFF).to_byte()
  buf[off + 1] = ((v >> 8) & 0xFF).to_byte()
}

///|
fn put_u32_le(buf : FixedArray[Byte], off : Int, v : Int) -> Unit {
  buf[off] = (v & 0xFF).to_byte()
  buf[off + 1] = ((v >> 8) & 0xFF).to_byte()
  buf[off + 2] = ((v >> 16) & 0xFF).to_byte()
  buf[off + 3] = ((v >> 24) & 0xFF).to_byte()
}

///|
fn put_u64_le(buf : FixedArray[Byte], off : Int, v : Int64) -> Unit {
  put_u32_le(buf, off, v.to_int())
  put_u32_le(buf, off + 4, (v >> 32).to_int())
}

///|
fn ascii_bytes(s : String) -> Bytes {
  let n = s.length()
  let out = FixedArray::make(n, b'\x00')
  for i = 0; i < n; i = i + 1 {
    out[i] = (s[i].to_int() & 0xFF).to_byte()
  }
  Bytes::from_array(out)
}

///|
fn hex_u32(v : UInt) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder(capacity=8)
  for shift = 28; shift >= 0; shift = shift - 4 {
    let nib = ((v >> shift) & 0xFU).reinterpret_as_int()
    sb.write_char(digits[nib].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn VsockHost::enqueue_pkt(
  self : VsockHost,
  rt : @rt.Runtime,
  dst_port : Int,
  src_port : Int,
  op : Int,
  flags : Int,
  fwd_cnt : Int,
  payload : Bytes,
) -> Unit {
  let plen = payload.length()
  let pkt = FixedArray::make(44 + plen, b'\x00')
  put_u64_le(pkt, 0, VSOCK_HOST_CID)
  put_u64_le(pkt, 8, VSOCK_GUEST_CID)
  put_u32_le(pkt, 16, src_port)
  put_u32_le(pkt, 20, dst_port)
  put_u32_le(pkt, 24, plen)
  put_u16_le(pkt, 28, VSOCK_TYPE_STREAM)
  put_u16_le(pkt, 30, op)
  put_u32_le(pkt, 32, flags)
  put_u32_le(pkt, 36, VSOCK_BUF_ALLOC)
  put_u32_le(pkt, 40, fwd_cnt)
  for i = 0; i < plen; i = i + 1 {
    pkt[44 + i] = payload[i]
  }
  self.rx_queue.push(Bytes::from_array(pkt))
  // Raise kwvsock IRQ (bit 6) in wasm_host_irqs (rt.g_3)
  let irq_addr = rt.g_3.to_int()
  if irq_addr > 0 {
    let cur = rt.mem.load_i32(irq_addr)
    rt.mem.store_i32(irq_addr, cur | VSOCK_IRQ_BIT)
  }
}

///|
fn VsockHost::find_conn(
  self : VsockHost,
  guest_port : Int,
  host_port : Int,
) -> VsockConn? {
  for c in self.conns {
    if !c.closed && c.guest_port == guest_port && c.host_port == host_port {
      return Some(c)
    }
  }
  None
}

///|
fn VsockHost::has_rx(self : VsockHost) -> Bool {
  self.rx_head < self.rx_queue.length()
}

///|
fn VsockHost::rx_len(self : VsockHost) -> Int {
  if self.rx_head < self.rx_queue.length() {
    self.rx_queue[self.rx_head].length()
  } else {
    0
  }
}

///|
fn VsockHost::recv(self : VsockHost, rt : @rt.Runtime, buf_ptr : Int64, max_len : Int) -> Int {
  if self.rx_head >= self.rx_queue.length() {
    return 0
  }
  let pkt = self.rx_queue[self.rx_head]
  self.rx_head += 1
  if self.rx_head >= self.rx_queue.length() {
    self.rx_queue.clear()
    self.rx_head = 0
  }
  let n = if pkt.length() < max_len { pkt.length() } else { max_len }
  if buf_ptr != 0L && n > 0 {
    rt.mem.write_slice(buf_ptr.to_int(), pkt, 0, n)
  }
  n
}

///|
fn VsockHost::send(
  self : VsockHost,
  rt : @rt.Runtime,
  hdr_ptr : Int64,
  data_ptr : Int64,
  data_len : Int,
) -> Int {
  let hp = hdr_ptr.to_int()
  let src_port = rt.mem.load_i32(hp + 16)
  let dst_port = rt.mem.load_i32(hp + 20)
  let op = rt.mem.load_i16_u(hp + 30)
  let flags = rt.mem.load_i32(hp + 32)

  if op == VSOCK_OP_REQUEST {
    if dst_port == 1000 || dst_port == 1001 || dst_port == 1002 {
      let conn : VsockConn = {
        guest_port: src_port,
        host_port: dst_port,
        fwd_cnt: 0,
        crc: 0xFFFFFFFFU,
        closed: false,
      }
      self.conns.push(conn)
      self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RESPONSE, 0, 0, b"")
      if dst_port == 1002 {
        let pages = rt.mem.size()
        let mib = (pages * 64) / 1024
        let msg = "moon-linux Pure MoonBit AOT (unwasm)\nmem_pages=\{pages} (\{mib} MiB)\nservices=1000:echo,1001:moon-crc32,1002:moon-info\n"
        self.enqueue_pkt(
          rt,
          src_port,
          dst_port,
          VSOCK_OP_RW,
          0,
          0,
          ascii_bytes(msg),
        )
        self.enqueue_pkt(
          rt,
          src_port,
          dst_port,
          VSOCK_OP_SHUTDOWN,
          VSOCK_SHUTDOWN_SEND | VSOCK_SHUTDOWN_RCV,
          0,
          b"",
        )
        conn.closed = true
      }
    } else {
      self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RST, 0, 0, b"")
    }
    return 0
  }

  match self.find_conn(src_port, dst_port) {
    None => {
      if op != VSOCK_OP_RST {
        self.enqueue_pkt(rt, src_port, dst_port, VSOCK_OP_RST, 0, 0, b"")
      }
      0
    }
    Some(conn) => {
      if op == VSOCK_OP_RW {
        if data_len > 0 && data_ptr != 0L {
          let dp = data_ptr.to_int()
          conn.fwd_cnt += data_len
          if dst_port == 1000 {
            let buf = FixedArray::make(data_len, b'\x00')
            for i = 0; i < data_len; i = i + 1 {
              buf[i] = rt.mem.data[dp + i]
            }
            self.enqueue_pkt(
              rt,
              src_port,
              dst_port,
              VSOCK_OP_RW,
              0,
              conn.fwd_cnt,
              Bytes::from_array(buf),
            )
          } else if dst_port == 1001 {
            let mut c = conn.crc
            for i = 0; i < data_len; i = i + 1 {
              let b = rt.mem.data[dp + i].to_int().reinterpret_as_uint()
              let idx = ((c ^ b) & 0xFFU).reinterpret_as_int()
              c = self.crc_table[idx] ^ (c >> 8)
            }
            conn.crc = c
            self.enqueue_pkt(
              rt,
              src_port,
              dst_port,
              VSOCK_OP_CREDIT_UPDATE,
              0,
              conn.fwd_cnt,
              b"",
            )
          }
        }
      } else if op == VSOCK_OP_CREDIT_REQUEST {
        self.enqueue_pkt(
          rt,
          src_port,
          dst_port,
          VSOCK_OP_CREDIT_UPDATE,
          0,
          conn.fwd_cnt,
          b"",
        )
      } else if op == VSOCK_OP_SHUTDOWN {
        if (flags & VSOCK_SHUTDOWN_SEND) != 0 {
          if dst_port == 1001 {
            let final_crc = conn.crc ^ 0xFFFFFFFFU
            let resp = hex_u32(final_crc) + "\n"
            self.enqueue_pkt(
              rt,
              src_port,
              dst_port,
              VSOCK_OP_RW,
              0,
              conn.fwd_cnt,
              ascii_bytes(resp),
            )
          }
          self.enqueue_pkt(
            rt,
            src_port,
            dst_port,
            VSOCK_OP_SHUTDOWN,
            VSOCK_SHUTDOWN_SEND | VSOCK_SHUTDOWN_RCV,
            conn.fwd_cnt,
            b"",
          )
          conn.closed = true
        }
      } else if op == VSOCK_OP_RST {
        conn.closed = true
      }
      0
    }
  }
}
