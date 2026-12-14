///|
/// FV-03: u is the unsigned interpretation of the original i32 bits.
/// Normalize signed extension without taking a negative remainder.
pub fn r02_signed(
  u : Int64,
) -> Int64 where {
  proof_require: 0L <= u && u < 4294967296L,
  proof_ensure: r => r == u,
} {
  let s = if u < 2147483648L { u } else { u - 4294967296L }
  if s < 0L {
    s + 4294967296L
  } else {
    s
  }
}

///|
/// Zero extension preserves u; wrapping takes the low 32 bits.
pub fn r02_unsigned(
  u : Int64,
) -> Int64 where {
  proof_require: 0L <= u && u < 4294967296L,
  proof_ensure: r => r == u,
} {
  wrap(u)
}
