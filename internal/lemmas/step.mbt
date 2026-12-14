///|
/// FV-01: arbitrary local i, with v computed before either write.
/// loaded is the value read back from the same in-bounds word.
pub fn step(
  i : Int32,
  acc : Int32,
  counter : Int32,
  prior : Int64,
  v : Int64,
  loaded : Int64,
  c : Int64,
) -> Bool where {
  proof_require: acc != counter && loaded == v && 0L <= c && c < 4294967296L,
  proof_ensure: r => r,
} {
  let original = if i == acc { loaded } else { prior }
  let direct = if i == acc { v } else { prior }
  let after_acc = if counter == acc { loaded } else { c }
  let left = if after_acc == 0L { 4294967295L } else { after_acc - 1L }
  let right = if c == 0L { 4294967295L } else { c - 1L }
  let l = if i == counter { left } else { original }
  let r = if i == counter { right } else { direct }
  let rank = if c == 0L { 4294967296L } else { c }
  l == r &&
  left == right &&
  right == rank - 1L &&
  right >= 0L &&
  (i != acc || l == v)
}

///|
/// FV-01: arbitrary byte q at exit. encoded is the corresponding byte
/// of LE32(v); outside the word the two incoming memories must agree.
pub fn exit_byte(
  q : Int64,
  p : Int64,
  src : Int32,
  delayed : Int32,
  encoded : Int32,
) -> Bool where {
  proof_require: 0L <= p &&
  p <= 65532L &&
  (src == delayed || (p <= q && q < p + 4L)),
  proof_ensure: r => r,
} {
  let original = if p <= q && q < p + 4L { encoded } else { src }
  let final_byte = if p <= q && q < p + 4L { encoded } else { delayed }
  original == final_byte && (original == src || (p <= q && q < p + 4L))
}
