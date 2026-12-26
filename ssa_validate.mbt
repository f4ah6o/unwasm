///|
/// 制御構造の入れ子の深さを反復走査で検査する。
/// `decode` を通らずに組み立てられた `WasmModule` も `transpile_with_ssa`
/// 経由で同じ上限を受けるようにするための入口チェック。再帰を使わない。
fn ssa_validate_control_nesting(
  m : WasmModule,
  max_depth~ : Int32 = MAX_CONTROL_NESTING_DEPTH,
) -> Unit raise TranspileError {
  let stack : Array[(Array[Instr], Int32)] = []
  for def_idx = 0; def_idx < m.codes.length(); def_idx = def_idx + 1 {
    stack.push((m.codes[def_idx].body, 0))
  }
  while stack.length() > 0 {
    let (instrs, depth) = stack.pop().unwrap()
    if depth > max_depth {
      raise TranspileError(
        "invalid wasm: control nesting depth exceeds \{max_depth} (function body)",
      )
    }
    for instr in instrs {
      match instr {
        Block(_, body) | Loop(_, body) => stack.push((body, depth + 1))
        If(_, then_b, else_b) => {
          stack.push((then_b, depth + 1))
          stack.push((else_b, depth + 1))
        }
        LegacyTry(_, body, catches, _) => {
          stack.push((body, depth + 1))
          for c in catches {
            stack.push((c.body, depth + 1))
          }
        }
        _ => ()
      }
    }
  }
}

///|
/// Phase 7-validation: SSA 経路のモジュール事前検証。
///
/// DCE・emission の前に全定義関数（到達不能・DCE 対象を含む）を検証する。
/// 対象は次の 3 つ:
/// (1) alignment 検査: 全関数の全 Load/Store/LoadLane/StoreLane で
///     `MemArg.align` が自然 alignment（アクセス幅 1/2/4/8/16 バイト →
///     指数 0/1/2/3/4）以下であること、および atomic 67 命令で自然
///     alignment に一致すること。SSA 適格性に関係なく全関数を走査する。
/// (2) SSA 適格な関数: Builder で検証構築し、型不一致・スタック不足・構造不正・
///     関数末の余分スタックを BuildError として検出する（`build_ssa_func` と同じ
///     構築経路だが、簡約・統計・emission は行わない）。
/// (3) 不適格な関数: SSA 構築できないため、既存挙動を保ちつつ最小限の不正を
///     検出する。`global-immutable-set:` は既存の明示エラー、その他は
///     `strict SSA:` エラー（関数索引の順序を維持）で拒否する。
///
/// エラー文言は `invalid wasm: <理由> (function #<fidx>)`。fidx は import 込みの
/// wasm 関数索引。既存テストが `SSA build failed` / `E_SSA_BUILD_*` を参照して
/// いるため、Builder 由来は `SSA build failed: <BuildError>` を含める。
fn ssa_validate_module(
  m : WasmModule,
  plan : ModulePlan,
) -> Unit raise TranspileError {
  for def_idx = 0; def_idx < m.codes.length(); def_idx = def_idx + 1 {
    let fidx = plan.num_imported_funcs + def_idx
    let fb = m.codes[def_idx]
    // (1) alignment と legacy EH 構造・索引は適格性・到達性に関係なく全定義関数で検査する。
    ssa_validate_alignment(fb.body, fidx)
    ssa_validate_eh(m, fb.body, [], fidx)
    let fp = plan.funcs[fidx]
    let ft = plan.canonical_sigs[fp.sig_id]
    match ssa_eligibility_reason(m, plan, ft, fb, fp.chunk_id < 0) {
      // (2) SSA 適格: Builder で検証構築する。Builder は終端命令以降を走査しない
      // ため、到達不能コード側の unknown local も static スキャンで検査する。
      None => {
        ssa_validate_eligible_func(m, plan, ft, fb, fidx)
        let num_locals = ft.params.length() + fb.locals.length()
        ssa_validate_local_indices(fb.body, num_locals, fidx)
      }
      // (3) SSA 不適格: SSA 構築できないため、最小限の不正検出のみ行う。
      Some(reason) =>
        if reason.has_prefix("global-immutable-set:") {
          // 既存の emit_function と同じ明示エラー（strict / 非 strict 共通）。
          raise TranspileError(
            "invalid wasm: global.set to immutable global (\{reason}, " +
            "function #\{fidx})",
          )
        } else {
          // strict は従来どおり適格性エラーで拒否する（A100/A103/B04 の文言維持）。
          raise TranspileError(
            "strict SSA: function #\{fidx} is not eligible: \{reason}",
          )
        }
    }
  }
}

