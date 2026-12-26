///|
/// Step 4: 静的 indirect call promotion の whitebox テスト。
/// テーブル不変性解析・静的スロットマップ・AST rewrite・インライン連鎖を検証する。

///|
fn icall_test_limits(min : Int32) -> Limits {
  { min, max: Some(min + 8), is_memory64: false, shared: false, }
}

///|
fn icall_test_table() -> TableDef {
  { elem_type: FuncRef, limits: icall_test_limits(8), }
}

///|
/// テスト用の最小 WasmModule: 定義テーブル 1 個（funcref, min 8）、import なし。
fn icall_test_module(
  types : Array[FuncType],
  func_type_indices : Array[Int32],
  codes : Array[FuncBody],
  exports : Array[Export],
  elems : Array[ElemSeg],
) -> WasmModule {
  {
    types,
    imports: [],
    func_type_indices,
    tables: [icall_test_table()],
    memories: [],
    globals: [],
    tags: [],
    exports,
    start: None,
    elems,
    codes,
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn icall_test_active(
  tableidx : Int32,
  offset : Int32,
  funcs : Array[Int32],
) -> ElemSeg {
  {
    mode: Active(tableidx, [I32Const(offset)]),
    elem_type: FuncRef,
    func_indices: funcs,
  }
}

///|
fn icall_test_cfg() -> TranspileConfig {
  {
    ..TranspileConfig::default("test/icall"),
    enable_inline: false,
    enable_icall_promote: true,
  }
}

///|
fn icall_test_i32_to_i32() -> FuncType {
  { params: [I32], results: [I32], }
}

///|
fn icall_test_simple_body() -> FuncBody {
  { locals: [], body: [LocalGet(0), I32Const(1), I32Add], }
}

///|
/// 再帰的に CallIndirect の個数を数える。
fn icall_test_count_call_indirect(instrs : Array[Instr]) -> Int32 {
  let mut n = 0
  for instr in instrs {
    match instr {
      CallIndirect(_, _) => n += 1
      Block(_, body) | Loop(_, body) =>
        n += icall_test_count_call_indirect(body)
      If(_, a, b) =>
        n += icall_test_count_call_indirect(a) +
          icall_test_count_call_indirect(b)
      LegacyTry(_, body, catches, _) => {
        n += icall_test_count_call_indirect(body)
        for c in catches {
          n += icall_test_count_call_indirect(c.body)
        }
      }
      _ => ()
    }
  }
  n
}

///|
/// 再帰的に Call の個数を数える。
fn icall_test_count_call(instrs : Array[Instr]) -> Int32 {
  let mut n = 0
  for instr in instrs {
    match instr {
      Call(_) => n += 1
      Block(_, body) | Loop(_, body) => n += icall_test_count_call(body)
      If(_, a, b) => n += icall_test_count_call(a) + icall_test_count_call(b)
      LegacyTry(_, body, catches, _) => {
        n += icall_test_count_call(body)
        for c in catches {
          n += icall_test_count_call(c.body)
        }
      }
      _ => ()
    }
  }
  n
}

///|
/// 候補を slot 昇順に並べた `If(TypeIdx, [Call], else)` の入れ子を数える。
fn icall_test_count_nested_dispatch(instrs : Array[Instr]) -> Int32 {
  for instr in instrs {
    match instr {
      If(TypeIdx(_), then_b, else_b) =>
        match then_b {
          [Call(_)] => return 1 + icall_test_count_nested_dispatch(else_b)
          _ => ()
        }
      _ => ()
    }
  }
  0
}

///|
fn icall_test_count_substr(haystack : String, needle : String) -> Int32 {
  let mut count = 0
  let mut rest = haystack
  while true {
    match rest.find(needle) {
      Some(p) => {
        count += 1
        let next = p + needle.length()
        if next >= rest.length() {
          break
        }
        rest = rest[next:].to_owned()
      }
      None => break
    }
  }
  count
}

///|
fn icall_test_file(files : Array[GeneratedFile], suffix : String) -> String {
  for f in files {
    if f.path.has_suffix(suffix) {
      return f.content
    }
  }
  abort("missing generated file: " + suffix)
}

// ---------------------------------------------------------------------------
// 1. テーブル不変性解析・静的スロットマップ
// ---------------------------------------------------------------------------

///|
test "icall_promote: defined unexported table with constant active elem is immutable and static" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0, 0],
    [
      icall_test_simple_body(),
      icall_test_simple_body(),
      icall_test_simple_body(),
    ],
    [],
    [icall_test_active(0, 0, [0, 1]), icall_test_active(0, 1, [2])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  assert_true(plan.table_immutable[0])
  assert_true(plan.table_static_known[0])
  // 後続の active elem が slot 1 を上書きする（instantiation 順）。
  assert_eq(plan.table_slots[0].get(0), Some(0))
  assert_eq(plan.table_slots[0].get(1), Some(2))
  assert_eq(plan.table_slots[0].length(), 2)
}

///|
test "icall_promote: ref.null slot is stored as -1 and never becomes a candidate" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      icall_test_simple_body(),
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [-1, 0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  assert_true(plan.table_immutable[0])
  assert_eq(plan.table_slots[0].get(0), Some(-1))
  assert_eq(plan.table_slots[0].get(1), Some(0))
  let res = icall_promote_func(plan, ft, m.codes[1])
  // slot 0 の null は候補から除外され、slot 1 の func 0 のみが候補。
  assert_eq(res.promoted_sites, 1)
  assert_eq(res.promoted_callees, [0])
  // ガードは slot 1 のみ。slot 0 は fallback の CallIndirect が trap する。
  let body = res.body.body
  assert_true(body[2] is LocalSet(1))
  assert_true(body[3] is LocalGet(1))
  assert_true(body[4] is I32Const(1))
  assert_true(body[5] is I32Eq)
  assert_true(
    body[6] is If(TypeIdx(0), [Call(0)], [LocalGet(1), CallIndirect(0, 0)]),
  )
}

///|
test "icall_promote: non-constant active elem offset marks static map unknown" {
  let ft = icall_test_i32_to_i32()
  let seg : ElemSeg = {
    mode: Active(0, [I32Const(0), I32Const(1), I32Add]),
    elem_type: FuncRef,
    func_indices: [0],
  }
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      icall_test_simple_body(),
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [seg],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  assert_true(plan.table_immutable[0])
  assert_false(plan.table_static_known[0])
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 0)
  assert_eq(res.body.locals.length(), 0)
  assert_true(res.body.body[2] is CallIndirect(0, 0))
}

