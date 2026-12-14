///|
/// 生成パッケージの書き出し・runner パッケージ生成・native release ビルド・実行。
///
/// fixtures §7.1.2-7.1.6 の実行契約:
/// 1 fixture 1 生成パッケージ・native のみ・1 回実行。runner は生成された
/// boot API（`@boot.Module::new()` + export 名呼び出し）を使う。
/// ビルドは生成ディレクトリ内の `moon build --target native --release runner`。

///|
fn e2e_format_reasons(list : Array[(String, Int32)]) -> String {
  let parts : Array[String] = []
  for pair in list {
    let (k, v) = pair
    parts.push(k + "=" + v.to_string())
  }
  @common.join_strings(parts, ",")
}

///|
fn e2e_sanitize(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch.is_ascii_digit() || ch.is_ascii_lowercase() {
      sb.write_char(ch)
    } else if ch.is_ascii_uppercase() {
      sb.write_char(ch.to_ascii_lowercase())
    } else {
      sb.write_char('_')
    }
  }
  sb.to_string()
}

///|
/// export "f" の関数型から runner の結果整形方法を決める。
/// e2e は 0/1 値結果のみ（fixtures §7.2 補足）。
fn e2e_detect_result_kind(bytes : Bytes) -> Result[String, String] {
  e2e_detect_result_kind_for(bytes, "f")
}

///|
/// 指定した export 名の関数型から結果整形方法を決める。E42 のように
/// runner の export（v128 戻り "f"）と Node オラクルの export（i32 戻り "g"）が
/// 異なる場合は、それぞれの戻り型を個別に解決する（Phase 6 の float 追加で
/// f32/f64 も対象）。
fn e2e_detect_result_kind_for(
  bytes : Bytes,
  export_name : String,
) -> Result[String, String] {
  let m = @w2m.decode(bytes) catch { e => return Err("decode failed: \{e}") }
  let mut num_import_funcs = 0
  let import_type_indices : Array[Int32] = []
  for imp in m.imports {
    match imp.desc {
      Func(tidx) => {
        num_import_funcs += 1
        import_type_indices.push(tidx)
      }
      _ => ()
    }
  }
  let mut exported : Int32? = None
  for exp in m.exports {
    if exp.name == export_name && exp.kind == Func {
      exported = Some(exp.index)
    }
  }
  let idx = match exported {
    Some(i) => i
    None => return Err("export '\{export_name}' not found in wasm module")
  }
  let tidx = if idx < num_import_funcs {
    if idx < import_type_indices.length() {
      import_type_indices[idx.to_int()]
    } else {
      return Err("import function type index out of range")
    }
  } else {
    let def_idx = idx - num_import_funcs
    if def_idx < 0 || def_idx >= m.func_type_indices.length() {
      return Err("function type index out of range")
    }
    m.func_type_indices[def_idx.to_int()]
  }
  if tidx < 0 || tidx >= m.types.length() {
    return Err("type index out of range")
  }
  let ft = m.types[tidx.to_int()]
  match ft.results.length() {
    0 => Ok("void")
    1 =>
      if ft.results[0] == I32 {
        Ok("i32")
      } else if ft.results[0] == I64 {
        Ok("i64")
      } else if ft.results[0] == F32 {
        // Phase 6: f32/f64 戻りはビット（IEEE 754）で表示し、非 NaN はビット一致・
        // NaN は `nan:f32`/`nan:f64` 種別で比較する（plan §10）。
        Ok("f32")
      } else if ft.results[0] == F64 {
        Ok("f64")
      } else if ft.results[0] == V128 {
        // S2: v128 戻りは runner が i32x4 lane 3 を取り出して i32 として表示する
        // （E42 の契約。JS engine は v128 を境界で受け渡せないため、Node オラクルは
        // 同じ演算を行う i32 戻り関数を別 export で実行する）。
        Ok("v128")
      } else {
        Err("ssa_e2e supports only i32/i64/f32/f64/v128 results")
      }
    _ => Err("ssa_e2e does not support multi-value results")
  }
}

///|
fn e2e_h32_src() -> String {
  "fn h32(v : Int) -> String {\n" +
  "  let u = v.reinterpret_as_uint()\n" +
  "  let hex = \"0123456789abcdef\"\n" +
  "  let sb = StringBuilder()\n" +
  "  sb.write_string(\"i32:0x\")\n" +
  "  for shift = 28; shift >= 0; shift = shift - 4 {\n" +
  "    let nib = ((u >> shift) & 0xFU).reinterpret_as_int()\n" +
  "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
  "  }\n" +
  "  sb.to_string()\n" +
  "}\n"
}

///|
fn e2e_h64_src() -> String {
  "fn h64(v : Int64) -> String {\n" +
  "  let u = v.reinterpret_as_uint64()\n" +
  "  let hex = \"0123456789abcdef\"\n" +
  "  let sb = StringBuilder()\n" +
  "  sb.write_string(\"i64:0x\")\n" +
  "  for shift = 60; shift >= 0; shift = shift - 4 {\n" +
  "    let nib = ((u >> shift) & 0xFUL).to_int()\n" +
  "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
  "  }\n" +
  "  sb.to_string()\n" +
  "}\n"
}

