#!/usr/bin/env node
// Phase 23 compiler phase profiler wrapper.
// Measures wall time, user/sys CPU time, platform-normalized Peak RSS (via Python resource.getrusage),
// generated file count & total bytes, and parses `--profile-phases-out` JSON.
// Enforces strict per-invocation temporary directory isolation (never deletes pre-existing user dirs).

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const PY_MEASURE = `
import json, os, resource, shutil, subprocess, sys, time

cmd = json.loads(sys.argv[1])
out_dir = sys.argv[2]
keep_out = sys.argv[3] == "1"
clean_owned = sys.argv[4] == "1"
if clean_owned and os.path.exists(out_dir):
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
if clean_owned and not keep_out:
    shutil.rmtree(out_dir, ignore_errors=True)
print(json.dumps({
    "exit_code": p.returncode,
    "wall_ms": round((t1 - t0) * 1000.0, 2),
    "user_ms": round((r1.ru_utime - r0.ru_utime) * 1000.0, 2),
    "sys_ms": round((r1.ru_stime - r0.ru_stime) * 1000.0, 2),
    "raw_maxrss": r1.ru_maxrss,
    "python_platform": sys.platform,
    "file_count": file_count,
    "total_bytes": total_bytes,
    "mbt_bytes": mbt_bytes,
    "stdout_tail": p.stdout.strip().splitlines()[-5:],
    "stderr_tail": p.stderr.strip().splitlines()[-5:],
}))
`;

/**
 * Normalize `resource.getrusage().ru_maxrss` to bytes and MiB without guessing unknown platforms.
 * - Linux (`linux`, `linux2`): KiB -> bytes (* 1024)
 * - macOS (`darwin`): bytes -> bytes (* 1)
 * - Unknown platforms: returns `null` for bytes/MiB and `source_unit: "unknown"`.
 */
export function normalizeMaxRss(rawMaxRss, platform = process.platform) {
  const plat = String(platform || "").toLowerCase();
  const validNum = typeof rawMaxRss === "number" && Number.isFinite(rawMaxRss) && rawMaxRss >= 0;
  if (plat === "linux" || plat === "linux2") {
    const bytes = validNum ? Math.round(rawMaxRss * 1024) : null;
    const mib = bytes !== null ? Number((bytes / (1024 * 1024)).toFixed(3)) : null;
    return {
      raw_maxrss: validNum ? rawMaxRss : null,
      maxrss_bytes: bytes,
      maxrss_mib: mib,
      maxrss_mb: mib,
      source_unit: "KiB",
      platform: plat,
    };
  }
  if (plat === "darwin") {
    const bytes = validNum ? Math.round(rawMaxRss) : null;
    const mib = bytes !== null ? Number((bytes / (1024 * 1024)).toFixed(3)) : null;
    return {
      raw_maxrss: validNum ? rawMaxRss : null,
      maxrss_bytes: bytes,
      maxrss_mib: mib,
      maxrss_mb: mib,
      source_unit: "bytes",
      platform: plat,
    };
  }
  return {
    raw_maxrss: validNum ? rawMaxRss : null,
    maxrss_bytes: null,
    maxrss_mib: null,
    maxrss_mb: null,
    source_unit: "unknown",
    platform: plat || "unknown",
  };
}

export function profileTranspile({
  unwasmBin,
  wasmPath,
  outDir = null,
  workDir = null,
  modName = "p23/gen",
  chunkSize = 250,
  extraArgs = [],
  enablePhaseProfile = true,
  keepOut = false,
}) {
  const baseWorkDir = workDir ? path.resolve(workDir) : os.tmpdir();
  mkdirSync(baseWorkDir, { recursive: true });
  const tempRoot = mkdtempSync(path.join(baseWorkDir, "unwasm-p23-prof-"));
  const ownedOutDir = !outDir;
  const effectiveOutDir = outDir ? path.resolve(outDir) : path.join(tempRoot, "out");
  const profPath = path.join(tempRoot, "phase-profile.json");

  try {
    const cmd = [unwasmBin, wasmPath, effectiveOutDir, modName, String(chunkSize)];
    if (enablePhaseProfile) {
      cmd.push("--profile-phases-out", profPath);
    }
    cmd.push(...extraArgs);

    const raw = execFileSync(
      "python3",
      [
        "-c",
        PY_MEASURE,
        JSON.stringify(cmd),
        effectiveOutDir,
        keepOut ? "1" : "0",
        ownedOutDir ? "1" : "0",
      ],
      { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 },
    );
    const measured = JSON.parse(raw);
    const rss = normalizeMaxRss(measured.raw_maxrss, measured.python_platform || process.platform);

    let phaseProfile = null;
    if (enablePhaseProfile && existsSync(profPath)) {
      phaseProfile = JSON.parse(readFileSync(profPath, "utf8"));
    }

    return {
      exit_code: measured.exit_code,
      wall_ms: measured.wall_ms,
      user_ms: measured.user_ms,
      sys_ms: measured.sys_ms,
      raw_maxrss: rss.raw_maxrss,
      maxrss_bytes: rss.maxrss_bytes,
      maxrss_mib: rss.maxrss_mib,
      maxrss_mb: rss.maxrss_mb,
      source_unit: rss.source_unit,
      platform: rss.platform,
      file_count: measured.file_count,
      total_bytes: measured.total_bytes,
      mbt_bytes: measured.mbt_bytes,
      stdout_tail: measured.stdout_tail,
      stderr_tail: measured.stderr_tail,
      out_dir: keepOut ? effectiveOutDir : null,
      phase_profile: phaseProfile,
    };
  } finally {
    // Only delete the tempRoot we created; if keepOut && ownedOutDir, caller keeps effectiveOutDir inside tempRoot
    if (!keepOut || !ownedOutDir) {
      rmSync(tempRoot, { recursive: true, force: true });
    } else if (existsSync(profPath)) {
      rmSync(profPath, { force: true });
    }
  }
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
  const outDir = getArg("--out-dir", null);
  const workDir = getArg("--work-dir", null);
  const maxDepth = getArg("--max-control-depth", null);
  const noProf = args.includes("--no-phase-profile");
  const keepOut = args.includes("--keep-out");
  if (!wasmPath) {
    console.error(
      "Usage: node tools/phase23/profile.mjs --wasm <file.wasm> [--bin <exe>] [--work-dir <dir>] [--out-dir <dir>] [--max-control-depth <n>] [--no-phase-profile] [--keep-out]",
    );
    process.exit(2);
  }
  const extraArgs = maxDepth ? ["--max-control-depth", maxDepth] : [];
  const res = profileTranspile({
    unwasmBin,
    wasmPath,
    outDir,
    workDir,
    extraArgs,
    enablePhaseProfile: !noProf,
    keepOut,
  });
  console.log(JSON.stringify(res, null, 2));
  if (res.exit_code !== 0) {
    process.exit(res.exit_code || 1);
  }
}
