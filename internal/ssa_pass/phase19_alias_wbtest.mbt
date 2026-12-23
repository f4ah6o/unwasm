///|
/// Phase 19 Step 1: SSA パイプライン高速化（検証集約・解析キャッシュ・稠密配列）と
/// Base+Offset 非エイリアス解析の whitebox テスト。

///|
/// 全 15 規則を有効にした「検証集約モード」の config（テスト用にメモリ下限付き）。
fn p19_all_aggregate() -> PassConfig {
  let all = PassConfig::all()
  { ..all, verify_each_pass: false, has_memory: true, mem_min_pages: 1, }
}

///|
/// 全 15 規則を有効にした「毎パス検証モード」の config。
fn p19_all_each() -> PassConfig {
  let all = PassConfig::all()
  { ..all, verify_each_pass: true, has_memory: true, mem_min_pages: 1, }
}

///|
test "phase19 config: verify_each_pass defaults false, all/t_only keep per-pass verification" {
  let d = PassConfig::default()
  assert_false(d.verify_each_pass)
  let all = PassConfig::all()
  assert_true(all.verify_each_pass)
  assert_true(t_only("range").verify_each_pass)
  assert_true(t_only("load-fwd").verify_each_pass)
  assert_true(t_only("store-elim").verify_each_pass)
}

///|
test "phase19 range: dense FixedArray lookup is bounds-safe and deterministic" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [p10_c_i32(0, 7, 0), t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(0), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let a = analyze_ranges(f)
  assert_true(a.get(t_v(0)) is Some(_))
  assert_eq(a.facts.length(), f.values.length())
  // 範囲外の ValueId は None / ⊤（クラッシュしない）。
  assert_true(a.get(t_v(-1)) is None)
  assert_true(a.get(t_v(3)) is None)
  assert_true(a.get(t_v(1000)) is None)
  assert_true(a.fact_or_top(f, t_v(-1)).is_top())
  assert_true(a.fact_or_top(f, t_v(1000)).is_top())
  // 同じ入力からは同じ dump（決定論）。
  assert_eq(a.dump(f), analyze_ranges(f).dump(f))
  assert_eq(a.dump(f), analyze_ranges(f).dump(f))
}

///|
test "phase19 simplify: aggregate verification mode matches per-pass mode and single-rule sequence" {
  // メモリ・ループ・式復元を含む関数で、キャッシュ共有ありの all 実行と
  // 1 規則ずつ新規解析する参照列の結果（IR・適用回数・拒否件数）が一致する。
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 param base
      @ssa.I32, // v1 param value
      @ssa.I32, // v2 const 16
      @ssa.I32, // v3 masked base
      @ssa.I32, // v4 store value
      @ssa.I32, // v5 load
      @ssa.I32, // v6 second load
      @ssa.I32, // v7 add
    ],
    [
      t_op(0, @ssa.Const(@ssa.I32(16), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(2), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(2), t_v(4))),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(3), t_v(4))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(3), t_v(5))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(3), t_v(6))),
      t_op(6, @ssa.Bin(@ssa.I32Add, t_v(5), t_v(6), t_v(7))),
    ],
    @ssa.Yield([t_v(7)]),
  )
  assert_eq(t_error_codes(f), "")
  let aggregate = simplify(f, p19_all_aggregate())
  let each = simplify(f, p19_all_each())
  assert_eq(t_dump(aggregate.func), t_dump(each.func))
  assert_eq(t_applied_total(aggregate), t_applied_total(each))
  assert_eq(aggregate.rejected, each.rejected)
  assert_eq(t_error_codes(aggregate.func), "")
  // キャッシュなしの参照列: 1 規則ずつ simplify を呼ぶ。
  let rules = [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ]
  let mut manual = f
  let manual_applied : Map[String, Int32] = Map([])
  let manual_rejected : Map[String, Int32] = Map([])
  for rule in rules {
    let rule_cfg = { ..t_only(rule), has_memory: true, mem_min_pages: 1, }
    let r = simplify(manual, rule_cfg)
    manual = r.func
    for p in r.applied {
      if p.1 > 0 {
        match manual_applied.get(p.0) {
          Some(n) => manual_applied[p.0] = n + p.1
          None => manual_applied[p.0] = p.1
        }
      }
    }
    for p in r.rejected {
      match manual_rejected.get(p.0) {
        Some(n) => manual_rejected[p.0] = n + p.1
        None => manual_rejected[p.0] = p.1
      }
    }
  }
  assert_eq(t_dump(aggregate.func), t_dump(manual))
  for rule in rules {
    let expected = match manual_applied.get(rule) {
      Some(n) => n
      None => 0
    }
    assert_eq(t_applied(aggregate, rule), expected)
  }
  let mismatch : Ref[Int32] = { val: 0, }
  manual_rejected.each(fn(k, v) {
    if t_rejected(aggregate, k) != v {
      mismatch.val = mismatch.val + 1
    }
  })
  assert_eq(mismatch.val, 0)
  let manual_key_count : Ref[Int32] = { val: 0, }
  manual_rejected.each(fn(_k, _v) {
    manual_key_count.val = manual_key_count.val + 1
  })
  assert_eq(aggregate.rejected.length(), manual_key_count.val)
}

