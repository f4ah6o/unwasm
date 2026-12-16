///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/minify_js -- <file.mjs | dir> [file2.mjs | dir2 ...]",
  )
  println(
    "  Minifies MoonBit-compiled JS chunks in-place using Pure MoonBit JS minifier v3.",
  )
  println(
    "  When a directory is given, minifies all chunk_*.mjs files inside it.",
  )
}

///|
fn minify_file(path : String) -> (Int64, Int64) {
  let raw = @sys.read_text(path)
  let in_bytes = raw.length().to_int64()
  let min_js = @common.minify_js_chunk(raw)
  let out_bytes = min_js.length().to_int64()
  let _ = @sys.write_text(path, min_js)
  (in_bytes, out_bytes)
}

///|
fn main {
  let raw_args = @env.args()
  let targets : Array[String] = []
  for i = 1; i < raw_args.length(); i = i + 1 {
    let a = raw_args[i]
    if a == "-h" || a == "--help" {
      print_usage()
      return
    }
    targets.push(a)
  }
  if targets.length() == 0 {
    print_usage()
    @env.exit(1)
  }

  let files : Array[String] = []
  for t in targets {
    let abs = @sys.abs_path(t)
    if @sys.is_dir(abs) {
      let entries = @sys.list_dir(abs)
      entries.sort()
      for entry in entries {
        if entry.has_prefix("chunk_") && entry.has_suffix(".mjs") {
          let p = @common.path_join(abs, entry)
          if @sys.is_file(p) {
            files.push(p)
          }
        }
      }
    } else if @sys.is_file(abs) {
      files.push(abs)
    } else {
      @sys.die("error: path not found: \{t}")
    }
  }

  if files.length() == 0 {
    println("[minify-js] No matching .mjs files found.")
    return
  }

  let t0 = @sys.now_ms()
  let mut total_in : Int64 = 0L
  let mut total_out : Int64 = 0L
  for f in files {
    let (in_b, out_b) = minify_file(f)
    total_in = total_in + in_b
    total_out = total_out + out_b
  }
  let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
  let pct = if total_in > 0L {
    ((total_in - total_out) * 1000L / total_in).to_double() / 10.0
  } else {
    0.0
  }
  println(
    "[minify-js] Minified \{files.length()} file(s): \{@common.format_int64_commas(total_in)} -> \{@common.format_int64_commas(total_out)} bytes (-\{pct}%) in \{elapsed}",
  )
}
