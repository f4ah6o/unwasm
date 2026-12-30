///|
/// Wasm div_s traps on division by zero and on MIN / -1. Enumerate
/// concrete operand pairs so the oracle does not rely on interval algebra.
/// The proof checks soundness. Also check that each safe interval here
/// keeps the optimization available.
test "can_elide agrees with signed division traps at i32 and i64 boundaries" {
  for min in [-2147483648L, -9223372036854775807L - 1L] {
    for amin in [min, min + 1L] {
      for lo = -3; lo <= 3; lo = lo + 1 {
        for hi = lo; hi <= 3; hi = hi + 1 {
          let mut safe = true
          for a = amin; a <= min + 1L; a = a + 1L {
            for b = lo; b <= hi; b = b + 1 {
              if b == 0 || (a == min && b == -1) {
                safe = false
              }
            }
          }
          let non_zero = hi < 0 || lo > 0
          assert_eq(
            @div_guard.can_elide(
              amin,
              lo.to_int64(),
              hi.to_int64(),
              non_zero,
              min,
            ),
            safe,
            msg="MIN=\{min}, amin=\{amin}, divisor=[\{lo}, \{hi}]",
          )
        }
      }
    }
  }
}

///|
/// The set {-1, 1} excludes zero, even though its interval contains zero.
/// Losing that fact makes zero a possible divisor again.
test "can_elide respects non-zero evidence separately from the divisor bounds" {
  let min = -2147483648L
  assert_true(@div_guard.can_elide(min + 1L, -1L, 1L, true, min))
  assert_false(@div_guard.can_elide(min + 1L, -1L, 1L, false, min))
  assert_false(@div_guard.can_elide(min, -1L, 1L, true, min))
}