///|
/// SSA 適格な関数を Builder で検証構築する。
/// 型・スタック・構造の不整合は Builder の BuildError として表面化し、
/// `invalid wasm: SSA build failed: ... (function #N)` に写す。
/// `b.finish()` は可変 local の初期化・終端欠落も検査する。
/// 構築した Func は simplify/verify/emission には使わない（emission 側で
/// 改めて構築・検証される）。
fn ssa_validate_eligible_func(
  m : WasmModule,
  plan : ModulePlan,
  ft : FuncType,
  fb : FuncBody,
  fidx : Int32,
) -> Unit raise TranspileError {
  let remaining = try {
    let params : Array[@ssa.SType] = []
    for p in ft.params {
      params.push(ssa_type(p))
    }
    let results : Array[@ssa.SType] = []
    for r in ft.results {
      results.push(ssa_type(r))
    }
    let locals : Array[@ssa.SType] = []
    for l in fb.locals {
      locals.push(ssa_type(l))
    }
    let mutable_locals = ssa_mutable_locals(fb.body)
    let b = @ssa.Builder::new_with_mutable_locals(
      params, results, locals, mutable_locals,
    )
    // 統計は出力に使わないため検証用に捨てる。
    let stats = SsaBuildStats::new(emit_dump=false)
    ssa_build_instrs(m, plan, b, fb.body, stats, preserve_try=true)
    let mut remaining = 0
    if !b.is_terminated() {
      // 関数本体の暗黙 end。`fallthrough` は結果値を pop して残余スタックを
      // 無視するため、pop 後に残った値の個数を数える。Wasm の関数末 `end` は
      // 結果型列とスタックの厳密一致を要求する（`return` の残余破棄とは
      // 異なる）。既存の Builder API（内部テストが残余を許す用途で使う）は
      // 変えず、検証層だけで厳密検査する。
      b.fallthrough()
      remaining = b.stack.length()
    }
    let _ = b.finish()
    remaining
  } catch {
    e =>
      raise TranspileError(
        "invalid wasm: SSA build failed: \{e} (function #\{fidx})",
      )
  }
  if remaining > 0 {
    let expected = ft.results.length()
    let found = expected + remaining
    raise TranspileError(
      "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: " +
      "type mismatch: values remaining on stack at end of function " +
      "(expected \{expected} result(s), found \{found}) (function #\{fidx})",
    )
  }
}

///|
/// アクセス幅（バイト数）から自然 alignment の指数（log2）を返す。
/// Load/Store/LoadLane/StoreLane の全種別は `width()` が 1/2/4/8/16 のいずれかを
/// 返すため、この対応表で全 variant を網羅できる（atomic は
/// `ssa_check_atomic_memarg_align` が自然 alignment への一致を検査する）。
fn ssa_natural_align_exp(width : Int32) -> Int32 {
  match width {
    1 => 0
    2 => 1
    4 => 2
    8 => 3
    16 => 4
    _ =>
      abort(
        "internal error: unsupported memory access width \{width} in validation",
      )
  }
}

///|
/// 1 つの memarg の alignment を自然 alignment と比較する。
/// decoder は memarg の align を u32 LEB のビットのまま Int32 に保持するため、
/// 負値は 2^31 以上の指数として超過扱いにする。
fn ssa_check_memarg_align(
  mnemonic : String,
  ma : @ssa.MemArg,
  width : Int32,
  fidx : Int32,
) -> Unit raise TranspileError {
  let natural = ssa_natural_align_exp(width)
  if ma.align < 0 || ma.align > natural {
    let shown = if ma.align < 0 {
      ma.align.reinterpret_as_uint().to_string()
    } else {
      ma.align.to_string()
    }
    raise TranspileError(
      "invalid wasm: alignment must not be larger than natural alignment: " +
      "\{mnemonic} align=\{shown} (natural max \{natural}) (function #\{fidx})",
    )
  }
}