///|
test "phase19 simplify: aggregate mode still surfaces verifier failures" {
  let invalid = t_func([], [@ssa.I32], [@ssa.I32], [], @ssa.Yield([t_v(0)]))
  let cfg = { ..t_only("r01"), verify_each_pass: false, }
  let mut caught = false
  try {
    let _ = simplify(invalid, cfg)
    abort("expected SimplifyError")
  } catch {
    VerifyFailed(msg) => {
      caught = true
      assert_true(msg.contains("verifier failed before simplify"))
      assert_true(msg.contains("E_SSA_"))
    }
  }
  assert_true(caught)
  // 出口の集約検証: 入力は妥当だがパスが壊す場合を模擬するのは難しいため、
  // 入口を通過できない不正 IR で入口検証が効くことを確認済み。妥当な IR では
  // 出口検証を通り、全規則 OFF は従来どおり検証せず恒等。
  let ok = t_simple_add()
  let off = simplify(invalid, PassConfig::default())
  assert_eq(t_dump(off.func), t_dump(invalid))
  assert_eq(t_applied_total(off), 0)
  assert_eq(t_error_codes(ok), "")
}

///|
test "phase19 licm: plan is shared with expr and matches standalone plans" {
  // ループ内の不変な加算 1 個（hoist 候補）。
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [t_op(3, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(3)))],
    @ssa.Yield([t_v(3)]),
  )
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(1), t_v(2))),
      t_op(1, @ssa.Loop([], child, [t_v(4)])),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let cfg = { ..t_only("licm"), enable_expr: true, }
  let r = simplify(f, cfg)
  let plan = plan_licm(f, true)
  assert_eq(t_applied(r, "licm"), plan.applied)
  for pair in plan.rejected {
    assert_eq(t_rejected(r, pair.0), pair.1)
  }
  let expr_plan = plan_expr(f, true, plan.hoisted_positions())
  assert_eq(t_applied(r, "expr"), expr_plan.applied)
  // licm と expr の両方が有効でも IR は不変。
  assert_eq(t_dump(r.func), t_dump(f))
}

///|
test "phase19 alias helpers: no-wrap boundary, disjoint intervals, constants and negative offsets" {
  let f = t_func(
    [],
    [],
    [
      @ssa.I32, // v0 const 1024
      @ssa.I32, // v1 const 2048
      @ssa.I32, // v2 const 0x7FFFFFE0
      @ssa.I32, // v3 const 0xFFFFFFFF (-1)
      @ssa.I32, // v4 const 1024 (distinct ValueId)
    ],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 2048, 1),
      p10_c_i32(2, 0x7FFFFFE0, 2),
      p10_c_i32(3, -1, 3),
      p10_c_i32(4, 1024, 4),
    ],
    @ssa.Yield([]),
  )
  let a = analyze_ranges(f)
  // 通常の定数アドレス。
  assert_true(phase10_addr_span_no_wrap(a, t_v(0), 0, 4))
  assert_true(phase10_addr_span_no_wrap(a, t_v(0), 0, 16))
  assert_false(phase10_addr_span_no_wrap(a, t_v(0), -4, 4))
  // 上限ちょうど 0x7FFFFFF0 は no-wrap、1 バイトでも超えたら false。
  assert_true(phase10_addr_span_no_wrap(a, t_v(2), 0, 16))
  assert_false(phase10_addr_span_no_wrap(a, t_v(2), 0, 17))
  assert_false(phase10_addr_span_no_wrap(a, t_v(2), 16, 16))
  // u32 wrap 反例: umax = 0xFFFFFFFF に offset を足すと 2^32 を超える。
  assert_false(phase10_addr_span_no_wrap(a, t_v(3), 0, 4))
  assert_false(phase10_addr_span_no_wrap(a, t_v(3), 4, 4))
  // 範囲外 ValueId は false。
  assert_false(phase10_addr_span_no_wrap(a, t_v(99), 0, 4))
  // 同じベース・非交差は disjoint。
  assert_true(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), 4, 4))
  assert_true(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), 8, 8))
  // 接する区間 [0,4) と [4,8) は非交差、1 バイトでも重なれば false。
  assert_true(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), 4, 4))
  assert_false(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), 3, 4))
  assert_false(phase10_mem_disjoint(a, t_v(0), 0, 8, t_v(0), 4, 4))
  // 同じ定数アドレスなら別 ValueId でも disjoint。
  assert_true(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(4), 4, 4))
  // 異なるベース（定数 1024 vs 2048）は disjoint とみなさない。
  assert_false(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(1), 4, 4))
  // no-wrap が証明できなければ、バイト区間が非交差でも false（wrap 反例）。
  assert_false(phase10_mem_disjoint(a, t_v(3), 0, 4, t_v(3), 8, 4))
  // 負オフセット（u32 で 2^31 以上）は disjoint とみなさない。
  assert_false(phase10_mem_disjoint(a, t_v(0), -4, 4, t_v(0), 0, 4))
  assert_false(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), -4, 4))
}

