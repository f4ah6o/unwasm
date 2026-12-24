#!/usr/bin/env node
// Phase 23 compiler phase profiler wrapper.
// Measures wall time, user/sys CPU time, Peak RSS (via Python resource.getrusage),
// generated file count & total bytes, and parses `--profile-phases-out` JSON.

import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, rmSync } from "node:fs";
import path from "node:path";

const PY_MEASURE = `
import json, os, resource, shutil, subprocess, sys, time

cmd = json.loads(sys.argv[1])
out_dir = sys.argv[2]
keep_out = sys.argv[3] == "1"
if os.path.exists(out_dir):
    shutil.rmtree(out_dir, ignore_errors=True)
t0 = time.monotonic()
r0 = resource.getrusage(resource.RUSAGE_CHILDREN)
p = subprocess.run(cmd, capture_output=True, text=True)
t1 = time.monotonic()
r1 = resource.getrusage(resource.RUSAGE_CHILDREN)
file_count = 0
total_bytes = 0
mbt_bytes = 0
if os.path.isdir(out_dir):
    for root, _, files in os.walk(out_dir):
        for fn in files:
            fp = os.path.join(root, fn)
            sz = os.path.getsize(fp)
            file_count += 1
            total_bytes += sz
            if fn.endswith(".mbt"):
                mbt_bytes += sz
if not keep_out:
    shutil.rmtree(out_dir, ignore_errors=True)
print(json.dumps({
    "exit_code": p.returncode,
    "wall_ms": round((t1 - t0) * 1000.0, 2),
    "user_ms": round((r1.ru_utime - r0.ru_utime) * 1000.0, 2),
    "sys_ms": round((r1.ru_stime - r0.ru_stime) * 1000.0, 2),
    "maxrss_kb": r1.ru_maxrss,
    "maxrss_mb": round(r1.ru_maxrss / 1024.0, 2),
    "file_count": file_count,
    "total_bytes": total_bytes,
    "mbt_bytes": mbt_bytes,
    "stdout_tail": p.stdout.strip().splitlines()[-5:],
    "stderr_tail": p.stderr.strip().splitlines()[-5:],
}))
`;

export function profileTranspile({
  unwasmBin,
  wasmPath,
  outDir,
  modName = "p23/gen",
  chunkSize = 250,
  extraArgs = [],
  enablePhaseProfile = true,
  keepOut = false,
}) {
  const profPath = `${outDir}.profile.json`;
  if (existsSync(profPath)) rmSync(profPath, { force: true });

  const cmd = [unwasmBin, wasmPath, outDir, modName, String(chunkSize)];
  if (enablePhaseProfile) {
    cmd.push("--profile-phases-out", profPath);
  }
  cmd.push(...extraArgs);

  const raw = execFileSync(
    "python3",
    ["-c", PY_MEASURE, JSON.stringify(cmd), outDir, keepOut ? "1" : "0"],
    { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 },
  );
  const measured = JSON.parse(raw);

  let phaseProfile = null;
  if (enablePhaseProfile && existsSync(profPath)) {
    phaseProfile = JSON.parse(readFileSync(profPath, "utf8"));
    rmSync(profPath, { force: true });
  }

  return {
    ...measured,
    phase_profile: phaseProfile,
  };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const getArg = (flag, def = null) => {
    const i = args.indexOf(flag);
    return i >= 0 ? args[i + 1] : def;
  };
  const wasmPath = getArg("--wasm");
  const unwasmBin = getArg(
    "--bin",
    path.resolve("_build/native/release/build/cmd/main/main.exe"),
  );
  const outDir = getArg("--out-dir", "/tmp/p23-profile-tmp");
  const maxDepth = getArg("--max-control-depth", null);
  const noProf = args.includes("--no-phase-profile");
  if (!wasmPath) {
    console.error(
      "Usage: node tools/phase23/profile.mjs --wasm <file.wasm> [--bin <exe>] [--max-control-depth <n>] [--no-phase-profile]",
    );
    process.exit(2);
  }
  const extraArgs = maxDepth ? ["--max-control-depth", maxDepth] : [];
  const res = profileTranspile({
    unwasmBin,
    wasmPath,
    outDir,
    extraArgs,
    enablePhaseProfile: !noProf,
    keepOut: false,
  });
  console.log(JSON.stringify(res, null, 2));
}
