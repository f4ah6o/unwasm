///|
#derive(Eq, Debug)
pub(all) struct NativeBuildArgs {
  project_dir : String
  output_exe : String?
  single_binary : Bool
  embed_data : String?
  embed_initrd : String?
  embed_disk : String?
  embed_data_img : String?
  is_static : Bool
  opt_level : String?
  hot_chunks : Array[String]
  hot_opt : String?
  strip : Bool
  direct_cross_chunk : Bool
  show_help : Bool
}

///|
pub fn parse_native_build_args(
  args : Array[String],
) -> Result[NativeBuildArgs, String] {
  let positional : Array[String] = []
  let mut output_opt : String? = None
  let mut single_binary = false
  let mut embed_data : String? = None
  let mut embed_initrd : String? = None
  let mut embed_disk : String? = None
  let mut embed_data_img : String? = None
  let mut is_static = false
  let mut opt_level : String? = None
  let hot_chunks : Array[String] = []
  let mut hot_opt : String? = None
  let mut strip = false
  let mut direct_cross_chunk = false
  let mut show_help = false

  let mut i = 0
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      show_help = true
    } else if a == "-o" || a == "--output" {
      if i + 1 >= args.length() {
        return Err("error: \{a} requires a value")
      }
      i += 1
      output_opt = Some(args[i])
    } else if a == "--single-binary" {
      single_binary = true
    } else if a == "--embed-data" {
      if i + 1 >= args.length() {
        return Err("error: --embed-data requires a value")
      }
      i += 1
      embed_data = Some(args[i])
    } else if a == "--embed-initrd" {
      if i + 1 >= args.length() {
        return Err("error: --embed-initrd requires a value")
      }
      i += 1
      embed_initrd = Some(args[i])
    } else if a == "--embed-disk" {
      if i + 1 >= args.length() {
        return Err("error: --embed-disk requires a value")
      }
      i += 1
      embed_disk = Some(args[i])
    } else if a == "--embed-data-img" {
      if i + 1 >= args.length() {
        return Err("error: --embed-data-img requires a value")
      }
      i += 1
      embed_data_img = Some(args[i])
    } else if a == "--static" {
      is_static = true
    } else if a == "--strip" {
      strip = true
    } else if a == "--direct-cross-chunk" {
      direct_cross_chunk = true
    } else if a == "--opt" {
      if i + 1 >= args.length() {
        return Err("error: --opt requires a value")
      }
      i += 1
      opt_level = Some(args[i])
    } else if a == "--hot-chunks" {
      if i + 1 >= args.length() {
        return Err("error: --hot-chunks requires a value")
      }
      i += 1
      for part in split_lines(args[i].replace_all(old=",", new="\n")) {
        let trimmed = trim_ascii(part)
        if trimmed.length() > 0 {
          hot_chunks.push(trimmed)
        }
      }
    } else if a == "--hot-opt" {
      if i + 1 >= args.length() {
        return Err("error: --hot-opt requires a value")
      }
      i += 1
      hot_opt = Some(args[i])
    } else if a.has_prefix("-") {
      return Err("error: unknown option \{a}")
    } else {
      positional.push(a)
    }
    i += 1
  }

  if show_help {
    return Ok({
      project_dir: "",
      output_exe: None,
      single_binary,
      embed_data,
      embed_initrd,
      embed_disk,
      embed_data_img,
      is_static,
      opt_level,
      hot_chunks,
      hot_opt,
      strip,
      direct_cross_chunk,
      show_help: true,
    })
  }
  if positional.length() < 1 {
    return Err("error: missing <project_dir>")
  }
  let output_exe = match output_opt {
    Some(p) => Some(p)
    None => if positional.length() >= 2 { Some(positional[1]) } else { None }
  }
  Ok({
    project_dir: positional[0],
    output_exe,
    single_binary,
    embed_data,
    embed_initrd,
    embed_disk,
    embed_data_img,
    is_static,
    opt_level,
    hot_chunks,
    hot_opt,
    strip,
    direct_cross_chunk,
    show_help: false,
  })
}

///|
#derive(Eq, Debug)
pub(all) struct JsBuildArgs {
  project_dir : String
  output_dir : String?
  minify : Bool
  fast_minify : Bool
  hoist_shared : Bool
  bundle : Bool
  lazy_load : Bool
  override_slots : Array[String]
  show_help : Bool
}

