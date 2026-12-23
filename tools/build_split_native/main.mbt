///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/build_split_native -- <project_dir> [output_exe] [options]",
  )
  println("")
  println("Options:")
  println("  -o, --output <path>       Output native executable path")
  println(
    "  --single-binary           Auto-embed data.bin and initrd.bin into a single executable",
  )
  println("  --embed-data <path>       Embed Wasm data.bin payload")
  println("  --embed-initrd <path>     Embed Linux initrd.bin payload")
  println(
    "  --embed-disk <path>       Embed optional kwblk disk.img (/dev/wda)",
  )
  println(
    "  --embed-data-img <path>   Embed optional kwblk data.img (/dev/wdb)",
  )
  println("  --static                  Pass -static to the linker (Linux)")
  println(
    "  --opt <flag>              C compiler optimization flag (e.g. -Os, -O2; default: UNWASM_OPT or -O2)",
  )
  println(
    "  --hot-chunks <csv>        Comma-separated hot chunks to compile with --hot-opt (e.g. chunk_000,chunk_004)",
  )
  println(
    "  --hot-opt <flag>          Optimization flag for --hot-chunks (default: -O2)",
  )
  println(
    "  --strip                   Strip symbols from final native executable",
  )
  println(
    "  --direct-cross-chunk      Devirtualize cross-chunk calls via direct C symbols",
  )
}

///|
fn resolve_embedded_blobs(
  args : @common.NativeBuildArgs,
  proj_dir : String,
) -> Array[@common.EmbedBlob] {
  let mut data_path = args.embed_data
  let mut initrd_path = args.embed_initrd

  if args.single_binary {
    match data_path {
      None => {
        let cand = @common.path_join(proj_dir, "data.bin")
        if @sys.is_file(cand) {
          data_path = Some(cand)
        }
      }
      Some(_) => ()
    }
    match initrd_path {
      None => {
        let c1 = @common.path_join(proj_dir, "initrd.bin")
        let c2 = @sys.abs_path("initrd.bin")
        if @sys.is_file(c1) {
          initrd_path = Some(c1)
        } else if @sys.is_file(c2) {
          initrd_path = Some(c2)
        }
      }
      Some(_) => ()
    }
    match initrd_path {
      None =>
        @sys.die(
          "--single-binary requires initrd.bin: pass --embed-initrd <path> or place initrd.bin in \{proj_dir} or the current directory.",
        )
      Some(_) => ()
    }
  }

  let raw_pairs : Array[(String, String)] = []
  match data_path {
    Some(p) => raw_pairs.push(("data", p))
    None => ()
  }
  match initrd_path {
    Some(p) => raw_pairs.push(("initrd", p))
    None => ()
  }
  match args.embed_disk {
    Some(p) => raw_pairs.push(("disk", p))
    None => ()
  }
  match args.embed_data_img {
    Some(p) => raw_pairs.push(("data_img", p))
    None => ()
  }

  let blobs : Array[@common.EmbedBlob] = []
  for pair in raw_pairs {
    let (key, raw_path) = pair
    let abs_p = @sys.abs_path(raw_path)
    if !@sys.is_file(abs_p) {
      @sys.die("Embedded \{key} file not found: \{abs_p}")
    }
    match @common.embed_spec_for(key) {
      Some((getter_sym, blob_sym)) => {
        let sz = @sys.file_size(abs_p)
        println(
          "[split-build] Embedding \{key}: \{abs_p} (\{@common.format_int64_commas(sz)} bytes)",
        )
        blobs.push({ key, getter_sym, blob_sym, abs_path: abs_p, })
      }
      None => @sys.die("Unknown embed key: \{key}")
    }
  }
  blobs
}

///|
fn build_embedded_blobs(
  blobs : Array[@common.EmbedBlob],
  split_dir : String,
  cc : String,
) -> Array[String] {
  if blobs.length() == 0 {
    return []
  }
  let asm_path = @common.path_join(split_dir, "embedded_blobs.S")
  let asm_o = @common.path_join(split_dir, "embedded_blobs_asm.o")
  let c_path = @common.path_join(split_dir, "embedded_blobs.c")
  let c_o = @common.path_join(split_dir, "embedded_blobs.o")

  if @sys.write_text(asm_path, @common.gen_embedded_blobs_asm(blobs)) != 0 {
    @sys.die("error: failed to write \{asm_path}")
  }
  if @sys.write_text(c_path, @common.gen_embedded_blobs_c(blobs)) != 0 {
    @sys.die("error: failed to write \{c_path}")
  }

  let _ = @sys.run_cmd_checked([cc, "-c", asm_path, "-o", asm_o], "")
  let _ = @sys.run_cmd_checked([cc, "-c", "-O2", c_path, "-o", c_o], "")
  [asm_o, c_o]
}