///|
test "icall_promote: exported table is treated mutable (host can table.set/grow)" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      icall_test_simple_body(),
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [
      { name: "t", kind: Table, index: 0, },
      { name: "run", kind: Func, index: 1, },
    ],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  assert_false(plan.table_immutable[0])
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 0)
  assert_true(res.body.body[2] is CallIndirect(0, 0))
}

///|
test "icall_promote: imported table is treated mutable (host owns it)" {
  let ft = icall_test_i32_to_i32()
  let base = icall_test_module(
    [ft],
    [0, 0],
    [
      icall_test_simple_body(),
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let m : WasmModule = {
    ..base,
    imports: [
      {
        module_name: "env",
        name: "tbl",
        desc: Table(FuncRef, icall_test_limits(8)),
      },
    ],
    tables: [],
  }
  let plan = build_module_plan(m, icall_test_cfg())
  assert_false(plan.table_immutable[0])
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 0)
  assert_true(res.body.body[2] is CallIndirect(0, 0))
}

///|
test "icall_promote: table.set in reachable function makes table mutable" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      {
        locals: [],
        body: [LocalGet(0), I32Const(0), I32Const(0), TableSet(0)],
      },
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  assert_false(plan.table_immutable[0])
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 0)
  assert_true(res.body.body[2] is CallIndirect(0, 0))
}

