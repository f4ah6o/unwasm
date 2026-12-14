///|
/// If the guard succeeds, the dividend excludes min or the divisor excludes -1.
pub fn can_elide(
  amin : Int64,
  bmin : Int64,
  bmax : Int64,
  non_zero : Bool,
  min_value : Int64,
) -> Bool where {
  proof_ensure: r => {
    !r || (non_zero && !(amin <= min_value && bmin <= -1L && -1L <= bmax))
  },
} {
  non_zero && (amin > min_value || bmin > -1L || bmax < -1L)
}
