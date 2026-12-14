///|
/// S2 P1 回帰（レビュー指摘の再現）: v128 を param/return にだけ使う identity を
/// SSA で生成し、生成パッケージで `moon check --deny-warn` が exit 0 になることを
/// 固定する。
///
/// chunk が必要とする `@simd` 式を出さない場合は `moon.pkg` に `@simd` import を
/// 付けない。付けると `unused_package`（Unused package alias 'simd'）で
/// `--deny-warn` が exit 1 になる（P1 の再現条件）。
///
/// このパッケージは native 専用（moon check の子プロセス起動が必要）なので、
/// `moon test --target all` ではこのパッケージ自体が native のみで実行される。

///|
fn s2_p1_find_file(files : Array[@w2m.GeneratedFile], path : String) -> String {
  for f in files {
    if f.path == path {
      return f.content
    }
  }
  abort("missing generated file: \{path}")
}

///|
/// 生成パッケージを一時ディレクトリへ書き、`moon check --deny-warn` の exit
/// code を返す。失敗時は子プロセスの出力をテストメッセージへ含める。
fn s2_p1_check_generated(out : @w2m.TranspileOutput) -> Unit {
  let raw = @sys.get_env_or(
    "W2M_SSA_E2E_IDENTITY_WORK", ".local/ssa_e2e_identity_check",
  )
  let work = @sys.abs_path(raw)
  let _ = @sys.remove_dir_all(work)
  if @sys.mkdir_p(work) != 0 {
    abort("failed to create work dir: \{work}")
  }
  match e2e_write_package(work, out) {
    Ok(_) => ()
    Err(e) => abort("write generated package failed: \{e}")
  }
  let moon_candidate = @common.path_join(@sys.moon_home(), "bin/moon")
  let moon_bin = if @sys.is_file(moon_candidate) {
    moon_candidate
  } else {
    "moon"
  }
  let res = @sys.run_cmd([moon_bin, "check", "--deny-warn"], work)
  if res.code != 0 {
    abort(
      "generated package must pass `moon check --deny-warn` (rc=\{res.code})\n" +
      "stdout:\{@common.tail_string(res.stdout, 2000)}\n" +
      "stderr:\{@common.tail_string(res.stderr, 2000)}",
    )
  }
  let _ = @sys.remove_dir_all(work)
}

///|
/// P1: `(v128) -> (v128)` identity（`local.get 0` のみ、@simd 式なし）。
/// chunk pkg に @simd import が付かず、生成パッケージが deny-warn で通る。
test "S2 P1: generated v128 identity package passes moon check --deny-warn" {
  let bytes = e2e_module([0x7B], [0x7B], [0], [0x20, 0])
  let m = @w2m.decode(bytes) catch { e => abort("decode failed: \{e}") }
  let out = @w2m.transpile_with_ssa(
    m,
    @w2m.TranspileConfig::default("ssa_s2_identity"),
    { mode: @w2m.SsaOn, strict: true, simplify: [], },
  ) catch {
    e => abort("transpile failed: \{e}")
  }
  let funcs = s2_p1_find_file(out.files, "chunk_000/funcs.mbt")
  let pkg = s2_p1_find_file(out.files, "chunk_000/moon.pkg")
  // 前提: identity は @simd 式を出さない（ここが崩れたらテストの意味が変わる）。
  assert_true(!funcs.contains("@simd."))
  assert_true(!pkg.contains("@simd"))
  s2_p1_check_generated(out)
}

///|
/// P1 対照: v128 local のゼロ初期化（`@simd.i32x4_const`）を出す chunk は
/// `@simd` import を持ち、生成パッケージが deny-warn で通る（import を落とし
/// すぎていないことの確認）。
test "S2 P1: generated v128 local package passes moon check --deny-warn" {
  let bytes = e2e_module([0x7B], [0x7F], [1, 1, 0x7B], [
    0x20, 0, 0x21, 1, 0x20, 1, 0xFD, 0x1B, 0x02,
  ])
  let m = @w2m.decode(bytes) catch { e => abort("decode failed: \{e}") }
  let out = @w2m.transpile_with_ssa(
    m,
    @w2m.TranspileConfig::default("ssa_s2_local"),
    { mode: @w2m.SsaOn, strict: true, simplify: [], },
  ) catch {
    e => abort("transpile failed: \{e}")
  }
  let funcs = s2_p1_find_file(out.files, "chunk_000/funcs.mbt")
  let pkg = s2_p1_find_file(out.files, "chunk_000/moon.pkg")
  assert_true(funcs.contains("@simd.i32x4_const(0x00000000"))
  assert_true(pkg.contains("\"moonbitlang/core/simd\" @simd"))
  s2_p1_check_generated(out)
}

///|
/// P1 追加境界: v128 の可変 param だけを使う関数（`local.get`/`local.set` のみで
/// SIMD 演算なし）。param の可変化は `let mut l_0 : V128 = p_0` で @simd 式を
/// 出さないため、chunk pkg に @simd import を付けず deny-warn で通る。
test "S2 P1: generated v128 mutable-param package passes moon check --deny-warn" {
  // local.get 0; local.set 0; local.get 0
  let bytes = e2e_module([0x7B], [0x7B], [0], [0x20, 0, 0x21, 0, 0x20, 0])
  let m = @w2m.decode(bytes) catch { e => abort("decode failed: \{e}") }
  let out = @w2m.transpile_with_ssa(
    m,
    @w2m.TranspileConfig::default("ssa_s2_mut_param"),
    { mode: @w2m.SsaOn, strict: true, simplify: [], },
  ) catch {
    e => abort("transpile failed: \{e}")
  }
  let funcs = s2_p1_find_file(out.files, "chunk_000/funcs.mbt")
  let pkg = s2_p1_find_file(out.files, "chunk_000/moon.pkg")
  assert_true(!funcs.contains("@simd."))
  assert_true(!pkg.contains("@simd"))
  s2_p1_check_generated(out)
}