///|
test "icall_promote: table mutation in unreachable function does not make table mutable" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0, 0],
    [
      icall_test_simple_body(),
      {
        locals: [],
        body: [LocalGet(0), I32Const(0), I32Const(0), TableSet(0)],
      },
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 2, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  // func 1 は export/start/elem から到達不能なので DCE 対象かつ実行されない。
  assert_true(plan.table_immutable[0])
  assert_eq(plan.table_slots[0].get(0), Some(0))
  let res = icall_promote_for_test(plan, ft, m, 2)
  assert_eq(res.promoted_sites, 1)
}

///|
fn icall_promote_for_test(
  plan : ModulePlan,
  ft : FuncType,
  m : WasmModule,
  def_idx : Int32,
) -> IcallPromoteResult {
  icall_promote_func(plan, ft, m.codes[def_idx])
}

///|
test "icall_promote: table.grow/fill/init/copy(dst) mutations disable promotion" {
  let ft = icall_test_i32_to_i32()
  let caller : FuncBody = {
    locals: [],
    body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)],
  }
  let mutators : Array[Array[Instr]] = [
    [I32Const(0), I32Const(1), TableGrow(0), Drop],
    [I32Const(0), I32Const(0), I32Const(1), TableFill(0)],
    [I32Const(0), I32Const(0), I32Const(1), TableInit(0, 0)],
    [I32Const(0), I32Const(0), I32Const(1), TableCopy(0, 0)],
  ]
  for body in mutators {
    let m = icall_test_module(
      [ft],
      [0, 0],
      [{ locals: [], body, }, caller],
      [{ name: "run", kind: Func, index: 1, }],
      [icall_test_active(0, 0, [0])],
    )
    let plan = build_module_plan(m, icall_test_cfg())
    assert_false(plan.table_immutable[0])
    let res = icall_promote_func(plan, ft, m.codes[1])
    assert_eq(res.promoted_sites, 0)
    assert_true(res.body.body[2] is CallIndirect(0, 0))
  }
}

///|
test "icall_promote: table.copy reads src but only mutates dst" {
  let ft = icall_test_i32_to_i32()
  let base = icall_test_module(
    [ft],
    [0, 0],
    [
      {
        locals: [],
        body: [I32Const(0), I32Const(0), I32Const(1), TableCopy(1, 0)],
      },
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0]), icall_test_active(1, 0, [0])],
  )
  let m : WasmModule = {
    ..base,
    tables: [icall_test_table(), icall_test_table()],
  }
  let plan = build_module_plan(m, icall_test_cfg())
  // table 0 は src として読まれるだけなので不変のまま。
  assert_true(plan.table_immutable[0])
  // table 1 は dst なので可変。
  assert_false(plan.table_immutable[1])
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 1)
}

///|
test "icall_promote: table.get/table.size are read-only and keep table immutable" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      {
        locals: [],
        body: [LocalGet(0), TableGet(0), Drop, TableSize(0), Drop],
      },
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  assert_true(plan.table_immutable[0])
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 1)
}

///|
test "icall_promote: mutation in start function disables promotion" {
  let ft = icall_test_i32_to_i32()
  let base = icall_test_module(
    [ft],
    [0, 0, 0],
    [
      icall_test_simple_body(),
      {
        locals: [],
        body: [I32Const(0), I32Const(0), I32Const(0), TableSet(0)],
      },
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 2, }],
    [icall_test_active(0, 0, [0])],
  )
  let m : WasmModule = { ..base, start: Some(1), }
  let plan = build_module_plan(m, icall_test_cfg())
  // start 関数は compute_reachable_funcs で到達可能に含まれる。
  assert_false(plan.table_immutable[0])
  let res = icall_promote_func(plan, ft, m.codes[2])
  assert_eq(res.promoted_sites, 0)
}

// ---------------------------------------------------------------------------
// 2. AST rewrite（候補数・ガード・fallback・canonical signature）
// ---------------------------------------------------------------------------