///|
/// Phase 8: atomic 命令の memarg alignment 検査。threads 仕様は atomic 命令の
/// align 指数が自然 alignment に **一致** することを要求する（非 atomic の
/// 「自然 alignment 以下」とは異なる。`2^align = access width`）。
/// 不正 Wasm は `invalid wasm: ...` の明示エラーにする。
fn ssa_check_atomic_memarg_align(
  mnemonic : String,
  ma : @ssa.MemArg,
  natural : Int32,
  fidx : Int32,
) -> Unit raise TranspileError {
  if ma.align != natural {
    let shown = if ma.align < 0 {
      ma.align.reinterpret_as_uint().to_string()
    } else {
      ma.align.to_string()
    }
    raise TranspileError(
      "invalid wasm: atomic alignment must equal natural alignment: " +
      "\{mnemonic} align=\{shown} (natural \{natural}) (function #\{fidx})",
    )
  }
}

///|
/// 命令列（block/loop/if/try を反復走査）の全 load/store/lane/atomic 命令の alignment を検査する。
/// 到達不能コード・入れ子ブロックもすべて走査する。
fn ssa_validate_alignment(
  instrs : Array[Instr],
  fidx : Int32,
) -> Unit raise TranspileError {
  let stack : Array[(Array[Instr], Int32)] = [(instrs, 0)]
  while stack.length() > 0 {
    let top = stack.length() - 1
    let (cur, idx) = stack[top]
    if idx >= cur.length() {
      let _ = stack.pop()
      continue
    }
    stack[top] = (cur, idx + 1)
    let instr = cur[idx]
    match instr {
      Block(_, body) | Loop(_, body) => stack.push((body, 0))
      If(_, then_b, else_b) => {
        stack.push((else_b, 0))
        stack.push((then_b, 0))
      }
      LegacyTry(_, body, catches, _) => {
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          stack.push((catches[i].body, 0))
        }
        stack.push((body, 0))
      }
      _ =>
        match SsaLeaf::of(instr) {
          Some(Load(kind, ma)) =>
            ssa_check_memarg_align(
              instr_mnemonic(instr),
              ma,
              kind.width(),
              fidx,
            )
          Some(Store(kind, ma)) =>
            ssa_check_memarg_align(
              instr_mnemonic(instr),
              ma,
              kind.width(),
              fidx,
            )
          Some(LoadLane(kind, ma, _)) =>
            ssa_check_memarg_align(
              instr_mnemonic(instr),
              ma,
              kind.width(),
              fidx,
            )
          Some(StoreLane(kind, ma, _)) =>
            ssa_check_memarg_align(
              instr_mnemonic(instr),
              ma,
              kind.width(),
              fidx,
            )
          // Phase 8: atomic 67 命令。自然 alignment への一致を要求する。
          Some(AtomicLoad(shape, ma)) =>
            ssa_check_atomic_memarg_align(
              instr_mnemonic(instr),
              ma,
              shape.align_exp(),
              fidx,
            )
          Some(AtomicStore(shape, ma)) =>
            ssa_check_atomic_memarg_align(
              instr_mnemonic(instr),
              ma,
              shape.align_exp(),
              fidx,
            )
          Some(AtomicRmw(_, shape, ma)) =>
            ssa_check_atomic_memarg_align(
              instr_mnemonic(instr),
              ma,
              shape.align_exp(),
              fidx,
            )
          Some(AtomicCmpxchg(shape, ma)) =>
            ssa_check_atomic_memarg_align(
              instr_mnemonic(instr),
              ma,
              shape.align_exp(),
              fidx,
            )
          Some(AtomicWait(kind, ma)) =>
            ssa_check_atomic_memarg_align(
              instr_mnemonic(instr),
              ma,
              kind.align_exp(),
              fidx,
            )
          Some(AtomicNotify(ma)) =>
            ssa_check_atomic_memarg_align(instr_mnemonic(instr), ma, 2, fidx)
          _ => ()
        }
    }
  }
}

///|
/// 不適格関数向けの local 索引検査（unknown local）。SSA Builder は適格な
/// 関数でしか走らせられないため、不適格関数の `local.get`/`local.set`/
/// `local.tee` の範囲だけを静的に反復検査する。
fn ssa_validate_local_indices(
  instrs : Array[Instr],
  num_locals : Int32,
  fidx : Int32,
) -> Unit raise TranspileError {
  let stack : Array[(Array[Instr], Int32)] = [(instrs, 0)]
  while stack.length() > 0 {
    let top = stack.length() - 1
    let (cur, idx) = stack[top]
    if idx >= cur.length() {
      let _ = stack.pop()
      continue
    }
    stack[top] = (cur, idx + 1)
    match cur[idx] {
      Block(_, body) | Loop(_, body) => stack.push((body, 0))
      If(_, then_b, else_b) => {
        stack.push((else_b, 0))
        stack.push((then_b, 0))
      }
      LegacyTry(_, body, catches, _) => {
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          stack.push((catches[i].body, 0))
        }
        stack.push((body, 0))
      }
      LocalGet(idx) | LocalSet(idx) | LocalTee(idx) =>
        if idx < 0 || idx >= num_locals {
          raise TranspileError(
            "invalid wasm: unknown local \{idx} (locals = \{num_locals}) " +
            "(function #\{fidx})",
          )
        }
      _ => ()
    }
  }
}

