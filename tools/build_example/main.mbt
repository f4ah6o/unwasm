///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/build_example -- <quickjs|sqlite|zstd> [out_dir]",
  )
}

///|
fn build_unwasm_cli(repo_root : String) -> String {
  let _ = @sys.run_cmd_checked(
    ["moon", "build", "--target", "native", "cmd/main"],
    repo_root,
  )
  @common.path_join(repo_root, "_build/native/debug/build/cmd/main/main.exe")
}

///|
fn clang_resource_dir() -> String {
  let res = @sys.run_cmd_checked(["clang", "-print-resource-dir"], "")
  @common.trim_ascii(res.stdout)
}

///|
fn install_pkg_template(
  src_pkg_dir : String,
  out_dir : String,
  name : String,
) -> Unit {
  let dst_pkg_dir = @common.path_join(out_dir, name)
  if @sys.copy_dir_recursive(src_pkg_dir, dst_pkg_dir) != 0 {
    @sys.die("error: failed to copy \{src_pkg_dir} to \{dst_pkg_dir}")
  }
  let tmpl = @common.path_join(dst_pkg_dir, "moon.pkg.template")
  let pkg = @common.path_join(dst_pkg_dir, "moon.pkg")
  if @sys.is_file(tmpl) {
    if @sys.copy_file(tmpl, pkg) != 0 {
      @sys.die("error: failed to install \{pkg}")
    }
    let _ = @sys.remove_file(tmpl)
  }
}

///|
fn build_quickjs(repo_root : String, out_dir : String) -> Unit {
  let ex_dir = @common.path_join(repo_root, "examples/quickjs_pure")
  let qjs_src = @sys.get_env_or("QJS_SRC", "/tmp/w2m_builds/quickjs")
  if !@sys.is_file(@common.path_join(qjs_src, "quickjs.c")) {
    let _ = @sys.mkdir_p(@common.path_dirname(qjs_src))
    let _ = @sys.run_cmd_checked(
      [
        "git", "clone", "--depth", "1", "https://github.com/bellard/quickjs.git",
        qjs_src,
      ],
      "",
    )
  }

  let compat_dir = @common.path_join(out_dir, ".wasi_compat")
  let _ = @sys.mkdir_p(compat_dir)
  let _ = @sys.write_text(@common.path_join(compat_dir, "setjmp.h"), "")

  let clang_res = clang_resource_dir()
  let qjs_ver = @common.trim_ascii(
    @sys.read_text(@common.path_join(qjs_src, "VERSION")),
  )
  let wasm_out = @common.path_join(out_dir, "quickjs.wasm")

  let _ = @sys.run_cmd_checked(
    [
      "clang",
      "--target=wasm32-wasi",
      "--sysroot=/usr",
      "-nostdinc",
      "-isystem",
      @common.path_join(clang_res, "include"),
      "-isystem",
      "/usr/include/wasm32-wasi",
      "-isystem",
      compat_dir,
      "-mexec-model=reactor",
      "-Os",
      "-ffunction-sections",
      "-fdata-sections",
      "-DCONFIG_VERSION=\"\{qjs_ver}\"",
      "-D_GNU_SOURCE",
      "-D__EMSCRIPTEN__",
      "-I\{qjs_src}",
      "-Wl,--gc-sections",
      "-Wl,--allow-undefined",
      @common.path_join(qjs_src, "quickjs.c"),
      @common.path_join(qjs_src, "libregexp.c"),
      @common.path_join(qjs_src, "libunicode.c"),
      @common.path_join(qjs_src, "cutils.c"),
      @common.path_join(qjs_src, "dtoa.c"),
      @common.path_join(ex_dir, "quickjs_shim.c"),
      "-o",
      wasm_out,
    ],
    "",
  )

  let cli = build_unwasm_cli(repo_root)
  let _ = @sys.run_cmd_checked(
    [
      cli, wasm_out, out_dir, "--inline-data", "--mod-name", "quickjs_pure", "--override",
      "memcpy,memmove,memset", "--drop-overridden",
    ],
    "",
  )

  install_pkg_template(@common.path_join(ex_dir, "quickjs"), out_dir, "quickjs")
  let _ = @sys.run_cmd_checked(["moon", "check", "--deny-warn"], out_dir)
  let _ = @sys.run_cmd_checked(
    ["moon", "test", "-p", "quickjs_pure/quickjs", "--target", "all"],
    out_dir,
  )
  println("[build_example] Built and verified quickjs_pure in \{out_dir}")
}