///|
test "icall_promote: single matching candidate rewrites to guarded direct call with fallback" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      icall_test_simple_body(),
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  let res = icall_promote_func(plan, ft, m.codes[1])
  assert_eq(res.promoted_sites, 1)
  assert_eq(res.promoted_callees, [0])
  // 一時 i32 local が末尾に 1 個追加される。
  assert_eq(res.body.locals, [I32])
  let b = res.body.body
  assert_eq(b.length(), 7)
  // 元の引数評価（LocalGet(0)）→ index を一時 local へ退避。
  assert_true(b[0] is LocalGet(0))
  assert_true(b[1] is I32Const(0))
  assert_true(b[2] is LocalSet(1))
  // idx == 0 ガード。then は直接 Call(0)、else は元の CallIndirect に戻る。
  assert_true(b[3] is LocalGet(1))
  assert_true(b[4] is I32Const(0))
  assert_true(b[5] is I32Eq)
  assert_true(
    b[6] is If(TypeIdx(0), [Call(0)], [LocalGet(1), CallIndirect(0, 0)]),
  )
  // fallback の CallIndirect は 1 個だけ残る（ガードは省略しない）。
  assert_eq(icall_test_count_call_indirect(b), 1)
  assert_eq(icall_test_count_call(b), 1)
}

///|
test "icall_promote: 2 to 4 candidates become nested if-else dispatch with fallback" {
  let ft = icall_test_i32_to_i32()
  let callee : FuncBody = { locals: [], body: [LocalGet(0)], }
  let caller : FuncBody = {
    locals: [],
    body: [LocalGet(0), I32Const(7), CallIndirect(0, 0)],
  }
  // 2 candidates: slots 0 and 2.
  let m2 = icall_test_module(
    [ft],
    [0, 0, 0, 0],
    [callee, callee, callee, caller],
    [{ name: "run", kind: Func, index: 3, }],
    [icall_test_active(0, 0, [0, -1, 1])],
  )
  let plan2 = build_module_plan(m2, icall_test_cfg())
  let r2 = icall_promote_func(plan2, ft, m2.codes[3])
  assert_eq(r2.promoted_sites, 1)
  assert_eq(r2.promoted_callees, [0, 1])
  let b2 = r2.body.body
  assert_true(b2[2] is LocalSet(1))
  // 外側 If: slot 0 -> Call(0)。else に slot 2 -> Call(1) の内側 If。
  assert_true(b2[3] is LocalGet(1))
  assert_true(b2[4] is I32Const(0))
  assert_true(b2[5] is I32Eq)
  assert_true(b2[6] is If(TypeIdx(0), [Call(0)], _))
  match b2[6] {
    If(_, then_b, else_b) => {
      assert_true(then_b[0] is Call(0))
      assert_eq(else_b.length(), 4)
      assert_true(else_b[0] is LocalGet(1))
      assert_true(else_b[1] is I32Const(2))
      assert_true(else_b[2] is I32Eq)
      assert_true(
        else_b[3]
        is If(TypeIdx(0), [Call(1)], [LocalGet(1), CallIndirect(0, 0)]),
      )
    }
    _ => abort("expected outer If")
  }
  assert_eq(icall_test_count_call_indirect(b2), 1)
  // 4 candidates: all slots 0..3 -> 4 nested Ifs, one fallback.
  let m4 = icall_test_module(
    [ft],
    [0, 0, 0, 0, 0, 0],
    [callee, callee, callee, callee, callee, caller],
    [{ name: "run", kind: Func, index: 5, }],
    [icall_test_active(0, 0, [0, 1, 2, 3])],
  )
  let plan4 = build_module_plan(m4, icall_test_cfg())
  let r4 = icall_promote_func(plan4, ft, m4.codes[5])
  assert_eq(r4.promoted_sites, 1)
  assert_eq(r4.promoted_callees, [0, 1, 2, 3])
  assert_eq(icall_test_count_call_indirect(r4.body.body), 1)
  assert_eq(icall_test_count_call(r4.body.body), 4)
  // 各直接 Call は入れ子の If で slot 0..3 を順にガードし、最内 else が fallback。
  assert_eq(icall_test_count_nested_dispatch(r4.body.body), 4)
}

