(module
  (import "env" "host_throw" (func $host))
  (tag $a (param i32))
  (export "tag_a" (tag $a))
  (tag $b (param i32))
  (tag $wide (param i64))
  (func $throw-a (param i32) local.get 0 throw $a)
  (func $throw-b (param i32) local.get 0 throw $b)
  (func $throw-wide (param i64) local.get 0 throw $wide)
  (func (export "payload") (param i32) (result i32)
    try (result i32)
      local.get 0
      call $throw-a
      i32.const -1
    catch $a
      i32.const 1
      i32.add
    end)
  (func (export "wide") (result i64)
    try (result i64)
      i64.const 9007199254740993
      call $throw-wide
      i64.const 0
    catch $wide
    end)
  (func (export "rethrow_depth") (result i32)
    try (result i32)
      try (result i32)
        i32.const 37
        call $throw-b
        i32.const -1
      catch $a
        drop
        i32.const -2
      catch_all
        block
          rethrow 1
        end
        i32.const -3
      end
    catch $b
      i32.const 5
      i32.add
    end)
  (func (export "delegate_skip") (result i32)
    try (result i32)
      try (result i32)
        try (result i32)
          i32.const 41
          call $throw-a
          i32.const -1
        delegate 1
      catch $a
        drop
        i32.const -2
      end
    catch $a
      i32.const 1
      i32.add
    end)
  (func (export "normal") (result i32)
    try (result i32)
      i32.const 42
      br 0
    catch_all
      i32.const -1
    end)
  (func (export "host_typed") (result i32)
    try (result i32)
      call $host
      i32.const -1
    catch $a
      i32.const 7
      i32.add
    catch_all
      i32.const 9
    end)
  (func (export "uncaught")
    i32.const 42
    call $throw-a)
  (func (export "trap") (result i32)
    try (result i32)
      unreachable
    catch_all
      i32.const -1
    end))
