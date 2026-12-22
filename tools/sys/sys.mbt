///|
#borrow(path)
extern "C" fn w2m_sys_read_file(path : Bytes) -> Bytes = "w2m_sys_read_file"

///|
#borrow(path, data)
extern "C" fn w2m_sys_write_file(path : Bytes, data : Bytes) -> Int32 = "w2m_sys_write_file"

///|
#borrow(path)
extern "C" fn w2m_sys_mkdir_p(path : Bytes) -> Int32 = "w2m_sys_mkdir_p"

///|
#borrow(path)
extern "C" fn w2m_sys_remove_file(path : Bytes) -> Int32 = "w2m_sys_remove_file"

///|
#borrow(path)
extern "C" fn w2m_sys_remove_dir_all(path : Bytes) -> Int32 = "w2m_sys_remove_dir_all"

///|
#borrow(path)
extern "C" fn w2m_sys_truncate_file(path : Bytes, size : Int64) -> Int32 = "w2m_sys_truncate_file"

///|
#borrow(path)
extern "C" fn w2m_sys_chmod_exec(path : Bytes) -> Int32 = "w2m_sys_chmod_exec"

///|
#borrow(target, link_path)
extern "C" fn w2m_sys_symlink(target : Bytes, link_path : Bytes) -> Int32 = "w2m_sys_symlink"

///|
#borrow(path)
extern "C" fn w2m_sys_is_file(path : Bytes) -> Int32 = "w2m_sys_is_file"

///|
#borrow(path)
extern "C" fn w2m_sys_is_dir(path : Bytes) -> Int32 = "w2m_sys_is_dir"

///|
#borrow(path)
extern "C" fn w2m_sys_file_size(path : Bytes) -> Int64 = "w2m_sys_file_size"

///|
#borrow(path)
extern "C" fn w2m_sys_file_mtime(path : Bytes) -> Int64 = "w2m_sys_file_mtime"

///|
#borrow(path)
extern "C" fn w2m_sys_list_dir(path : Bytes) -> Bytes = "w2m_sys_list_dir"

///|
#borrow(prefix)
extern "C" fn w2m_sys_mkdtemp(prefix : Bytes) -> Bytes = "w2m_sys_mkdtemp"

///|
extern "C" fn w2m_sys_cpu_count() -> Int32 = "w2m_sys_cpu_count"

///|
extern "C" fn w2m_sys_last_exit_code() -> Int32 = "w2m_sys_last_exit_code"

///|
#borrow(argv_nul, cwd, stdout_path, stderr_path)
extern "C" fn w2m_sys_spawn_cmd(
  argv_nul : Bytes,
  cwd : Bytes,
  stdout_path : Bytes,
  stderr_path : Bytes,
) -> Int64 = "w2m_sys_spawn_cmd"

///|
extern "C" fn w2m_sys_wait_any() -> Int64 = "w2m_sys_wait_any"

///|
extern "C" fn w2m_sys_wait_pid(pid : Int64) -> Int32 = "w2m_sys_wait_pid"

///|
pub fn read_file(path : String) -> Bytes {
  w2m_sys_read_file(@common.str_to_utf8(path))
}

///|
pub fn read_text(path : String) -> String {
  @common.utf8_to_str(read_file(path))
}

///|
pub fn write_file(path : String, data : Bytes) -> Int32 {
  w2m_sys_write_file(@common.str_to_utf8(path), data)
}

///|
pub fn write_text(path : String, text : String) -> Int32 {
  write_file(path, @common.str_to_utf8(text))
}

///|
pub fn copy_file(src : String, dst : String) -> Int32 {
  let data = read_file(src)
  write_file(dst, data)
}

///|
pub fn mkdir_p(path : String) -> Int32 {
  w2m_sys_mkdir_p(@common.str_to_utf8(path))
}

///|
pub fn remove_file(path : String) -> Int32 {
  w2m_sys_remove_file(@common.str_to_utf8(path))
}

///|
pub fn remove_dir_all(path : String) -> Int32 {
  w2m_sys_remove_dir_all(@common.str_to_utf8(path))
}