///|
test "phase19 load-fwd: same-base different-offset struct stores keep cache and forward" {
  let f = t_func(
    [],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 22, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 4), t_v(0), t_v(2))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
      t_op(6, @ssa.Load(@ssa.I32Load, p10_memarg(2, 4), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(3), t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("load-fwd"))
  assert_eq(t_applied(r, "load-fwd"), 2)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4])
  assert_eq(t_error_codes(r.func), "")
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1), t_v(2)])
    _ => abort("phase19 load-fwd: expected Yield")
  }
  // 非定数の同一ベース SSA 値でも、範囲事実が no-wrap を証明できれば同様。
  let g = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 255, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p10_c_i32(2, 42, 3),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(2), t_v(3))),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 8), t_v(2), t_v(3))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(2), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 1)
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(3)])
    _ => abort("phase19 load-fwd masked base: expected Yield")
  }
}

///|
test "phase19 load-fwd: disjoint store does not kill cached loads; load->load still forwards" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 4), t_v(0), t_v(1))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("load-fwd"))
  assert_eq(t_applied(r, "load-fwd"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 3])
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(2)])
    _ => abort("phase19 load-fwd load->load: expected Yield")
  }
  // 逆順: disjoint store の後の load は、その store の値へ転送される。
  let g = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 8), t_v(0), t_v(1))),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 8), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let rg = simplify(g, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 1)
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("phase19 load-fwd disjoint store: expected Yield")
  }
}