///|
/// Phase 6: f32 の結果を IEEE 754 のビットで表示する（`f32:0x%08x`）。
/// NaN は payload 非決定のため種別 `nan:f32` に正規化する（plan §10）。
fn e2e_hf32_src() -> String {
  "fn hf32(v : Float) -> String {\n" +
  "  if v.is_nan() {\n" +
  "    return \"nan:f32\"\n" +
  "  }\n" +
  "  let u = v.reinterpret_as_int().reinterpret_as_uint()\n" +
  "  let hex = \"0123456789abcdef\"\n" +
  "  let sb = StringBuilder()\n" +
  "  sb.write_string(\"f32:0x\")\n" +
  "  for shift = 28; shift >= 0; shift = shift - 4 {\n" +
  "    let nib = ((u >> shift) & 0xFU).reinterpret_as_int()\n" +
  "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
  "  }\n" +
  "  sb.to_string()\n" +
  "}\n"
}

///|
/// Phase 6: f64 の結果を IEEE 754 のビットで表示する（`f64:0x%016x`）。
fn e2e_hf64_src() -> String {
  "fn hf64(v : Double) -> String {\n" +
  "  if v.is_nan() {\n" +
  "    return \"nan:f64\"\n" +
  "  }\n" +
  "  let u = v.reinterpret_as_int64().reinterpret_as_uint64()\n" +
  "  let hex = \"0123456789abcdef\"\n" +
  "  let sb = StringBuilder()\n" +
  "  sb.write_string(\"f64:0x\")\n" +
  "  for shift = 60; shift >= 0; shift = shift - 4 {\n" +
  "    let nib = ((u >> shift) & 0xFUL).to_int()\n" +
  "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
  "  }\n" +
  "  sb.to_string()\n" +
  "}\n"
}

///|
/// runner の main。fixtures §7.1.4 の正規化（`OK:i32:0x..` / `OK:void`）で 1 行出力。
fn e2e_runner_source(kind : String, arg_exprs : Array[String]) -> String {
  let call_args = @common.join_strings(arg_exprs, ", ")
  let helpers = if kind == "i32" {
    e2e_h32_src()
  } else if kind == "i64" {
    e2e_h64_src()
  } else if kind == "f32" {
    e2e_hf32_src()
  } else if kind == "f64" {
    e2e_hf64_src()
  } else if kind == "v128" {
    e2e_h32_src()
  } else {
    ""
  }
  let body = if kind == "i32" {
    "  let m = @boot.Module::new()\n" +
    "  println(\"OK:\" + h32(m.f(" +
    call_args +
    ")))\n"
  } else if kind == "i64" {
    "  let m = @boot.Module::new()\n" +
    "  println(\"OK:\" + h64(m.f(" +
    call_args +
    ")))\n"
  } else if kind == "f32" {
    "  let m = @boot.Module::new()\n" +
    "  println(\"OK:\" + hf32(m.f(" +
    call_args +
    ")))\n"
  } else if kind == "f64" {
    "  let m = @boot.Module::new()\n" +
    "  println(\"OK:\" + hf64(m.f(" +
    call_args +
    ")))\n"
  } else if kind == "v128" {
    // S2 E42: v128 引数を @simd.i32x4_const で構築して渡し、返り値 v128 の
    // lane 3 を i32 として表示する（runner が呼び出し元）。
    "  let m = @boot.Module::new()\n" +
    "  let r = m.f(" +
    call_args +
    ")\n" +
    "  println(\"OK:\" + h32(@simd.i32x4_extract_lane(r, 3).reinterpret_as_int()))\n"
  } else {
    "  let m = @boot.Module::new()\n" + "  m.f()\n" + "  println(\"OK:void\")\n"
  }
  helpers + "fn main {\n" + body + "}\n"
}

///|
/// 複数の引数ベクタを 1 つの runner で順に実行するソースを生成する。
/// Phase 5 の簡約 ON/OFF 3 者比較で、境界入力ごとに生成パッケージを
/// 再ビルドしないために使う。各呼び出しは `OK:` 行を 1 本ずつ出力する
/// （入力順）。trap する呼び出しの後ろには何も出力されないため、
/// trap を含むケースは 1 variant だけにする（cases 側の契約）。
fn e2e_runner_source_multi(
  kind : String,
  variants : Array[Array[String]],
) -> String {
  let helpers = if kind == "i32" {
    e2e_h32_src()
  } else if kind == "i64" {
    e2e_h64_src()
  } else {
    ""
  }
  let body = StringBuilder()
  body.write_string("  let m = @boot.Module::new()\n")
  for args in variants {
    let call_args = @common.join_strings(args, ", ")
    if kind == "i32" {
      body.write_string("  println(\"OK:\" + h32(m.f(" + call_args + ")))\n")
    } else if kind == "i64" {
      body.write_string("  println(\"OK:\" + h64(m.f(" + call_args + ")))\n")
    } else {
      body.write_string("  m.f()\n  println(\"OK:void\")\n")
    }
  }
  helpers + "fn main {\n" + body.to_string() + "}\n"
}