///|
test "icall_promote: 5 to 8 candidates use balanced I32LtU binary dispatch with fallbacks" {
  let ft = icall_test_i32_to_i32()
  let callee : FuncBody = { locals: [], body: [LocalGet(0)], }
  let caller : FuncBody = {
    locals: [],
    body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)],
  }
  // 5 candidates: slots 0..4
  let m5 = icall_test_module(
    [ft],
    [0, 0, 0, 0, 0, 0, 0],
    [callee, callee, callee, callee, callee, callee, caller],
    [{ name: "run", kind: Func, index: 6, }],
    [icall_test_active(0, 0, [0, 1, 2, 3, 4])],
  )
  let plan5 = build_module_plan(m5, icall_test_cfg())
  let r5 = icall_promote_func(plan5, ft, m5.codes[6])
  assert_eq(r5.promoted_sites, 1)
  assert_eq(r5.promoted_callees, [0, 1, 2, 3, 4])
  assert_eq(r5.body.locals, [I32])
  assert_eq(icall_test_count_call(r5.body.body), 5)
  assert_true(icall_test_count_call_indirect(r5.body.body) >= 1)
  // Root split for 5 candidates uses I32LtU on slot 2 (mid = 2).
  assert_true(r5.body.body[3] is LocalGet(1))
  assert_true(r5.body.body[4] is I32Const(2))
  assert_true(r5.body.body[5] is I32LtU)
  // 8 candidates: slots 0..7 -> balanced binary tree (depth <= 4).
  let m8 = icall_test_module(
    [ft],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [
      callee, callee, callee, callee, callee, callee, callee, callee, callee, caller,
    ],
    [{ name: "run", kind: Func, index: 9, }],
    [icall_test_active(0, 0, [0, 1, 2, 3, 4, 5, 6, 7])],
  )
  let plan8 = build_module_plan(m8, icall_test_cfg())
  let r8 = icall_promote_func(plan8, ft, m8.codes[9])
  assert_eq(r8.promoted_sites, 1)
  assert_eq(r8.promoted_callees, [0, 1, 2, 3, 4, 5, 6, 7])
  assert_eq(icall_test_count_call(r8.body.body), 8)
  assert_true(r8.body.body[4] is I32Const(4))
  assert_true(r8.body.body[5] is I32LtU)
  assert_eq(icall_test_max_if_depth(r8.body.body), 4)
}

///|
fn icall_test_max_if_depth(instrs : Array[Instr]) -> Int32 {
  let mut best : Int32 = 0
  for ins in instrs {
    match ins {
      If(_, t, e) => {
        let dt = icall_test_max_if_depth(t)
        let de = icall_test_max_if_depth(e)
        let child = if dt > de { dt } else { de }
        let d = 1 + child
        if d > best {
          best = d
        }
      }
      _ => ()
    }
  }
  best
}