///|
test "phase19 store-elim: disjoint struct field stores stay pending and redundant field store is removed" {
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 22, 2),
      p10_c_i32(3, 33, 3),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 4), t_v(0), t_v(2))),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, p10_cfg_mem("store-elim", true, 1))
  // off4 の store は off0 の上書きで消されず pending のまま残る。off0 の
  // 先行 store だけが除去され、残った pos5・pos6 が最後に not-overwritten。
  assert_eq(t_applied(r, "store-elim"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 5, 6])
  assert_eq(t_rejected(r, "store-elim:not-overwritten"), 2)
  assert_eq(t_rejected(r, "store-elim:barrier"), 0)
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase19 store-elim: overlapping partial stores and ambiguous bases are flushed" {
  // 同一ベースの部分重なり [0,4) と [2,6): 先行 store は barrier で flush。
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 22, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 2), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let r = simplify(f, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(r, "store-elim"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4])
  assert_eq(t_rejected(r, "store-elim:barrier"), 1)
  assert_eq(t_rejected(r, "store-elim:not-overwritten"), 1)
  assert_eq(t_error_codes(r.func), "")
  // ベースが引数（範囲事実なし = ⊤）なら、offset が違っても no-wrap を
  // 証明できず disjoint 扱いしない。先行 load をガードにして store を
  // trap-safe にしても、別オフセットの store は pending を flush する。
  let g = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
      t_op(1, @ssa.Load(@ssa.I32Load, p10_memarg(2, 4), t_v(0), t_v(4))),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 4), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(3), t_v(4)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, t_only("store-elim"))
  assert_eq(t_applied(rg, "store-elim"), 0)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3])
  assert_eq(t_rejected(rg, "store-elim:barrier"), 1)
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase19 alias: boundary-wrap addresses are never treated as disjoint" {
  // base = i32.const -1 (0xFFFFFFFF)。offset 0 と 8 はバイト区間としては
  // 非交差だが、addr + offset + width が u32 を超えるため disjoint ではない。
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, -1, 0),
      p10_c_i32(1, 11, 1),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 8), t_v(0), t_v(1))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r = simplify(f, t_only("load-fwd"))
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  // store-elim でも同様: ガード load で store を trap-safe にしても、
  // wrap するベースの別オフセット store は pending を barrier で flush する。
  let g = t_func(
    [],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, -1, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 22, 2),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 8), t_v(0), t_v(4))),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 8), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(3), t_v(4)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, t_only("store-elim"))
  assert_eq(t_applied(rg, "store-elim"), 0)
  assert_eq(t_rejected(rg, "store-elim:barrier"), 1)
  assert_eq(t_error_codes(rg.func), "")
  // 境界ちょうど（0x7FFFFFF0）を跨ぐ offset でも同様に disjoint としない。
  let h = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0x7FFFFFE0, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 22, 2),
      p10_c_i32(3, 33, 3),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 16), t_v(0), t_v(2))),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  // mem_min 1 page でも base 0x7FFFFFE0 は 65536 を超えるため BCE 不可。
  // ガード load を足して store を trap-safe にする。
  let h_guarded = t_func(
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p10_c_i32(0, 0x7FFFFFE0, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 22, 2),
      p10_c_i32(3, 33, 3),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(4))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 16), t_v(0), t_v(5))),
      t_op(6, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(6))),
      t_op(7, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(8, @ssa.Store(@ssa.I32Store, p10_memarg(2, 16), t_v(0), t_v(2))),
      t_op(9, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(4), t_v(5), t_v(6)]),
  )
  // 0x7FFFFFE0 + 16 + 4 = 0x7FFFFFF4 > 0x7FFFFFF0 なので offset16 は no-wrap
  // 証明不可。offset0 は 0x7FFFFFE0+4 <= 0x7FFFFFF0 で証明可能だが、両方
  // 揃わないため disjoint にならず、offset0 の pending は flush される。
  assert_eq(t_error_codes(h_guarded), "")
  let rh = simplify(h_guarded, t_only("store-elim"))
  assert_eq(t_applied(rh, "store-elim"), 0)
  // offset16 の store は offset0 の pending を、offset0 の store は offset16 の
  // pending をそれぞれ barrier で flush する（どちらも disjoint 証明不可）。
  assert_eq(t_rejected(rh, "store-elim:barrier"), 2)
  assert_eq(t_error_codes(rh.func), "")
  // h は元の未使用変数警告を避けるための参照（妥当な IR であることだけ確認）。
  assert_eq(t_error_codes(h), "")
}

///|
test "phase19 load-fwd: call/grow/atomic/control boundaries still invalidate even with disjoint offsets" {
  // call 境界。
  let callf = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(3, @ssa.Call(0, 0, 0, [], [], [], [])),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 8), t_v(0), t_v(1))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rc = simplify(callf, t_only("load-fwd"))
  assert_eq(t_applied(rc, "load-fwd"), 0)
  assert_eq(t_dump(rc.func), t_dump(callf))
  // memory.grow 境界。
  let growf = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      p10_c_i32(2, 1, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.MemoryGrow(0, t_v(2), t_v(3))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let rg = simplify(growf, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 0)
  assert_eq(t_dump(rg.func), t_dump(growf))
  // atomic 境界。
  let atomf = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(3, @ssa.AtomicFence),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 8), t_v(0), t_v(1))),
      t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let ra = simplify(atomf, t_only("load-fwd"))
  assert_eq(t_applied(ra, "load-fwd"), 0)
  assert_eq(t_dump(ra.func), t_dump(atomf))
  // 制御境界（Block の内側へは store キャッシュを持ち込まない）。
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [t_op(5, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let blockf = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1024, 0),
      p10_c_i32(1, 11, 1),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Block([], child, [t_v(3)])),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(blockf), "")
  let rb = simplify(blockf, t_only("load-fwd"))
  assert_eq(t_applied(rb, "load-fwd"), 0)
  assert_eq(t_dump(rb.func), t_dump(blockf))
}
