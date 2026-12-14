///|
/// FV-02: any bit in positions 32..63. A set bit implies x >= 2^32.
/// covered means the known-zero mask covers all high bits.
pub fn high_bit(
  x : UInt64,
  upper : UInt64,
  bit : Bool,
  known : Bool,
  covered : Bool,
) -> Bool where {
  proof_require: x <= upper &&
  (!bit || x >= 4294967296UL) &&
  (!known || !bit) &&
  (!covered || known),
  proof_ensure: r => r,
} {
  !(upper <= 4294967295UL || covered) || !bit
}

///|
/// Unsigned wrap followed by zero-extension, expressed as remainder.
pub fn wrap(
  x : Int64,
) -> Int64 where {
  proof_require: 0L <= x && x < 4294967296L,
  proof_ensure: r => r == x,
} {
  x % 4294967296L
}
