///|
/// FV-05: mathematical model of a 64-step scan: MSB-first for clz, LSB-first
/// for ctz, any order for popcnt. `c == k` means the whole prefix counted so far.
///
/// The production implementation uses the MoonBit builtins `.clz()`, `.ctz()`,
/// and `.popcnt()` rather than this loop; the correspondence between the
/// builtins and this model is assumed, not proved.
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