///|
pub fn truncate_file(path : String, size : Int64) -> Int32 {
  w2m_sys_truncate_file(@common.str_to_utf8(path), size)
}

///|
pub fn chmod_exec(path : String) -> Int32 {
  w2m_sys_chmod_exec(@common.str_to_utf8(path))
}

///|
pub fn create_symlink(target : String, link_path : String) -> Int32 {
  w2m_sys_symlink(@common.str_to_utf8(target), @common.str_to_utf8(link_path))
}

///|
pub fn is_file(path : String) -> Bool {
  w2m_sys_is_file(@common.str_to_utf8(path)) != 0
}

///|
pub fn is_dir(path : String) -> Bool {
  w2m_sys_is_dir(@common.str_to_utf8(path)) != 0
}

///|
pub fn file_size(path : String) -> Int64 {
  w2m_sys_file_size(@common.str_to_utf8(path))
}

///|
pub fn file_mtime(path : String) -> Int64 {
  w2m_sys_file_mtime(@common.str_to_utf8(path))
}

///|
pub fn list_dir(path : String) -> Array[String] {
  let raw = @common.utf8_to_str(w2m_sys_list_dir(@common.str_to_utf8(path)))
  let entries = @common.split_lines(raw)
  entries.sort_by(fn(a, b) { a.compare(b) })
  entries
}

///|
pub fn mkdtemp(prefix : String) -> String {
  @common.utf8_to_str(w2m_sys_mkdtemp(@common.str_to_utf8(prefix)))
}

///|
pub fn cpu_count() -> Int32 {
  w2m_sys_cpu_count()
}

///|
pub fn now_ms() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
pub fn get_env_or(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(v) => if v.length() > 0 { v } else { fallback }
    None => fallback
  }
}

///|
pub fn abs_path(path : String) -> String {
  if path.has_prefix("/") {
    @common.normalize_path(path)
  } else {
    let cwd = match @env.current_dir() {
      Some(d) => d
      None => "."
    }
    @common.normalize_path(@common.path_join(cwd, path))
  }
}

///|
pub fn moon_home() -> String {
  match @env.get_env_var("MOON_HOME") {
    Some(v) => if v.length() > 0 { v } else { default_moon_home() }
    None => default_moon_home()
  }
}

///|
fn default_moon_home() -> String {
  let home = get_env_or("HOME", ".")
  @common.path_join(home, ".moon")
}

///|
pub fn resolve_core_deps(target : String) -> Array[String] {
  let mhome = moon_home()
  let base = @common.path_join(
    mhome,
    "lib/core/_build/\{target}/release/bundle",
  )
  let pkgs = [
    "builtin", "byte", "int16", "uint16", "int", "int64", "uint", "uint64", "float",
    "double", "ref", "array", "bytes", "math", "v128", "simd",
  ]
  let deps : Array[String] = []
  for pkg in pkgs {
    let p = @common.path_join(base, "\{pkg}/\{pkg}.core")
    if is_file(p) {
      deps.push(p)
    }
  }
  deps
}

///|
fn encode_argv_nul(argv : Array[String]) -> Bytes {
  let out : Array[Byte] = []
  for arg in argv {
    let b = @common.str_to_utf8(arg)
    for i = 0; i < b.length(); i = i + 1 {
      out.push(b[i])
    }
    out.push(b'\x00')
  }
  Bytes::from_array(out)
}

///|
pub fn spawn_cmd(
  argv : Array[String],
  cwd : String,
  stdout_path : String,
  stderr_path : String,
) -> Int64 {
  w2m_sys_spawn_cmd(
    encode_argv_nul(argv),
    @common.str_to_utf8(cwd),
    @common.str_to_utf8(stdout_path),
    @common.str_to_utf8(stderr_path),
  )
}

///|
pub fn wait_any() -> (Int64, Int32) {
  let pid = w2m_sys_wait_any()
  let code = w2m_sys_last_exit_code()
  (pid, code)
}

///|
pub(all) struct CmdResult {
  code : Int32
  stdout : String
  stderr : String
}