///|
struct ChunkJob {
  cname : String
  pkg_rel : String
  chunk_core : String
  c_path : String
  o_path : String
  export_arg : String
  mut stage : Int32
}

///|
struct ActiveProc {
  job : ChunkJob
  out_log : String
  err_log : String
  cmd_preview : String
}

///|
fn chunk_max_mbt_mtime(proj_dir : String, pkg_rel : String) -> Int64 {
  let dir = @common.path_join(proj_dir, pkg_rel)
  let mut max_mt = 0L
  if @sys.is_dir(dir) {
    for f in @sys.list_dir(dir) {
      if f.has_suffix(".mbt") {
        let mt = @sys.file_mtime(@common.path_join(dir, f))
        if mt > max_mt {
          max_mt = mt
        }
      }
    }
  }
  max_mt
}

///|
fn read_native_chunk_src(proj_dir : String, cname : String) -> String {
  let sb = StringBuilder(capacity=4096)
  let common_p = @common.path_join(proj_dir, "\{cname}/funcs_common.mbt")
  if @sys.is_file(common_p) {
    sb.write_string(@sys.read_text(common_p))
    sb.write_char('\n')
  }
  let funcs_p = @common.path_join(proj_dir, "\{cname}/funcs.mbt")
  if @sys.is_file(funcs_p) {
    sb.write_string(@sys.read_text(funcs_p))
  }
  sb.to_string()
}

