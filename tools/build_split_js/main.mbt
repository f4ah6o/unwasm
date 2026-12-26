///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/build_split_js -- <generated_project_dir> [output_dir] [--no-minify|--minify|--fast-minify] [--hoist-shared] [--bundle] [--lazy] [--override-slot <sig>:<slot>]",
  )
}

///|
struct JsChunkJob {
  cname : String
  chunk_core : String
  mjs_path : String
  export_arg : String
  num_funcs : Int32
}

///|
struct ActiveJsProc {
  job : JsChunkJob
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
fn read_js_chunk_src(proj_dir : String, cname : String) -> String {
  let sb = StringBuilder(capacity=4096)
  let common_p = @common.path_join(proj_dir, "\{cname}/funcs_common.mbt")
  if @sys.is_file(common_p) {
    sb.write_string(@sys.read_text(common_p))
    sb.write_char('\n')
  }
  let scalar_p = @common.path_join(proj_dir, "\{cname}/funcs_scalar.mbt")
  if @sys.is_file(scalar_p) {
    sb.write_string(@sys.read_text(scalar_p))
  } else {
    let funcs_p = @common.path_join(proj_dir, "\{cname}/funcs.mbt")
    if @sys.is_file(funcs_p) {
      sb.write_string(@sys.read_text(funcs_p))
    }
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
  let args = match @common.parse_js_build_args(cli_args) {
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

  let proj_dir = @sys.abs_path(args.project_dir)
  let split_dir = match args.output_dir {
    Some(d) => @sys.abs_path(d)
    None => @common.path_join(proj_dir, "_split_js")
  }
  let _ = @sys.mkdir_p(split_dir)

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
  println(
    "[split-js] Project: \{mod_name} (\{chunks.length()} chunks) -> \{split_dir}",
  )

  // Step 1: Build missing/stale JS .core files
  let t0 = @sys.now_ms()
  let rt_core = @common.path_join(
    proj_dir, "_build/js/release/build/rt/rt.core",
  )
  let stale_pkgs : Array[String] = []
  let mut rt_stale = !@sys.is_file(rt_core)
  if !rt_stale {
    let rt_core_mtime = @sys.file_mtime(rt_core)
    let rt_dir = @common.path_join(proj_dir, "rt")
    if @sys.is_dir(rt_dir) {
      for rf in @sys.list_dir(rt_dir) {
        if rf.has_suffix(".mbt") {
          let rpath = @common.path_join(rt_dir, rf)
          if @sys.file_mtime(rpath) > rt_core_mtime {
            rt_stale = true
            break
          }
        }
      }
    }
  }
  if rt_stale {
    stale_pkgs.push("rt")
  }
  for c in chunks {
    let c_core = @common.path_join(
      proj_dir,
      "_build/js/release/build/\{c}/\{c}.core",
    )
    if !@sys.is_file(c_core) ||
      @sys.file_mtime(c_core) < chunk_max_mbt_mtime(proj_dir, c) {
      stale_pkgs.push(c)
    }
  }
  if stale_pkgs.length() > 0 {
    println(
      "[split-js] Building \{stale_pkgs.length()} missing/stale JS .core files...",
    )
    let build_cmd : Array[String] = [
      "moon", "build", "--target", "js", "--release",
    ]
    for p in stale_pkgs {
      build_cmd.push(p)
    }
    let _ = @sys.run_cmd_checked(build_cmd, proj_dir)
  }

  let core_deps = @sys.resolve_core_deps("js")

  // Step 2: Compile every chunk independently to ESM .mjs in parallel
  println(
    "[split-js] Compiling \{chunks.length()} chunks independently to ESM .mjs ...",
  )
  let reg_mbt_path_early = @common.path_join(proj_dir, "boot/register.mbt")
  let use_chunk_reg = @sys.is_file(reg_mbt_path_early) &&
    @sys.read_text(reg_mbt_path_early).contains(".register_chunk(rt)")
  let rt_core_mtime_now = if @sys.is_file(rt_core) {
    @sys.file_mtime(rt_core)
  } else {
    0L
  }
  let mode_tag = if args.bundle {
    "bundle"
  } else if args.lazy_load {
    "lazy"
  } else {
    "split"
  }
  let cur_stamp = "mode=\{mode_tag};minify=\{args.minify};fast_minify=\{args.fast_minify};hoist_shared=\{args.hoist_shared};use_chunk_reg=\{use_chunk_reg};chunks=\{chunks.length()}\n"
  let stamp_path = @common.path_join(split_dir, ".unwasm_split_stamp")
  let stamp_changed = !@sys.is_file(stamp_path) ||
    @sys.read_text(stamp_path) != cur_stamp

  let built_chunks : Array[String] = []
  let mut total_funcs = 0
  let pending : Array[JsChunkJob] = []
  let mut done = 0

  for c in chunks {
    let funcs_src = read_js_chunk_src(proj_dir, c)
    let funcs = @common.parse_chunk_funcs(funcs_src)
    let expected = @common.split_lines(funcs_src).fold(init=0, fn(count, line) {
      if line.has_prefix("pub fn f_") {
        count + 1
      } else {
        count
      }
    })
    if funcs.length() != expected {
      @sys.die(
        "error: only parsed \{funcs.length()} of \{expected} generated functions in \{c}",
      )
    }
    let has_reg = use_chunk_reg && @common.has_register_chunk(funcs_src)
    if funcs.length() == 0 && !has_reg {
      done += 1
      continue
    }
    let chunk_core = @common.path_join(
      proj_dir,
      "_build/js/release/build/\{c}/\{c}.core",
    )
    let mjs_path = @common.path_join(split_dir, "\{c}.mjs")
    if !args.bundle &&
      !args.hoist_shared &&
      !stamp_changed &&
      @sys.is_file(mjs_path) &&
      @sys.is_file(chunk_core) &&
      @sys.file_mtime(mjs_path) >= @sys.file_mtime(chunk_core) &&
      @sys.file_mtime(mjs_path) >= rt_core_mtime_now {
      built_chunks.push(c)
      total_funcs += funcs.length()
      done += 1
      if done % 16 == 0 || done == chunks.length() {
        let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
        println("  compiled \{done}/\{chunks.length()} chunks (\{elapsed})")
      }
      continue
    }
    let export_arg = if has_reg {
      "register_chunk:register_chunk"
    } else {
      let exports : Array[String] = Array(capacity=funcs.length())
      for f in funcs {
        exports.push("\{f.name}:\{f.name}")
      }
      @common.join_strings(exports, ",")
    }
    pending.push({
      cname: c,
      chunk_core,
      mjs_path,
      export_arg,
      num_funcs: funcs.length(),
    })
  }

  let cpus = @sys.cpu_count()
  let workers = if cpus < 1 { 2 } else if cpus > 4 { 4 } else { cpus }
  let active : Map[Int64, ActiveJsProc] = Map([])
  let mut next_pending = 0
  let log_dir = @sys.mkdtemp("w2m_split_js_")

  while next_pending < pending.length() || active.length() > 0 {
    while active.length() < workers && next_pending < pending.length() {
      let job = pending[next_pending]
      next_pending += 1
      let out_log = @common.path_join(log_dir, "\{job.cname}.out")
      let err_log = @common.path_join(log_dir, "\{job.cname}.err")
      let cmd : Array[String] = [moonc, "link-core"]
      for d in core_deps {
        cmd.push(d)
      }
      cmd.push(rt_core)
      cmd.push(job.chunk_core)
      cmd.push("-main")
      cmd.push("\{mod_name}/\{job.cname}")
      cmd.push("-exported_functions")
      cmd.push(job.export_arg)
      cmd.push("-target")
      cmd.push("js")
      cmd.push("-js-format")
      cmd.push("esm")
      cmd.push("-o")
      cmd.push(job.mjs_path)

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
          if args.bundle || (args.hoist_shared && args.minify) {
            let raw_js = @sys.read_text(proc.job.mjs_path)
            let pre_js = @common.minify_js_chunk_for_bundle(raw_js)
            if @sys.write_text(proc.job.mjs_path, pre_js) != 0 {
              let _ = @sys.remove_dir_all(log_dir)
              @sys.die(
                "error: failed to write pre-minified \{proc.job.mjs_path}",
              )
            }
          } else if args.minify {
            let raw_js = @sys.read_text(proc.job.mjs_path)
            let min_js = if args.fast_minify {
              @common.minify_js_chunk_fast(raw_js)
            } else {
              @common.minify_js_chunk(raw_js)
            }
            if @sys.write_text(proc.job.mjs_path, min_js) != 0 {
              let _ = @sys.remove_dir_all(log_dir)
              @sys.die("error: failed to write minified \{proc.job.mjs_path}")
            }
          }
          built_chunks.push(proc.job.cname)
          total_funcs += proc.job.num_funcs
          done += 1
          if done % 16 == 0 || done == chunks.length() {
            let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
            println("  compiled \{done}/\{chunks.length()} chunks (\{elapsed})")
          }
        }
        None => ()
      }
    }
  }
  let _ = @sys.remove_dir_all(log_dir)
  let _ = @sys.write_text(stamp_path, cur_stamp)
  built_chunks.sort_by(fn(a, b) { a.compare(b) })

  if args.hoist_shared && !args.bundle && built_chunks.length() >= 2 {
    let chunk_sources : Array[String] = Array(capacity=built_chunks.length())
    for c in built_chunks {
      let mjs_path = @common.path_join(split_dir, "\{c}.mjs")
      chunk_sources.push(@sys.read_text(mjs_path))
    }
    let hoisted = @common.hoist_shared_split_chunks(chunk_sources)
    let (final_shared, final_chunks) = if args.minify {
      @common.finalize_hoisted_split_chunks(
        hoisted.shared_code,
        hoisted.chunks,
        run_builtin_alias=!args.fast_minify,
        run_merge_let=true,
      )
    } else {
      (hoisted.shared_code, hoisted.chunks)
    }
    let shared_path = @common.path_join(split_dir, "_shared.mjs")
    if hoisted.hoisted_decls > 0 {
      if @sys.write_text(shared_path, final_shared) != 0 {
        @sys.die("error: failed to write \{shared_path}")
      }
      for ci = 0; ci < built_chunks.length(); ci = ci + 1 {
        let mjs_path = @common.path_join(split_dir, "\{built_chunks[ci]}.mjs")
        if @sys.write_text(mjs_path, final_chunks[ci]) != 0 {
          @sys.die("error: failed to write hoisted chunk \{mjs_path}")
        }
      }
      println(
        "[split-js] Hoisted \{hoisted.hoisted_decls} shared helpers into _shared.mjs (pre-mangle saved \{hoisted.bytes_saved} bytes)",
      )
    } else {
      if @sys.is_file(shared_path) {
        let _ = @sys.remove_file(shared_path)
      }
      if args.minify {
        for ci = 0; ci < built_chunks.length(); ci = ci + 1 {
          let mjs_path = @common.path_join(split_dir, "\{built_chunks[ci]}.mjs")
          if @sys.write_text(mjs_path, final_chunks[ci]) != 0 {
            @sys.die("error: failed to write finalized chunk \{mjs_path}")
          }
        }
      }
      println(
        "[split-js] No shared helpers met hoist cost-model threshold; kept chunks unhoisted",
      )
    }
  } else if args.hoist_shared && !args.bundle && args.minify {
    let shared_path = @common.path_join(split_dir, "_shared.mjs")
    if @sys.is_file(shared_path) {
      let _ = @sys.remove_file(shared_path)
    }
    let chunk_sources : Array[String] = Array(capacity=built_chunks.length())
    for c in built_chunks {
      let mjs_path = @common.path_join(split_dir, "\{c}.mjs")
      chunk_sources.push(@sys.read_text(mjs_path))
    }
    let (_, final_chunks) = @common.finalize_hoisted_split_chunks(
      "",
      chunk_sources,
      run_builtin_alias=!args.fast_minify,
      run_merge_let=true,
    )
    for ci = 0; ci < built_chunks.length(); ci = ci + 1 {
      let mjs_path = @common.path_join(split_dir, "\{built_chunks[ci]}.mjs")
      if @sys.write_text(mjs_path, final_chunks[ci]) != 0 {
        @sys.die("error: failed to write finalized chunk \{mjs_path}")
      }
    }
  } else if !args.bundle {
    let shared_path = @common.path_join(split_dir, "_shared.mjs")
    if @sys.is_file(shared_path) {
      let _ = @sys.remove_file(shared_path)
    }
  }

  // Step 3: Either bundle all chunks into a single devirtualized ESM module,
  // or generate the split-ESM registerAll(rt) entrypoint.
  if args.bundle {
    println(
      "[split-js] Bundling \{built_chunks.length()} chunks with static call devirtualization...",
    )
    let preminified : Array[String] = Array(capacity=built_chunks.length())
    for c in built_chunks {
      let mjs_path = @common.path_join(split_dir, "\{c}.mjs")
      preminified.push(@sys.read_text(mjs_path))
      let _ = @sys.remove_file(mjs_path)
      let dts_path = @common.path_join(split_dir, "\{c}.d.ts")
      if @sys.is_file(dts_path) {
        let _ = @sys.remove_file(dts_path)
      }
    }
    let reg_mbt_path = @common.path_join(proj_dir, "boot/register.mbt")
    let orig_reg = if @sys.is_file(reg_mbt_path) {
      @sys.read_text(reg_mbt_path)
    } else {
      ""
    }
    let meta_path = @common.path_join(proj_dir, "w2m_meta.json")
    let meta_opt : String? = if @sys.is_file(meta_path) {
      Some(@sys.read_text(meta_path))
    } else {
      None
    }
    let merged_override_slots : Array[String] = args.override_slots.copy()
    let auto_overrides = @common.collect_override_slots(orig_reg, meta_opt)
    auto_overrides.each(fn(k, _v) { merged_override_slots.push(k) })
    let res = @common.bundle_js_chunks(
      preminified,
      merged_override_slots,
      args.minify,
      chunk_names=built_chunks,
      orig_reg_mbt=orig_reg,
    )
    let index_path = @common.path_join(split_dir, "index.mjs")
    if @sys.write_text(index_path, res.code) != 0 {
      @sys.die("error: failed to write \{index_path}")
    }
    let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
    println(
      "[split-js] SUCCESS! Bundled \{built_chunks.length()} chunks (\{total_funcs} funcs, \{res.deduped_decls} deduped decls, \{res.devirtualized_calls} devirtualized calls, \{res.registered_slots} slots) in \{elapsed} -> \{index_path}",
    )
  } else if args.lazy_load {
    let reg_mbt_path = @common.path_join(proj_dir, "boot/register.mbt")
    let meta_path = @common.path_join(proj_dir, "w2m_meta.json")
    let meta_opt : String? = if @sys.is_file(meta_path) {
      Some(@sys.read_text(meta_path))
    } else {
      None
    }
    let orig_reg = if @sys.is_file(reg_mbt_path) {
      @sys.read_text(reg_mbt_path)
    } else {
      ""
    }
    let (index_js, n_assigns) = @common.gen_lazy_register_js(
      orig_reg, built_chunks, meta_opt,
    )
    let index_path = @common.path_join(split_dir, "index.mjs")
    if @sys.write_text(index_path, index_js) != 0 {
      @sys.die("error: failed to write \{index_path}")
    }
    let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
    println(
      "[split-js] SUCCESS! Generated \{built_chunks.length()} lazy ESM chunks (\{total_funcs} funcs, \{n_assigns} lazy entries) in \{elapsed} -> \{index_path}",
    )
  } else {
    let reg_mbt_path = @common.path_join(proj_dir, "boot/register.mbt")
    let elapsed = @common.format_elapsed_ms(@sys.now_ms() - t0)
    if @sys.is_file(reg_mbt_path) {
      let orig_reg = @sys.read_text(reg_mbt_path)
      let (index_js, n_assigns) = @common.gen_register_js(
        orig_reg, built_chunks,
      )
      let index_path = @common.path_join(split_dir, "index.mjs")
      if @sys.write_text(index_path, index_js) != 0 {
        @sys.die("error: failed to write \{index_path}")
      }
      println(
        "[split-js] SUCCESS! Generated \{built_chunks.length()} ESM chunks (\{total_funcs} funcs, \{n_assigns} registrations) in \{elapsed} -> \{index_path}",
      )
    } else {
      println(
        "[split-js] SUCCESS! Generated \{built_chunks.length()} ESM chunks (\{total_funcs} funcs) in \{elapsed}",
      )
    }
  }
}