///|
pub fn run_cmd(argv : Array[String], cwd : String) -> CmdResult {
  let tmp_dir = mkdtemp("w2m_cmd_")
  let out_path = @common.path_join(tmp_dir, "stdout.txt")
  let err_path = @common.path_join(tmp_dir, "stderr.txt")
  let pid = spawn_cmd(argv, cwd, out_path, err_path)
  if pid <= 0L {
    let _ = remove_dir_all(tmp_dir)
    return { code: -1, stdout: "", stderr: "failed to spawn process", }
  }
  let code = w2m_sys_wait_pid(pid)
  let stdout = if is_file(out_path) { read_text(out_path) } else { "" }
  let stderr = if is_file(err_path) { read_text(err_path) } else { "" }
  let _ = remove_dir_all(tmp_dir)
  { code, stdout, stderr, }
}

///|
pub fn format_cmd_preview(argv : Array[String]) -> String {
  let n = if argv.length() < 8 { argv.length() } else { 8 }
  let sb = StringBuilder()
  for i = 0; i < n; i = i + 1 {
    if i > 0 {
      sb.write_char(' ')
    }
    sb.write_string(argv[i])
  }
  if argv.length() > 8 {
    sb.write_string(" ...")
  }
  sb.to_string()
}

///|
fn extract_error_snippet(stderr : String, max_chars : Int32) -> String {
  let lines = @common.split_lines(stderr)
  let sb = StringBuilder()
  let mut keep = 0
  let mut written = 0
  for line in lines {
    if line.contains("Error:") || line.contains("error:") {
      keep = 6
    }
    if keep > 0 {
      if written + line.length() + 1 > max_chars {
        break
      }
      sb.write_string(line)
      sb.write_char('\n')
      written = written + line.length() + 1
      keep = keep - 1
    }
  }
  sb.to_string()
}

///|
pub fn run_cmd_checked(argv : Array[String], cwd : String) -> CmdResult {
  let res = run_cmd(argv, cwd)
  if res.code != 0 {
    let preview = format_cmd_preview(argv)
    let out_tail = @common.tail_string(res.stdout, 1000)
    let err_errors = extract_error_snippet(res.stderr, 4000)
    let err_tail = @common.tail_string(res.stderr, 1500)
    println("Command failed (\{res.code}): \{preview}")
    if out_tail.length() > 0 {
      println("STDOUT:\n\{out_tail}")
    }
    if err_errors.length() > 0 {
      println("STDERR ERRORS:\n\{err_errors}")
    }
    if err_tail.length() > 0 {
      println("STDERR:\n\{err_tail}")
    }
    @env.exit(1)
  }
  res
}

///|
pub fn[T] die(msg : String) -> T {
  println(msg)
  @env.exit(1)
}

///|
pub fn run_cmd_bytes(
  argv : Array[String],
  cwd : String,
) -> (Int32, Bytes, String) {
  let tmp_dir = mkdtemp("w2m_cmdb_")
  let out_path = @common.path_join(tmp_dir, "stdout.bin")
  let err_path = @common.path_join(tmp_dir, "stderr.txt")
  let pid = spawn_cmd(argv, cwd, out_path, err_path)
  if pid <= 0L {
    let _ = remove_dir_all(tmp_dir)
    return (-1, Bytes::make(0, b'\x00'), "failed to spawn process")
  }
  let code = w2m_sys_wait_pid(pid)
  let out_bytes = if is_file(out_path) {
    read_file(out_path)
  } else {
    Bytes::make(0, b'\x00')
  }
  let stderr = if is_file(err_path) { read_text(err_path) } else { "" }
  let _ = remove_dir_all(tmp_dir)
  (code, out_bytes, stderr)
}

///|
pub fn copy_dir_recursive(src : String, dst : String) -> Int32 {
  if mkdir_p(dst) != 0 {
    return -1
  }
  for entry in list_dir(src) {
    let sp = @common.path_join(src, entry)
    let dp = @common.path_join(dst, entry)
    if is_dir(sp) {
      if copy_dir_recursive(sp, dp) != 0 {
        return -1
      }
    } else if copy_file(sp, dp) != 0 {
      return -1
    }
  }
  0
}
