;; SIMD kernel with v128.const operands inside the loop.
;; Exposes init() (fills 64 KiB input) and run() -> checksum.
(module
  (memory 4)
  (func (export "fill")
    (local $i i32)
    (block $done
      (loop $l
        (br_if $done (i32.ge_s (local.get $i) (i32.const 65536)))
        (v128.store (local.get $i)
          (v128.const i32x4 0x3f800000 0x40000000 0x40400000 0x40800000))
        (local.set $i (i32.add (local.get $i) (i32.const 16)))
        (br $l))))
  (func (export "run") (result i32)
    (local $i i32)
    (block $done
      (loop $l
        (br_if $done (i32.ge_s (local.get $i) (i32.const 65536)))
        (v128.store (i32.add (i32.const 65536) (local.get $i))
          (f32x4.add
            (f32x4.mul (v128.load (local.get $i))
                       (v128.const f32x4 2.5 2.5 2.5 2.5))
            (v128.const f32x4 1.0 1.0 1.0 1.0)))
        (local.set $i (i32.add (local.get $i) (i32.const 16)))
        (br $l)))
    (i32.add (i32.load (i32.const 65536)) (i32.load (i32.const 131068)))))
