;; Phase 20 synthetic i64 kernel: every iteration extends the i32 state to
;; i64, multiplies/xors/adds in i64, and immediately wraps the result back to
;; i32 for the next iteration. This is the shape where `demand-i64` (opt-in)
;; removes BigInt work.
(module
  (func (export "f") (param $n i32) (result i32)
    (local $i i32)
    (local $h i32)
    (local.set $h (i32.const 88172645))
    (block $break
      (loop $loop
        (br_if $break (i32.ge_u (local.get $i) (local.get $n)))
        (local.set $h
          (i32.wrap_i64
            (i64.xor
              (i64.mul (i64.extend_i32_u (local.get $h)) (i64.const 6364136223846793003))
              (i64.add (i64.extend_i32_u (local.get $h)) (i64.const 1442695040888963407)))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $loop)))
    (local.get $h))
)