///|
fn main {
  let raw_args = @env.args()
  let cli_args : Array[String] = []
  for i = 1; i < raw_args.length(); i = i + 1 {
    cli_args.push(raw_args[i])
  }
  let args = match @common.parse_native_build_args(cli_args) {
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

  let mhome = @sys.moon_home()
  let moonc = @common.path_join(mhome, "bin/moonc")
  let moon_include = @common.path_join(mhome, "include")
  let moon_lib = @common.path_join(mhome, "lib")
  let cc = @sys.get_env_or("CC", "gcc")
  let opt_level = match args.opt_level {
    Some(v) => v
    None =>
      @sys.get_env_or("UNWASM_OPT", @sys.get_env_or("WASM2MOON_OPT", "-O2"))
  }
  let hot_opt = match args.hot_opt {
    Some(v) => v
    None => "-O2"
  }
  let hot_chunk_set : Map[String, Bool] = Map([])
  for hc in args.hot_chunks {
    hot_chunk_set[hc] = true
  }

  let proj_dir = @sys.abs_path(args.project_dir)
  let split_dir = @common.path_join(
    proj_dir,
    if args.direct_cross_chunk {
      "_split_direct"
    } else {
      "_split"
    },
  )
  let _ = @sys.mkdir_p(split_dir)

  let out_exe = match args.output_exe {
    Some(p) => @sys.abs_path(p)
    None => @common.path_join(split_dir, "moon-linux")
  }

  let blobs = resolve_embedded_blobs(args, proj_dir)

  let moon_mod_path = @common.path_join(proj_dir, "moon.mod")
  if !@sys.is_file(moon_mod_path) {
    @sys.die("error: moon.mod not found in \{proj_dir}")
  }
  let mod_name = match @common.parse_mod_name(@sys.read_text(moon_mod_path)) {
    Some(n) => n
    None => @sys.die("error: could not parse module name from \{moon_mod_path}")
  }

  let chunks : Array[String] = []
  for entry in @sys.list_dir(proj_dir) {
    if entry.has_prefix("chunk_") &&
      @sys.is_dir(@common.path_join(proj_dir, entry)) {
      chunks.push(entry)
    }
  }
  println("[split-build] Project: \{mod_name} (\{chunks.length()} chunks)")

  let orig_reg_path = @common.path_join(proj_dir, "boot/register.mbt")
  let orig_reg_preview = @sys.read_text(orig_reg_path)

  // Step 0.5: Optional direct cross-chunk devirtualization (writes isolated _direct/<chunk> copies)
  let direct_plan : @common.DirectCrossChunkPlan? = if args.direct_cross_chunk {
    let chunk_srcs : Map[String, String] = Map([])
    for c in chunks {
      // Only rewrite single-file chunks; split SIMD chunks (funcs_common.mbt)
      // stay untouched to avoid duplicating common definitions.
      let common_p = @common.path_join(proj_dir, "\{c}/funcs_common.mbt")
      if !@sys.is_file(common_p) {
        chunk_srcs[c] = @sys.read_text(
          @common.path_join(proj_dir, "\{c}/funcs.mbt"),
        )
      }
    }
    let meta_path = @common.path_join(proj_dir, "w2m_meta.json")
    let meta_opt : String? = if @sys.is_file(meta_path) {
      Some(@sys.read_text(meta_path))
    } else {
      None
    }
    let plan = @common.plan_direct_cross_chunk(
      chunks, chunk_srcs, orig_reg_preview, meta_opt,
    )
    println(
      "[split-build] Direct cross-chunk: \{plan.devirtualized_calls} calls devirtualized across \{plan.rewritten_chunks.length()} chunks (\{plan.exported_symbols} exported symbols)",
    )
    plan.rewritten_chunks.each(fn(c, new_src) {
      let d_dir = @common.path_join(proj_dir, "_direct/\{c}")
      let _ = @sys.mkdir_p(d_dir)
      let dst_pkg = @common.path_join(d_dir, "moon.pkg")
      let src_pkg = @common.path_join(proj_dir, "\{c}/moon.pkg")
      if !@sys.is_file(dst_pkg) ||
        @sys.read_text(dst_pkg) != @sys.read_text(src_pkg) {
        if @sys.copy_file(src_pkg, dst_pkg) != 0 {
          @sys.die("error: failed to copy \{src_pkg} to \{dst_pkg}")
        }
      }
      let dst_funcs = @common.path_join(d_dir, "funcs.mbt")
      if !@sys.is_file(dst_funcs) || @sys.read_text(dst_funcs) != new_src {
        if @sys.write_text(dst_funcs, new_src) != 0 {
          @sys.die("error: failed to write \{dst_funcs}")
        }
      }
    })
    Some(plan)
  } else {
    None
  }

  // Step 1: Ensure rt.core and all chunk_NNN.core are built and up-to-date
  let t0 = @sys.now_ms()
  let rt_core = @common.path_join(
    proj_dir, "_build/native/release/build/rt/rt.core",
  )
  let stale_pkgs : Array[String] = []
  if !@sys.is_file(rt_core) {
    stale_pkgs.push("rt")
  }
  for c in chunks {
    let is_rewritten = match direct_plan {
      Some(p) => p.rewritten_chunks.contains(c)
      None => false
    }
    let pkg_rel = if is_rewritten { "_direct/\{c}" } else { c }
    let c_core = @common.path_join(
      proj_dir,
      "_build/native/release/build/\{pkg_rel}/\{c}.core",
    )
    if !@sys.is_file(c_core) ||
      @sys.file_mtime(c_core) < chunk_max_mbt_mtime(proj_dir, pkg_rel) {
      stale_pkgs.push(pkg_rel)
    }
  }
  if stale_pkgs.length() > 0 {
    println(
      "[split-build] Building \{stale_pkgs.length()} missing/stale .core files...",
    )
    let build_cmd : Array[String] = [
      "moon", "build", "--target", "native", "--release",
    ]
    for p in stale_pkgs {
      build_cmd.push(p)
    }
    let _ = @sys.run_cmd_checked(build_cmd, proj_dir)
  }

  let core_deps = @sys.resolve_core_deps("native")

  // Step 2: Compile every chunk independently to .o in parallel
  println(
    "[split-build] Compiling \{chunks.length()} chunks independently to .o ...",
  )
  let use_chunk_reg = orig_reg_preview.contains(".register_chunk(rt)")

  let chunk_objs : Array[String] = []
  let reg_chunks : Array[String] = []
  let all_funcs_list : Array[@common.ChunkFunc] = []
  let all_funcs_map : Map[String, @common.ChunkFunc] = Map([])
  let pending : Array[ChunkJob] = []
  let mut done = 0

  for c in chunks {
    let is_rewritten = match direct_plan {
      Some(p) => p.rewritten_chunks.contains(c)
      None => false
    }
    let pkg_rel = if is_rewritten { "_direct/\{c}" } else { c }
    let funcs_src = read_native_chunk_src(proj_dir, c)
    let parsed_funcs = @common.parse_chunk_funcs(funcs_src)
    if parsed_funcs.any(fn(f) { f.raises }) {
      @sys.die(
        "error: split native C ABI does not yet support raising MoonBit functions",
      )
    }
    let chunk_core = @common.path_join(
      proj_dir,
      "_build/native/release/build/\{pkg_rel}/\{c}.core",
    )
    let c_path = @common.path_join(split_dir, "\{c}.c")
    let o_path = @common.path_join(split_dir, "\{c}.o")
    if use_chunk_reg {
      if !@common.has_register_chunk(funcs_src) {
        done += 1
        continue
      }
      reg_chunks.push(c)
      let extra_exps : Array[String] = match direct_plan {
        Some(p) => p.extra_exports.get(c).unwrap_or([])
        None => []
      }
      let export_arg = if extra_exps.length() > 0 {
        "register_chunk:w2m_register_\{c}," +
        @common.join_strings(extra_exps, ",")
      } else {
        "register_chunk:w2m_register_\{c}"
      }
      if !args.direct_cross_chunk &&
        @sys.is_file(o_path) &&
        @sys.is_file(chunk_core) &&
        @sys.file_mtime(o_path) >= @sys.file_mtime(chunk_core) {
        chunk_objs.push(o_path)
        done += 1
        if done % 16 == 0 || done == chunks.length() {
          let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
          println("  compiled \{done}/\{chunks.length()} chunks (\{elapsed})")
        }
        continue
      }
      pending.push({
        cname: c,
        pkg_rel,
        chunk_core,
        c_path,
        o_path,
        export_arg,
        stage: 0,
      })
    } else {
      let funcs = @common.parse_chunk_funcs(funcs_src)
      for f in funcs {
        if !all_funcs_map.contains(f.name) {
          all_funcs_list.push(f)
        }
        all_funcs_map[f.name] = f
      }
      if funcs.length() == 0 {
        done += 1
        continue
      }
      if @sys.is_file(o_path) &&
        @sys.is_file(chunk_core) &&
        @sys.file_mtime(o_path) >= @sys.file_mtime(chunk_core) {
        chunk_objs.push(o_path)
        done += 1
        if done % 16 == 0 || done == chunks.length() {
          let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
          println("  compiled \{done}/\{chunks.length()} chunks (\{elapsed})")
        }
        continue
      }
      let exports : Array[String] = Array(capacity=funcs.length())
      for f in funcs {
        exports.push("\{f.name}:w2m_\{f.name}")
      }
      pending.push({
        cname: c,
        pkg_rel,
        chunk_core,
        c_path,
        o_path,
        export_arg: @common.join_strings(exports, ","),
        stage: 0,
      })
    }
  }

  let cpus = @sys.cpu_count()
  let workers = if cpus < 1 { 2 } else if cpus > 8 { 8 } else { cpus }
  let stage1_queue : Array[ChunkJob] = []
  let active : Map[Int64, ActiveProc] = Map([])
  let mut next_pending = 0
  let log_dir = @sys.mkdtemp("w2m_split_")

  while next_pending < pending.length() ||
        stage1_queue.length() > 0 ||
        active.length() > 0 {
    while active.length() < workers &&
          (stage1_queue.length() > 0 || next_pending < pending.length()) {
      let job = if stage1_queue.length() > 0 {
        match stage1_queue.pop() {
          Some(j) => j
          None => break
        }
      } else {
        let j = pending[next_pending]
        next_pending += 1
        j
      }
      let out_log = @common.path_join(log_dir, "\{job.cname}_s\{job.stage}.out")
      let err_log = @common.path_join(log_dir, "\{job.cname}_s\{job.stage}.err")
      let cmd : Array[String] = if job.stage == 0 {
        let a : Array[String] = [moonc, "link-core"]
        for d in core_deps {
          a.push(d)
        }
        a.push(rt_core)
        a.push(job.chunk_core)
        a.push("-main")
        a.push("\{mod_name}/\{job.pkg_rel}")
        a.push("-exported_functions")
        a.push(job.export_arg)
        a.push("-target")
        a.push("native")
        a.push("-o")
        a.push(job.c_path)
        a
      } else {
        let chunk_opt = if hot_chunk_set.contains(job.cname) {
          hot_opt
        } else {
          opt_level
        }
        [
          cc,
          "-c",
          chunk_opt,
          "-ffunction-sections",
          "-fdata-sections",
          "-fno-asynchronous-unwind-tables",
          "-fno-unwind-tables",
          "-I\{moon_include}",
          "-Dmoonbit_init=moonbit_init_\{job.cname}",
          "-Wno-everything",
          job.c_path,
          "-o",
          job.o_path,
        ]
      }
      let pid = @sys.spawn_cmd(cmd, "", out_log, err_log)
      if pid <= 0L {
        let _ = @sys.remove_dir_all(log_dir)
        @sys.die("error: failed to spawn process for \{job.cname}")
      }
      active[pid] = {
        job,
        out_log,
        err_log,
        cmd_preview: @sys.format_cmd_preview(cmd),
      }
    }

    if active.length() > 0 {
      let (pid, code) = @sys.wait_any()
      match active.get(pid) {
        Some(proc) => {
          active.remove(pid)
          if code != 0 {
            let out_s = @common.tail_string(@sys.read_text(proc.out_log), 1000)
            let err_s = @common.tail_string(@sys.read_text(proc.err_log), 1500)
            let _ = @sys.remove_dir_all(log_dir)
            println("Command failed (\{code}): \{proc.cmd_preview}")
            if out_s.length() > 0 {
              println("STDOUT:\n\{out_s}")
            }
            if err_s.length() > 0 {
              println("STDERR:\n\{err_s}")
            }
            @env.exit(1)
          }
          let _ = @sys.remove_file(proc.out_log)
          let _ = @sys.remove_file(proc.err_log)
          if proc.job.stage == 0 {
            proc.job.stage = 1
            stage1_queue.push(proc.job)
          } else {
            let _ = @sys.remove_file(proc.job.c_path)
            chunk_objs.push(proc.job.o_path)
            done += 1
            if done % 16 == 0 || done == chunks.length() {
              let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
              println(
                "  compiled \{done}/\{chunks.length()} chunks (\{elapsed})",
              )
            }
          }
        }
        None => ()
      }
    }
  }
  let _ = @sys.remove_dir_all(log_dir)

  // Step 3: Create lightweight boot_split/ (imports ONLY rt/, calls chunks via extern "C")
  let boot_split_dir = @common.path_join(proj_dir, "boot_split")
  let _ = @sys.mkdir_p(boot_split_dir)
  if @sys.write_text(
      @common.path_join(boot_split_dir, "moon.pkg"),
      @common.gen_boot_split_pkg(mod_name),
    ) !=
    0 {
    @sys.die("error: failed to write boot_split/moon.pkg")
  }
  if @sys.copy_file(
      @common.path_join(proj_dir, "boot/module.mbt"),
      @common.path_join(boot_split_dir, "module.mbt"),
    ) !=
    0 {
    @sys.die("error: failed to copy boot/module.mbt")
  }

  let orig_reg = orig_reg_preview
  let externs_src = if use_chunk_reg {
    @common.gen_boot_split_chunk_externs(reg_chunks)
  } else {
    @common.gen_boot_split_externs(all_funcs_list)
  }
  let new_reg = if use_chunk_reg {
    @common.rewrite_register_mbt_chunks(orig_reg)
  } else {
    @common.rewrite_register_mbt(orig_reg, all_funcs_map)
  }
  if @sys.write_text(
      @common.path_join(boot_split_dir, "externs.mbt"),
      externs_src,
    ) !=
    0 {
    @sys.die("error: failed to write boot_split/externs.mbt")
  }
  if @sys.write_text(@common.path_join(boot_split_dir, "register.mbt"), new_reg) !=
    0 {
    @sys.die("error: failed to write boot_split/register.mbt")
  }

  // Point cmd/boot/moon.pkg to boot_split
  if @sys.write_text(
      @common.path_join(proj_dir, "cmd/boot/moon.pkg"),
      @common.gen_cmd_boot_pkg(mod_name),
    ) !=
    0 {
    @sys.die("error: failed to write cmd/boot/moon.pkg")
  }

  // Step 4: Build cmd/boot + boot_split (.core -> C -> .o) — tiny, ZERO chunks!
  println(
    "[split-build] Building boot_split + cmd/boot (zero chunk .core imports)...",
  )
  let _ = @sys.run_cmd_checked(
    ["moon", "build", "--target", "native", "--release", "boot_split"],
    proj_dir,
  )
  // Ignore exit code here just like build_split_native.py (linking cmd/boot fails without chunk objs, but boot.core is produced)
  let _ = @sys.run_cmd(
    ["moon", "build", "--target", "native", "--release", "cmd/boot"],
    proj_dir,
  )

  let boot_split_core = @common.path_join(
    proj_dir, "_build/native/release/build/boot_split/boot_split.core",
  )
  let cmd_boot_core = @common.path_join(
    proj_dir, "_build/native/release/build/cmd/boot/boot.core",
  )
  let boot_main_c = @common.path_join(split_dir, "boot_main.c")
  let boot_main_o = @common.path_join(split_dir, "boot_main.o")
  let ffi_o = @common.path_join(split_dir, "ffi.o")

  let link_boot_cmd : Array[String] = [moonc, "link-core"]
  for d in core_deps {
    link_boot_cmd.push(d)
  }
  link_boot_cmd.push(rt_core)
  link_boot_cmd.push(boot_split_core)
  link_boot_cmd.push(cmd_boot_core)
  link_boot_cmd.push("-main")
  link_boot_cmd.push("\{mod_name}/cmd/boot")
  link_boot_cmd.push("-target")
  link_boot_cmd.push("native")
  link_boot_cmd.push("-o")
  link_boot_cmd.push(boot_main_c)
  let _ = @sys.run_cmd_checked(link_boot_cmd, "")

  let _ = @sys.run_cmd_checked(
    [
      cc,
      "-c",
      "-Os",
      "-ffunction-sections",
      "-fdata-sections",
      "-fno-asynchronous-unwind-tables",
      "-fno-unwind-tables",
      "-I\{moon_include}",
      "-Wno-everything",
      boot_main_c,
      "-o",
      boot_main_o,
    ],
    "",
  )
  let _ = @sys.run_cmd_checked(
    [
      cc,
      "-c",
      opt_level,
      "-I\{moon_include}",
      @common.path_join(proj_dir, "cmd/boot/ffi.c"),
      "-o",
      ffi_o,
    ],
    "",
  )

  // Step 4.5: Assemble and compile any embedded binary blobs (.incbin)
  let embed_objs = build_embedded_blobs(blobs, split_dir, cc)

  // Step 5: Link everything into the final native executable!
  println(
    "[split-build] Linking \{chunk_objs.length()} chunk objects into \{out_exe} ...",
  )
  let runtime_objs : Array[String] = []
  let rt_c_names = ["runtime.c", "env.c", "stdio.c", "utf.c"]
  for c_name in rt_c_names {
    let c_src = @common.path_join(moon_lib, "runtime/\{c_name}")
    if @sys.is_file(c_src) {
      let o_name = c_name.replace(old=".c", new=".o")
      let obj = @common.path_join(split_dir, o_name)
      if !@sys.is_file(obj) {
        let _ = @sys.run_cmd_checked(
          [cc, "-c", "-O2", "-I\{moon_include}", c_src, "-o", obj],
          "",
        )
      }
      runtime_objs.push(obj)
    }
  }
  let panic_c = @common.path_join(split_dir, "panic_stub.c")
  let panic_o = @common.path_join(split_dir, "panic_stub.o")
  if !@sys.is_file(panic_o) {
    let _ = @sys.write_text(panic_c, @common.gen_panic_stub_c())
    let _ = @sys.run_cmd_checked([cc, "-c", "-O2", panic_c, "-o", panic_o], "")
  }
  runtime_objs.push(panic_o)
  for prebuilt in ["simdutf.o", "moonbit_simdutf.o"] {
    let p_obj = @common.path_join(moon_lib, prebuilt)
    if @sys.is_file(p_obj) {
      runtime_objs.push(p_obj)
    }
  }

  chunk_objs.sort_by(fn(a, b) { a.compare(b) })
  let link_cmd : Array[String] = [cc]
  if args.is_static {
    link_cmd.push("-static")
  }
  let is_macos = @sys.is_dir("/System/Library")
  if is_macos {
    link_cmd.push("-Wl,-dead_strip")
    if args.strip {
      link_cmd.push("-Wl,-x")
    }
  } else {
    link_cmd.push("-Wl,--gc-sections")
    if args.strip {
      link_cmd.push("-Wl,-s")
    }
  }
  link_cmd.push(boot_main_o)
  link_cmd.push(ffi_o)
  for o in embed_objs {
    link_cmd.push(o)
  }
  for o in chunk_objs {
    link_cmd.push(o)
  }
  for o in runtime_objs {
    link_cmd.push(o)
  }
  link_cmd.push("-lpthread")
  link_cmd.push("-lm")
  link_cmd.push("-ldl")
  link_cmd.push("-lstdc++")
  link_cmd.push("-o")
  link_cmd.push(out_exe)

  let _ = @sys.run_cmd_checked(link_cmd, "")
  let total_elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
  println("[split-build] SUCCESS! Built \{out_exe} in \{total_elapsed}")
}