///|
pub fn parse_js_build_args(args : Array[String]) -> Result[JsBuildArgs, String] {
  let positional : Array[String] = []
  let mut minify = true
  let mut fast_minify = false
  let mut hoist_shared = false
  let mut bundle = false
  let mut lazy_load = false
  let override_slots : Array[String] = []
  let mut i = 0
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      return Ok({
        project_dir: "",
        output_dir: None,
        minify,
        fast_minify,
        hoist_shared,
        bundle,
        lazy_load,
        override_slots,
        show_help: true,
      })
    } else if a == "--no-minify" {
      minify = false
      fast_minify = false
    } else if a == "--minify" {
      minify = true
      fast_minify = false
    } else if a == "--fast-minify" {
      minify = true
      fast_minify = true
    } else if a == "--hoist-shared" {
      hoist_shared = true
    } else if a == "--bundle" {
      bundle = true
    } else if a == "--lazy" {
      lazy_load = true
    } else if a == "--override-slot" {
      if i + 1 >= args.length() {
        return Err("error: --override-slot requires a <sig>:<slot> value")
      }
      i += 1
      override_slots.push(args[i])
    } else if a.has_prefix("-") {
      return Err("error: unknown option \{a}")
    } else {
      positional.push(a)
    }
    i += 1
  }
  if bundle && lazy_load {
    return Err("error: --lazy and --bundle cannot be combined")
  }
  if bundle && hoist_shared {
    return Err("error: --hoist-shared and --bundle cannot be combined")
  }
  if positional.length() < 1 {
    return Err("error: missing <generated_project_dir>")
  }
  let output_dir = if positional.length() >= 2 {
    Some(positional[1])
  } else {
    None
  }
  Ok({
    project_dir: positional[0],
    output_dir,
    minify,
    fast_minify,
    hoist_shared,
    bundle,
    lazy_load,
    override_slots,
    show_help: false,
  })
}

///|
#derive(Eq, Debug)
pub(all) struct KwrootArgs {
  initrd : String
  out_dir : String
  root_mb : Int32
  data_mb : Int32
  show_help : Bool
}

///|
pub fn parse_kwroot_args(args : Array[String]) -> Result[KwrootArgs, String] {
  let positional : Array[String] = []
  let mut root_mb = 4
  let mut data_mb = 4
  let mut i = 0
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      return Ok({ initrd: "", out_dir: "", root_mb, data_mb, show_help: true, })
    } else if a == "--root-mb" {
      if i + 1 >= args.length() {
        return Err("error: --root-mb requires a value")
      }
      i += 1
      root_mb = parse_int_or(args[i], 4)
    } else if a == "--data-mb" {
      if i + 1 >= args.length() {
        return Err("error: --data-mb requires a value")
      }
      i += 1
      data_mb = parse_int_or(args[i], 4)
    } else if a.has_prefix("-") {
      return Err("error: unknown option \{a}")
    } else {
      positional.push(a)
    }
    i += 1
  }
  if positional.length() < 2 {
    return Err("error: expected <initrd.bin> <out_dir>")
  }
  Ok({
    initrd: positional[0],
    out_dir: positional[1],
    root_mb,
    data_mb,
    show_help: false,
  })
}

///|
#derive(Eq, Debug)
pub(all) struct ExampleBuildArgs {
  example : String
  out_dir : String?
  show_help : Bool
}

///|
pub fn parse_example_build_args(
  args : Array[String],
) -> Result[ExampleBuildArgs, String] {
  let positional : Array[String] = []
  for a in args {
    if a == "-h" || a == "--help" {
      return Ok({ example: "", out_dir: None, show_help: true, })
    } else if a.has_prefix("-") {
      return Err("error: unknown option \{a}")
    } else {
      positional.push(a)
    }
  }
  if positional.length() < 1 {
    return Err("error: expected <quickjs|sqlite|zstd> [out_dir]")
  }
  let ex = positional[0]
  if ex != "quickjs" && ex != "sqlite" && ex != "zstd" {
    return Err(
      "error: unknown example '\{ex}' (expected quickjs, sqlite, or zstd)",
    )
  }
  let out_dir = if positional.length() >= 2 {
    Some(positional[1])
  } else {
    None
  }
  Ok({ example: ex, out_dir, show_help: false, })
}
