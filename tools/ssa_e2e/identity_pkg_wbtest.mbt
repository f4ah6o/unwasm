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