///|
/// R7 回帰: lower の DCE で消える dead SIMD（`v128.const; drop`）には
/// `@simd` import を付けない。builder 統計は v128.const を数えるが、生成される
/// funcs には `@simd.` が残らないため、生成パッケージが deny-warn で通る。
test "S2 R7: dead v128.const drop emits no @simd import (deny-warn)" {
  // v128.const A; drop; i32.const 0
  let bytes = e2e_module([], [0x7F], [0], [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0x1A, 0x41, 0x00,
  ])
  let m = @w2m.decode(bytes) catch { e => abort("decode failed: \{e}") }
  let out = @w2m.transpile_with_ssa(
    m,
    @w2m.TranspileConfig::default("ssa_r7_dead_const"),
    { mode: @w2m.SsaOn, strict: true, simplify: [], },
  ) catch {
    e => abort("transpile failed: \{e}")
  }
  let funcs = s2_p1_find_file(out.files, "chunk_000/funcs.mbt")
  let pkg = s2_p1_find_file(out.files, "chunk_000/moon.pkg")
  // DCE 後は i32 の式だけが残る。
  assert_true(funcs.contains("return"))
  assert_true(!funcs.contains("@simd."))
  assert_true(!pkg.contains("@simd"))
  s2_p1_check_generated(out)
}

///|
/// R7 回帰: `v128.const` ×2 + `v128.xor; drop`（lower の DCE で全 SIMD 式が消える）
/// も `@simd` import を付けず、生成パッケージが deny-warn で通る。
test "S2 R7: dead v128.xor drop emits no @simd import (deny-warn)" {
  // v128.const A; v128.const B; v128.xor; drop; i32.const 0
  let bytes = e2e_module([], [0x7F], [0], [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0xFD, 0x51, 0x1A,
    0x41, 0x00,
  ])
  let m = @w2m.decode(bytes) catch { e => abort("decode failed: \{e}") }
  let out = @w2m.transpile_with_ssa(
    m,
    @w2m.TranspileConfig::default("ssa_r7_dead_xor"),
    { mode: @w2m.SsaOn, strict: true, simplify: [], },
  ) catch {
    e => abort("transpile failed: \{e}")
  }
  let funcs = s2_p1_find_file(out.files, "chunk_000/funcs.mbt")
  let pkg = s2_p1_find_file(out.files, "chunk_000/moon.pkg")
  assert_true(funcs.contains("return"))
  assert_true(!funcs.contains("@simd."))
  assert_true(!pkg.contains("@simd"))
  s2_p1_check_generated(out)
}

///|
/// R7 P1 用: SIMD を含まないモジュールに custom "name" section の関数名
/// `@simd.fake` を付けた Wasm を作る（生成コードの
/// `// wasm func #0: @simd.fake` コメント行だけが `@simd.` を含む）。
fn s2_p1_module_with_func_name(name : String) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60, 0, 1, 0x7F]
  let func_sec : Array[Int32] = [1, 0]
  let exp_sec : Array[Int32] = [1, 1, 0x66, 0, 0]
  let body : Array[Int32] = [0, 0x41, 0x00, 0x0B]
  let code_sec : Array[Int32] = [1]
  code_sec.append(e2e_uleb(body.length()))
  code_sec.append(body)
  // custom section "name" → subsection 1（function names）: count 1, idx 0, name
  let names : Array[Int32] = [1, 0, name.length()]
  for ch in name {
    names.push(ch.to_int())
  }
  let subsection : Array[Int32] = [1] // function names subsection
  subsection.append(e2e_uleb(names.length()))
  subsection.append(names)
  let custom : Array[Int32] = [4, 0x6E, 0x61, 0x6D, 0x65] // "name"
  custom.append(subsection)
  e2e_sections([
    (1, type_sec),
    (3, func_sec),
    (7, exp_sec),
    (10, code_sec),
    (0, custom),
  ])
}

///|
/// R7 P1 回帰: custom name section の関数名 `@simd.fake` は生成コードの行頭
/// コメント（`// wasm func #0: @simd.fake`）にだけ現れ、SIMD 式ではない。
/// コメント行を除いて判定するため、chunk pkg に `@simd` import を付けず、
/// 生成パッケージが deny-warn で通る。
test "S2 R7: custom function name @simd.fake needs no @simd import (deny-warn)" {
  let bytes = s2_p1_module_with_func_name("@simd.fake")
  let m = @w2m.decode(bytes) catch { e => abort("decode failed: \{e}") }
  let out = @w2m.transpile_with_ssa(
    m,
    @w2m.TranspileConfig::default("ssa_r7_fake_name"),
    { mode: @w2m.SsaOn, strict: true, simplify: [], },
  ) catch {
    e => abort("transpile failed: \{e}")
  }
  let funcs = s2_p1_find_file(out.files, "chunk_000/funcs.mbt")
  let pkg = s2_p1_find_file(out.files, "chunk_000/moon.pkg")
  // 罠が機能していること: コメント行には @simd.fake が現れる。
  assert_true(funcs.contains("// wasm func #0: @simd.fake"))
  // 本文に @simd 式は無いので import しない。
  assert_true(!pkg.contains("@simd"))
  s2_p1_check_generated(out)
}
