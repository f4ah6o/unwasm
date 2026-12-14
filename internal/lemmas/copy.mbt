///|
/// FV-04: track the original slot index supplying j, not its value.
/// Widen valid nonnegative i32 indices to Int64 for arithmetic.
pub fn copy_prefix(
  src : Int64,
  dst : Int64,
  k : Int64,
  j : Int64,
) -> Int64 where {
  proof_require: 0L <= src &&
  src <= 2147483647L &&
  0L <= dst &&
  dst <= 2147483647L &&
  0L <= k &&
  k <= 2147483647L &&
  0L <= j &&
  j <= 2147483647L,
  proof_ensure: r => {
    ((dst <= j && j < dst + k) && r == src + (j - dst)) ||
    ((j < dst || dst + k <= j) && r == j)
  },
} {
  if dst <= j && j < dst + k {
    src + (j - dst)
  } else {
    j
  }
}

///|
/// Initial identity, preservation after writing snapshot[k], and final mapping.
/// The snapshot always names an original slot, even inside the destination.
pub fn copy_laws(
  src : Int64,
  dst : Int64,
  n : Int64,
  k : Int64,
  j : Int64,
) -> Bool where {
  proof_require: 0L <= src &&
  src <= 2147483647L &&
  0L <= dst &&
  dst <= 2147483647L &&
  0L <= k &&
  k <= n &&
  n <= 2147483647L &&
  0L <= j &&
  j <= 2147483647L,
  proof_ensure: r => r,
} {
  let initial = copy_prefix(src, dst, 0L, j)
  let current = copy_prefix(src, dst, k, j)
  let valid = if k < n {
    let updated = if j == dst + k { src + k } else { current }
    updated == copy_prefix(src, dst, k + 1L, j)
  } else if j >= dst && j - dst < n {
    current == src + (j - dst)
  } else {
    current == j
  }
  initial == j && valid
}