///|
test "icall_promote: more than 8 candidates leaves CallIndirect unchanged" {
  let ft = icall_test_i32_to_i32()
  let callee : FuncBody = { locals: [], body: [LocalGet(0)], }
  let caller : FuncBody = {
    locals: [],
    body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)],
  }
  let m = icall_test_module(
    [ft],
    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [
      callee, callee, callee, callee, callee, callee, callee, callee, callee, callee,
      caller,
    ],
    [{ name: "run", kind: Func, index: 10, }],
    [icall_test_active(0, 0, [0, 1, 2, 3, 4, 5, 6, 7, 8])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  let res = icall_promote_func(plan, ft, m.codes[10])
  assert_eq(res.promoted_sites, 0)
  assert_eq(res.body.locals.length(), 0)
  assert_true(res.body.body[2] is CallIndirect(0, 0))
  assert_eq(icall_test_count_call(res.body.body), 0)
  assert_eq(icall_test_count_call_indirect(res.body.body), 1)
}

///|
test "icall_promote: zero matching candidates leaves CallIndirect unchanged" {
  let ft_i32 = icall_test_i32_to_i32()
  let ft_i64 : FuncType = { params: [I64], results: [I64], }
  let i64_callee : FuncBody = { locals: [], body: [LocalGet(0)], }
  let caller : FuncBody = {
    locals: [],
    body: [LocalGet(0), I32Const(0), CallIndirect(1, 0)],
  }
  let m = icall_test_module(
    [ft_i64, ft_i32],
    [0, 1],
    [i64_callee, caller],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  let res = icall_promote_func(plan, ft_i32, m.codes[1])
  assert_eq(res.promoted_sites, 0)
  assert_eq(res.body.locals.length(), 0)
  assert_true(res.body.body[2] is CallIndirect(1, 0))
  assert_eq(icall_test_count_call(res.body.body), 0)
}

///|
test "icall_promote: canonical signature equality matches duplicate type indices" {
  // type 0 と type 1 は同じ (i32)->i32。type 2 は (i64)->i64。
  let ft0 = icall_test_i32_to_i32()
  let ft2 : FuncType = { params: [I64], results: [I64], }
  let callee : FuncBody = { locals: [], body: [LocalGet(0)], }
  // call_indirect は type index 1 を使うが、table の func 0 は type 0。
  // canonical sig_id が等しいので候補になり、fallback は元の typeidx=1 を保つ。
  let caller : FuncBody = {
    locals: [],
    body: [LocalGet(0), I32Const(0), CallIndirect(1, 0)],
  }
  let m = icall_test_module(
    [ft0, icall_test_i32_to_i32(), ft2],
    [0, 1],
    [callee, caller],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  let res = icall_promote_func(plan, ft0, m.codes[1])
  assert_eq(res.promoted_sites, 1)
  assert_eq(res.promoted_callees, [0])
  assert_true(
    res.body.body[6]
    is If(TypeIdx(1), [Call(0)], [LocalGet(1), CallIndirect(1, 0)]),
  )
  // type index 2 は canonical にも一致しないので候補 0。
  let caller2 : FuncBody = {
    locals: [],
    body: [I64Const(0L), I32Const(0), CallIndirect(2, 0)],
  }
  let m2 = icall_test_module(
    [ft0, icall_test_i32_to_i32(), ft2],
    [0, 1],
    [callee, caller2],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan2 = build_module_plan(m2, icall_test_cfg())
  let res2 = icall_promote_func(plan2, ft2, m2.codes[1])
  assert_eq(res2.promoted_sites, 0)
  assert_true(res2.body.body[2] is CallIndirect(2, 0))
}

///|
test "icall_promote: rewrite recurses into Block/Loop/If/LegacyTry" {
  let ft = icall_test_i32_to_i32()
  let callee : FuncBody = { locals: [], body: [LocalGet(0)], }
  let ci : Array[Instr] = [LocalGet(0), I32Const(0), CallIndirect(0, 0)]
  let caller : FuncBody = {
    locals: [],
    body: [
      Block(Empty, ci),
      Loop(Empty, ci),
      If(Empty, ci, ci),
      LegacyTry(Empty, ci, [{ tag: None, body: ci, }], None),
    ],
  }
  let m = icall_test_module(
    [ft],
    [0, 0],
    [callee, caller],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let plan = build_module_plan(m, icall_test_cfg())
  let res = icall_promote_func(plan, ft, m.codes[1])
  // Block(1) + Loop(1) + If(2) + LegacyTry(1 body + 1 catch) = 6 sites。
  assert_eq(res.promoted_sites, 6)
  assert_eq(res.promoted_callees, [0])
  // fallback の CallIndirect は各サイト 1 個ずつ残る。
  assert_eq(icall_test_count_call_indirect(res.body.body), 6)
  assert_eq(icall_test_count_call(res.body.body), 6)
}

///|
test "icall_promote: config flag disables promotion and leaves body untouched" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      icall_test_simple_body(),
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let cfg_off : TranspileConfig = {
    ..icall_test_cfg(),
    enable_icall_promote: false,
  }
  let plan_off = build_module_plan(m, cfg_off)
  // 不変性解析自体は cfg に依存しない。
  assert_true(plan_off.table_immutable[0])
  let out_off = transpile(m, cfg_off)
  assert_eq(out_off.stats.icall_promoted_sites, 0)
  assert_eq(out_off.stats.icall_inlined_after_promotion, 0)
  let code_off = icall_test_file(out_off.files, "chunk_000/funcs.mbt")
  // promotion OFF では直接 call 分岐（ガード）が出ない。
  // `p_0 + 1` は callee f_0 自身の定義に 1 回だけ現れる。
  assert_true(!code_off.contains("f_0(rt, "))
  assert_eq(icall_test_count_substr(code_off, "p_0 + 1"), 1)
  // promotion ON では直接 call 分岐が生成される。
  let cfg_on = icall_test_cfg()
  let out_on = transpile(m, cfg_on)
  assert_eq(out_on.stats.icall_promoted_sites, 1)
  assert_eq(out_on.stats.icall_inlined_after_promotion, 0)
  let code_on = icall_test_file(out_on.files, "chunk_000/funcs.mbt")
  assert_true(code_on.contains("f_0(rt, "))
  assert_eq(icall_test_count_substr(code_on, "p_0 + 1"), 1)
}

///|
test "icall_promote: inline chain removes promoted direct call and exposes callee body" {
  let ft = icall_test_i32_to_i32()
  let m = icall_test_module(
    [ft],
    [0, 0],
    [
      { locals: [], body: [LocalGet(0), I32Const(1), I32Add], },
      { locals: [], body: [LocalGet(0), I32Const(0), CallIndirect(0, 0)], },
    ],
    [{ name: "run", kind: Func, index: 1, }],
    [icall_test_active(0, 0, [0])],
  )
  let cfg : TranspileConfig = {
    ..icall_test_cfg(),
    enable_inline: true,
    enable_icall_promote: true,
  }
  let out = transpile(m, cfg)
  assert_eq(out.stats.icall_promoted_sites, 1)
  assert_eq(out.stats.icall_inlined_after_promotion, 1)
  let code = icall_test_file(out.files, "chunk_000/funcs.mbt")
  // 昇格後の直接 call は inliner に展開され、callee の本体（+1）が then 枝へ入る。
  // `+ 1` の出現は f_0 自身の定義と inlined then 枝の 2 回。
  assert_eq(icall_test_count_substr(code, "+ 1"), 2)
  assert_true(!code.contains("f_0(rt, "))
  // 不一致時の fallback（元の間接呼び出し）は 1 サイト分だけ残る。
  assert_true(code.contains("rt.table_get(0,"))
  assert_true(code.contains("wasm trap: out of bounds table access"))
  assert_true(code.contains("wasm trap: indirect call type mismatch"))
  // 直接 call が消えたことにより、then 枝で callee を呼ぶ fn_sig 参照も無い。
  let fn_sig_pos = match code.find("rt.fn_sig_0[") {
    Some(p) => p
    None => -1
  }
  assert_true(fn_sig_pos >= 0)
  // promotion OFF + inline ON では間接呼び出ししかないため、+1 は現れない。
  let cfg_off : TranspileConfig = { ..cfg, enable_icall_promote: false, }
  let out_off = transpile(m, cfg_off)
  assert_eq(out_off.stats.icall_promoted_sites, 0)
  let code_off = icall_test_file(out_off.files, "chunk_000/funcs.mbt")
  // promotion OFF では callee 定義内の 1 回だけ。then 枝への展開は無い。
  assert_eq(icall_test_count_substr(code_off, "+ 1"), 1)
}
