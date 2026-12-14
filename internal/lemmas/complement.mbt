///|
/// FV-06: XOR as Boolean inequality, independently at each i32/i64 bit.
pub fn xor_bit(
  a : Bool,
  b : Bool,
) -> Bool where {
  proof_ensure: r => {
    (!a || (if b { !r } else { r })) && (!b || (if a { !r } else { r }))
  },
} {
  (a && !b) || (!a && b)
}