///|
fn build_sqlite(repo_root : String, out_dir : String) -> Unit {
  let ex_dir = @common.path_join(repo_root, "examples/sqlite_pure")
  let ver = @sys.get_env_or("SQLITE_WASM_VERSION", "3.55.0-build1")
  let wasm_path = @sys.get_env_or(
    "SQLITE_WASM",
    "/tmp/w2m_builds/sqlite3-\{ver}.wasm",
  )
  let _ = @sys.mkdir_p(@common.path_dirname(wasm_path))
  let _ = @sys.mkdir_p(out_dir)

  if !@sys.is_file(wasm_path) {
    let url = "https://unpkg.com/@sqlite.org/sqlite-wasm@\{ver}/dist/sqlite3.wasm"
    let _ = @sys.run_cmd_checked(["curl", "-fsSL", url, "-o", wasm_path], "")
  }

  let cli = build_unwasm_cli(repo_root)
  let _ = @sys.run_cmd_checked(
    [cli, wasm_path, out_dir, "--inline-data", "--mod-name", "sqlite_pure"],
    "",
  )

  install_pkg_template(@common.path_join(ex_dir, "sqlite"), out_dir, "sqlite")
  let _ = @sys.run_cmd_checked(["moon", "check", "--deny-warn"], out_dir)
  let _ = @sys.run_cmd_checked(
    ["moon", "test", "--target", "all", "sqlite"],
    out_dir,
  )
  println("[build_example] Built and verified sqlite_pure in \{out_dir}")
}

///|
fn collect_c_files(dir : String, out : Array[String]) -> Unit {
  for entry in @sys.list_dir(dir) {
    if entry.has_suffix(".c") {
      out.push(@common.path_join(dir, entry))
    }
  }
}

///|
fn build_zstd(repo_root : String, out_dir : String) -> Unit {
  let ex_dir = @common.path_join(repo_root, "examples/zstd_pure")
  let zstd_src = @sys.get_env_or("ZSTD_SRC", "/tmp/w2m_builds/zstd")
  if !@sys.is_dir(@common.path_join(zstd_src, "lib")) {
    let _ = @sys.mkdir_p(@common.path_dirname(zstd_src))
    let _ = @sys.run_cmd_checked(
      [
        "git", "clone", "--depth", "1", "https://github.com/facebook/zstd.git", zstd_src,
      ],
      "",
    )
  }

  let clang_res = clang_resource_dir()
  let wasm_out = @common.path_join(out_dir, "zstd.wasm")
  let _ = @sys.mkdir_p(out_dir)

  let cmd : Array[String] = [
    "clang",
    "--target=wasm32-wasi",
    "--sysroot=/usr",
    "-nostdinc",
    "-isystem",
    @common.path_join(clang_res, "include"),
    "-isystem",
    "/usr/include/wasm32-wasi",
    "-mexec-model=reactor",
    "-Os",
    "-ffunction-sections",
    "-fdata-sections",
    "-DZSTD_LEGACY_SUPPORT=0",
    "-DZSTD_DISABLE_ASM=1",
    "-DZSTD_LIB_DICTBUILDER=0",
    "-I\{@common.path_join(zstd_src, "lib")}",
    "-I\{@common.path_join(zstd_src, "lib/common")}",
    "-Wl,--gc-sections",
  ]
  collect_c_files(@common.path_join(zstd_src, "lib/common"), cmd)
  collect_c_files(@common.path_join(zstd_src, "lib/compress"), cmd)
  collect_c_files(@common.path_join(zstd_src, "lib/decompress"), cmd)
  cmd.push(@common.path_join(ex_dir, "zstd_shim.c"))
  cmd.push("-o")
  cmd.push(wasm_out)
  let _ = @sys.run_cmd_checked(cmd, "")

  let cli = build_unwasm_cli(repo_root)
  let _ = @sys.run_cmd_checked(
    [cli, wasm_out, out_dir, "--inline-data", "--mod-name", "zstd_pure"],
    "",
  )

  install_pkg_template(@common.path_join(ex_dir, "zstd"), out_dir, "zstd")
  let _ = @sys.run_cmd_checked(["moon", "check", "--deny-warn"], out_dir)
  let _ = @sys.run_cmd_checked(["moon", "test", "--target", "all"], out_dir)
  println("[build_example] Built and verified zstd_pure in \{out_dir}")
}

///|
fn main {
  let raw_args = @env.args()
  let cli_args : Array[String] = []
  for i = 1; i < raw_args.length(); i = i + 1 {
    cli_args.push(raw_args[i])
  }
  let args = match @common.parse_example_build_args(cli_args) {
    Ok(v) => v
    Err(msg) => {
      println(msg)
      print_usage()
      @env.exit(1)
    }
  }
  if args.show_help {
    print_usage()
    return
  }

  let repo_root = @sys.abs_path(".")
  if !@sys.is_file(@common.path_join(repo_root, "moon.mod")) {
    @sys.die("error: run tools/build_example from the unwasm repository root")
  }
  let default_out = "/tmp/\{args.example}_pure"
  let out_dir = match args.out_dir {
    Some(d) => @sys.abs_path(d)
    None => default_out
  }
  match args.example {
    "quickjs" => build_quickjs(repo_root, out_dir)
    "sqlite" => build_sqlite(repo_root, out_dir)
    "zstd" => build_zstd(repo_root, out_dir)
    _ => @sys.die("error: unknown example \{args.example}")
  }
}
