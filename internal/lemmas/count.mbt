///|
/// FV-05: scan MSB-first for clz, LSB-first for ctz, either for popcnt.
/// c == k means the entire prefix has counted so far.
pub fn count_step(
  k : Int64,
  c : Int64,
  bit : Bool,
  pop : Bool,
) -> Int64 where {
  proof_require: 0L <= c && c <= k && k < 64L,
  proof_ensure: r => {
    0L <= r &&
    r <= k + 1L &&
    (c != k || (pop && !bit) || (!pop && bit) || r == k + 1L)
  },
} {
  let take = if pop { bit } else { c == k && !bit }
  if take {
    c + 1L
  } else {
    c
  }
}

///|
/// At k=0 the invariant forces c=0. All matching bits preserve c=k.
pub fn count_end(
  c : Int64,
) -> Int64 where {
  proof_require: 0L <= c && c <= 64L,
  proof_ensure: r => r == c && (c != 64L || r == 64L),
} {
  wrap(c)
}