///|
fn e2e_write_package(
  gen_dir : String,
  out : @w2m.TranspileOutput,
) -> Result[Unit, String] {
  for f in out.files {
    let path = @common.path_join(gen_dir, f.path)
    let parent = @common.path_dirname(path)
    if @sys.mkdir_p(parent) != 0 {
      return Err("failed to create directory: \{parent}")
    }
    if @sys.write_text(path, f.content) != 0 {
      return Err("failed to write generated file: \{path}")
    }
  }
  match out.data_bin {
    Some(db) =>
      if @sys.write_file(@common.path_join(gen_dir, "data.bin"), db) != 0 {
        return Err("failed to write data.bin")
      }
    None => ()
  }
  Ok(())
}

///|
fn e2e_runner_build_source(
  gen_dir : String,
  mod_name : String,
  source : String,
  has_simd : Bool,
  moon_bin : String,
) -> Result[Unit, String] {
  let runner_dir = @common.path_join(gen_dir, "runner")
  let _ = @sys.mkdir_p(runner_dir)
  let pkg = if has_simd {
    // S2: v128 を runner 境界で使うケース（E42）は @simd と experimental 許可が
    // 必要（docs/simd/constraints.md §2.4）。非 SIMD の 70 cases は従来の pkg と
    // バイト単位で同一にして、ビルド条件を変えない。
    "import {\n  \"" +
    mod_name +
    "/boot\",\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n" +
    "warnings = \"-1-2-10-14-15-37\"\n" +
    "pkgtype(kind: \"executable\")\n"
  } else {
    "import {\n  \"" + mod_name + "/boot\",\n}\npkgtype(kind: \"executable\")\n"
  }
  if @sys.write_text(@common.path_join(runner_dir, "moon.pkg"), pkg) != 0 {
    return Err("failed to write runner/moon.pkg")
  }
  if @sys.write_text(@common.path_join(runner_dir, "main.mbt"), source) != 0 {
    return Err("failed to write runner/main.mbt")
  }
  let bres = @sys.run_cmd(
    [moon_bin, "build", "--target", "native", "--release", "runner"],
    gen_dir,
  )
  if bres.code != 0 {
    return Err(
      "runner build failed rc=\{bres.code}\n" +
      "stdout:\{@common.tail_string(bres.stdout, 1200)}\n" +
      "stderr:\{@common.tail_string(bres.stderr, 1200)}",
    )
  }
  Ok(())
}

///|
fn e2e_runner_build(
  gen_dir : String,
  mod_name : String,
  kind : String,
  arg_exprs : Array[String],
  moon_bin : String,
) -> Result[Unit, String] {
  let mut has_simd = kind == "v128"
  for spec in arg_exprs {
    if spec.contains("@simd.") {
      has_simd = true
    }
  }
  e2e_runner_build_source(
    gen_dir,
    mod_name,
    e2e_runner_source(kind, arg_exprs),
    has_simd,
    moon_bin,
  )
}

///|
/// 複数 variant 用の runner をビルドする（Phase 5 簡約 3 者比較）。
fn e2e_runner_build_multi(
  gen_dir : String,
  mod_name : String,
  kind : String,
  variants : Array[Array[String]],
  moon_bin : String,
) -> Result[Unit, String] {
  e2e_runner_build_source(
    gen_dir,
    mod_name,
    e2e_runner_source_multi(kind, variants),
    false,
    moon_bin,
  )
}

///|
fn e2e_runner_run(gen_dir : String) -> Result[OracleResult, String] {
  let exe = @common.path_join(
    gen_dir, "_build/native/release/build/runner/runner.exe",
  )
  if !@sys.is_file(exe) {
    return Err("runner binary not found: \{exe}")
  }
  let rres = @sys.run_cmd([exe], gen_dir)
  Ok(oracle_classify_runner(rres.code, rres.stdout, rres.stderr))
}

///|
/// 複数 variant 用 runner の実行。出力 `OK:` 行を入力順に集め、
/// 途中で trap した場合は最後に trap 分類を 1 個追加する。
fn e2e_runner_run_multi(
  gen_dir : String,
) -> Result[Array[OracleResult], String] {
  let exe = @common.path_join(
    gen_dir, "_build/native/release/build/runner/runner.exe",
  )
  if !@sys.is_file(exe) {
    return Err("runner binary not found: \{exe}")
  }
  let rres = @sys.run_cmd([exe], gen_dir)
  Ok(oracle_classify_runner_multi(rres.code, rres.stdout, rres.stderr))
}
