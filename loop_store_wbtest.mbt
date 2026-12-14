///|
test "sink only non-observable bounded countdown stores" {
  let mem : Limits = { min: 1, max: None, shared: false, is_memory64: false, }
  let ma : MemArg = { align: 2, offset: 1, }
  let body : Array[Instr] = [
    I32Const(65531),
    LocalGet(1),
    LocalGet(0),
    I32Add,
    I32Store(ma),
    I32Const(65531),
    I32Load(ma),
    LocalSet(1),
    LocalGet(0),
    I32Const(1),
    I32Sub,
    LocalTee(0),
    BrIf(0),
  ]
  assert_true(
    sink_countdown_store(body, mem)
    is Some(
      [
        Loop(Empty, [LocalGet(1), LocalGet(0), I32Add, LocalSet(1), ..]),
        I32Const(65531),
        LocalGet(1),
        I32Store({ offset: 1, .. }),
      ],
    ),
  )
  for
    bad in [
      { ..mem, shared: true, },
      { ..mem, min: 0, },
      { ..mem, is_memory64: true, },
    ] {
    assert_true(sink_countdown_store(body, bad) is None)
  }
  let changes : Array[(Int32, Instr)] = [
    (3, I32DivS),
    (3, Call(0)),
    (5, I32Const(0)),
    (6, I32Load({ ..ma, offset: 2, })),
    (7, LocalSet(0)),
    (11, LocalTee(1)),
    (12, BrIf(1)),
  ]
  for change in changes {
    let copy = body.copy()
    copy[change.0] = change.1
    assert_true(sink_countdown_store(copy, mem) is None)
  }
  body[0] = I32Const(65532)
  body[5] = I32Const(65532)
  assert_true(sink_countdown_store(body, mem) is None)
}
