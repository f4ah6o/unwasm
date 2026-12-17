///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/make_kwroot -- <initrd.bin> <out_dir> [--root-mb 4] [--data-mb 4]",
  )
}

///|
fn extract_busybox(initrd_path : String) -> Bytes {
  if !@sys.is_file(initrd_path) {
    @sys.die("error: initrd not found: \{initrd_path}")
  }
  let mut raw = @sys.read_file(initrd_path)
  if @common.is_gzip(raw) {
    let (code, decompressed, err) = @sys.run_cmd_bytes(
      ["gzip", "-dc", initrd_path],
      "",
    )
    if code != 0 {
      @sys.die("error: gzip -dc failed (\{code}): \{err}")
    }
    raw = decompressed
  }
  match @common.extract_cpio_entry(raw, ["bin/busybox", "./bin/busybox"]) {
    Some(bb) => bb
    None => @sys.die("error: bin/busybox not found inside \{initrd_path}")
  }
}

///|
fn main {
  let raw_args = @env.args()
  let cli_args : Array[String] = []
  for i = 1; i < raw_args.length(); i = i + 1 {
    cli_args.push(raw_args[i])
  }
  let args = match @common.parse_kwroot_args(cli_args) {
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

  let out_dir = @sys.abs_path(args.out_dir)
  let _ = @sys.mkdir_p(out_dir)
  let busybox = extract_busybox(@sys.abs_path(args.initrd))

  let root = @sys.mkdtemp("kwroot_")
  if root.length() == 0 {
    @sys.die("error: failed to create temporary staging directory")
  }

  let dirs = [
    "bin", "sbin", "usr/bin", "usr/local/bin", "usr/lib", "etc", "dev", "proc", "sys",
    "run", "tmp", "root", "mnt", "data",
  ]
  for d in dirs {
    let _ = @sys.mkdir_p(@common.path_join(root, d))
  }

  let bb_path = @common.path_join(root, "bin/busybox")
  if @sys.write_file(bb_path, busybox) != 0 {
    let _ = @sys.remove_dir_all(root)
    @sys.die("error: failed to write \{bb_path}")
  }
  let _ = @sys.chmod_exec(bb_path)

  let applets = [
    "sh", "ash", "ls", "cat", "echo", "uname", "mount", "umount", "df", "free", "ps",
    "id", "dd", "head", "tail", "printf", "hostname", "pwd", "mkdir", "rm", "cp",
    "mv", "grep", "sed", "awk", "sync", "touch", "chmod", "stat", "sha256sum", "wc",
  ]
  for app in applets {
    let _ = @sys.create_symlink(
      "busybox",
      @common.path_join(root, "bin/\{app}"),
    )
  }

  let _ = @sys.write_text(
    @common.path_join(root, "usr/lib/kw-distro"),
    "moonlinux\n",
  )
  let _ = @sys.write_text(
    @common.path_join(root, "usr/lib/kw-image"),
    "moonlinux-aot-0.1\n",
  )
  let _ = @sys.write_text(
    @common.path_join(root, "etc/os-release"),
    "NAME=\"MoonLinux AOT\"\nID=moonlinux\nVERSION_ID=\"0.1\"\nPRETTY_NAME=\"MoonLinux AOT (Pure MoonBit unwasm)\"\n",
  )
  let _ = @sys.write_text(
    @common.path_join(root, "etc/hostname"),
    "moon-linux\n",
  )

  let init_path = @common.path_join(root, "sbin/init")
  let _ = @sys.write_text(
    init_path, "#!/bin/sh\nexport PATH=/usr/local/bin:/usr/bin:/bin:/sbin\nhostname moon-linux\necho \"=== Booted MoonLinux AOT distro (LABEL=kwroot, pivot_root + overlayfs) ===\"\nexec /bin/sh\n",
  )
  let _ = @sys.chmod_exec(init_path)

  let vsock_cmds : Array[(String, Int32, String)] = [
    ("moon-info", 1002, "< /dev/null"),
    ("moon-crc32", 1001, ""),
    ("moon-echo", 1000, ""),
  ]
  for item in vsock_cmds {
    let (name, port, extra) = item
    let p = @common.path_join(root, "usr/local/bin/\{name}")
    let _ = @sys.write_text(
      p,
      "#!/bin/sh\nexec /usr/bin/kwbox vsock connect \{port} 2 \{extra}\n",
    )
    let _ = @sys.chmod_exec(p)
  }

  let disk_img = @common.path_join(out_dir, "disk.img")
  let root_bytes = args.root_mb.to_int64() * 1024L * 1024L
  if @sys.truncate_file(disk_img, root_bytes) != 0 {
    let _ = @sys.remove_dir_all(root)
    @sys.die("error: failed to allocate \{disk_img}")
  }
  let res1 = @sys.run_cmd(
    ["mke2fs", "-q", "-t", "ext4", "-L", "kwroot", "-d", root, disk_img],
    "",
  )
  let _ = @sys.remove_dir_all(root)
  if res1.code != 0 {
    println("mke2fs failed (\{res1.code}):\n\{res1.stderr}")
    @env.exit(1)
  }
  println("[make_kwroot] Built \{disk_img} (\{args.root_mb} MiB, LABEL=kwroot)")

  let data_img = @common.path_join(out_dir, "data.img")
  let data_bytes = args.data_mb.to_int64() * 1024L * 1024L
  if @sys.truncate_file(data_img, data_bytes) != 0 {
    @sys.die("error: failed to allocate \{data_img}")
  }
  let _ = @sys.run_cmd_checked(
    ["mke2fs", "-q", "-t", "ext4", "-L", "kwdata", data_img],
    "",
  )
  println("[make_kwroot] Built \{data_img} (\{args.data_mb} MiB, LABEL=kwdata)")
}