///|
priv enum EhFrameKind {
  EhOther
  EhTryBody
  EhCatch
}

///|
priv enum EhWorkItem {
  EhSeq(Array[Instr], Int32)
  EhPopFrame
  EhSwitchToCatch
  EhCheckTag(Int32)
}

///|
/// 到達不能コードを含む全命令列の legacy EH 構造・索引を静的に反復検査する。
/// Builder は終端命令以降を走査しないため、到達不能領域に現れる
/// `throw` の tag 範囲、`rethrow` の catch 深さ、`try ... delegate` の深さ・
/// `catch` の tag 範囲・ブロック型をここで網羅的に検証する。
fn ssa_validate_eh(
  m : WasmModule,
  instrs : Array[Instr],
  eh_frames : Array[EhFrameKind],
  fidx : Int32,
) -> Unit raise TranspileError {
  let work : Array[EhWorkItem] = [EhSeq(instrs, 0)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      EhPopFrame => {
        let _ = work.pop()
        let _ = eh_frames.pop()
      }
      EhSwitchToCatch => {
        let _ = work.pop()
        eh_frames[eh_frames.length() - 1] = EhCatch
      }
      EhCheckTag(tag) => {
        let _ = work.pop()
        if tag < 0 || tag >= m.tags.length() {
          raise TranspileError(
            "invalid wasm: unknown tag \{tag} in catch (tags = \{m.tags.length()}) (function #\{fidx})",
          )
        }
      }
      EhSeq(cur, idx) => {
        if idx >= cur.length() {
          let _ = work.pop()
          continue
        }
        work[top] = EhSeq(cur, idx + 1)
        match cur[idx] {
          Block(_, body) | Loop(_, body) => {
            eh_frames.push(EhOther)
            work.push(EhPopFrame)
            work.push(EhSeq(body, 0))
          }
          If(_, then_b, else_b) => {
            eh_frames.push(EhOther)
            work.push(EhPopFrame)
            work.push(EhSeq(else_b, 0))
            work.push(EhSeq(then_b, 0))
          }
          LegacyTry(bt, body, catches, delegate) => {
            match ssa_blocktype_shape(m, bt) {
              Err(key) =>
                raise TranspileError(
                  "invalid wasm: invalid try block type: \{key} (function #\{fidx})",
                )
              Ok(_) => ()
            }
            match delegate {
              Some(depth) => {
                if !catches.is_empty() {
                  raise TranspileError(
                    "invalid wasm: legacy try cannot have both catch and delegate (function #\{fidx})",
                  )
                }
                if depth < 0 || depth > eh_frames.length() {
                  raise TranspileError(
                    "invalid wasm: invalid legacy delegate depth \{depth} (enclosing blocks = \{eh_frames.length()}) (function #\{fidx})",
                  )
                }
              }
              None => ()
            }
            eh_frames.push(EhTryBody)
            work.push(EhPopFrame)
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              work.push(EhSeq(catches[i].body, 0))
              match catches[i].tag {
                Some(tag) => work.push(EhCheckTag(tag))
                None => ()
              }
            }
            work.push(EhSwitchToCatch)
            work.push(EhSeq(body, 0))
          }
          Throw(tag) =>
            if tag < 0 || tag >= m.tags.length() {
              raise TranspileError(
                "invalid wasm: unknown tag \{tag} in throw (tags = \{m.tags.length()}) (function #\{fidx})",
              )
            }
          Rethrow(depth) => {
            let n = eh_frames.length()
            if depth < 0 || depth >= n {
              raise TranspileError(
                "invalid wasm: rethrow depth \{depth} out of range (enclosing blocks = \{n}) (function #\{fidx})",
              )
            }
            match eh_frames[n - 1 - depth] {
              EhCatch => ()
              EhOther | EhTryBody =>
                raise TranspileError(
                  "invalid wasm: rethrow depth \{depth} does not target an active catch block (function #\{fidx})",
                )
            }
          }
          _ => ()
        }
      }
    }
  }
}
