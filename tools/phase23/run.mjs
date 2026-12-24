#!/usr/bin/env node
// Phase 23 unified benchmark runner (compiler transpile, MoonBit JS build, JS startup, microkernels).
// Never fabricates unmeasured metrics: unavailable runs emit `null` with an explicit `reason`.

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { collectEnvironment } from "./environment.mjs";
import { profileTranspile } from "./profile.mjs";
import { auditPureJsNoWasm } from "./unkernel_probe.mjs";

export function summarizeSamples(values) {
  const nums = values.filter((v) => typeof v === "number" && Number.isFinite(v));
  if (nums.length === 0) {
    return { n: 0, median: null, p95: null, min: null, max: null, samples: [] };
  }
  const sorted = [...nums].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  const median =
    sorted.length % 2 === 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
  const p95Idx = Math.min(sorted.length - 1, Math.ceil(sorted.length * 0.95) - 1);
  return {
    n: sorted.length,
    median: Number(median.toFixed(3)),
    p95: Number(sorted[p95Idx].toFixed(3)),
    min: Number(sorted[0].toFixed(3)),
    max: Number(sorted[sorted.length - 1].toFixed(3)),
    samples: nums.map((v) => Number(v.toFixed(3))),
  };
}

function measureMoonJsBuild(projectDir) {
  const t0 = performance.now();
  try {
    execFileSync("moon", ["build", "--target", "js", "--release"], {
      cwd: projectDir,
      stdio: ["ignore", "pipe", "pipe"],
      maxBuffer: 16 * 1024 * 1024,
    });
    const t1 = performance.now();
    // Locate emitted boot.js
    const bootJs = path.join(projectDir, "_build/js/release/build/boot/boot.js");
    let jsBytes = null;
    let pureJs = null;
    if (existsSync(bootJs)) {
      jsBytes = statSync(bootJs).size;
      pureJs = auditPureJsNoWasm(bootJs);
    }
    return {
      ok: true,
      wall_ms: Number((t1 - t0).toFixed(2)),
      boot_js_path: existsSync(bootJs) ? bootJs : null,
      boot_js_bytes: jsBytes,
      pure_js_audit: pureJs,
      reason: null,
    };
  } catch (err) {
    return {
      ok: false,
      wall_ms: null,
      boot_js_path: null,
      boot_js_bytes: null,
      pure_js_audit: null,
      reason: String(err?.stderr || err?.message || err).slice(0, 240),
    };
  }
}

function runWorkloadTranspile({
  name,
  wasmPath,
  unwasmBin,
  runs,
  extraArgs,
  enablePhaseProfile,
  runJsBuild = false,
  minDiskBytesForBuild = 1_500_000_000,
  availDiskBytes = null,
}) {
  if (!wasmPath || !existsSync(wasmPath)) {
    return {
      name,
      status: "skipped",
      reason: `Fixture not found: ${wasmPath}`,
      transpile_wall_ms: summarizeSamples([]),
      peak_rss_mb: summarizeSamples([]),
      generated_bytes: null,
      mbt_bytes: null,
      file_count: null,
      phases_ms: null,
      moon_js_build: { ok: false, wall_ms: null, boot_js_bytes: null, reason: "fixture_missing" },
    };
  }

  const wallSamples = [];
  const rssSamples = [];
  let lastRes = null;
  let jsBuildRes = { ok: false, wall_ms: null, boot_js_bytes: null, reason: "not_requested" };

  for (let r = 0; r < runs; r++) {
    const outDir = `/tmp/p23-run-${name}-${r}`;
    const keepForBuild = runJsBuild && r === runs - 1;
    const res = profileTranspile({
      unwasmBin,
      wasmPath,
      outDir,
      modName: `p23/${name}`,
      chunkSize: 250,
      extraArgs,
      enablePhaseProfile,
      keepOut: keepForBuild,
    });
    lastRes = res;
    if (res.exit_code !== 0) {
      rmSync(outDir, { recursive: true, force: true });
      return {
        name,
        status: "failed",
        reason: `unwasm exited with ${res.exit_code}: ${(res.stdout_tail || []).join(" | ")}`,
        transpile_wall_ms: summarizeSamples(wallSamples),
        peak_rss_mb: summarizeSamples(rssSamples),
        generated_bytes: null,
        mbt_bytes: null,
        file_count: null,
        phases_ms: null,
        moon_js_build: { ok: false, wall_ms: null, boot_js_bytes: null, reason: "transpile_failed" },
      };
    }
    wallSamples.push(res.wall_ms);
    rssSamples.push(res.maxrss_mb);

    if (keepForBuild) {
      if (availDiskBytes !== null && availDiskBytes < minDiskBytesForBuild) {
        jsBuildRes = {
          ok: false,
          wall_ms: null,
          boot_js_bytes: null,
          reason: `Insufficient disk on /tmp (${Math.round(availDiskBytes / 1e6)} MB avail < ${Math.round(minDiskBytesForBuild / 1e6)} MB required)`,
        };
      } else {
        jsBuildRes = measureMoonJsBuild(outDir);
      }
      rmSync(outDir, { recursive: true, force: true });
    }
  }

  let phasesMs = null;
  if (lastRes?.phase_profile?.transpile?.phases_ns) {
    phasesMs = { decode: Number((lastRes.phase_profile.decode_ns / 1e6).toFixed(2)) };
    for (const [k, v] of Object.entries(lastRes.phase_profile.transpile.phases_ns)) {
      phasesMs[k] = Number((v / 1e6).toFixed(2));
    }
  }

  return {
    name,
    status: "ok",
    reason: null,
    transpile_wall_ms: summarizeSamples(wallSamples),
    peak_rss_mb: summarizeSamples(rssSamples),
    generated_bytes: lastRes?.total_bytes ?? null,
    mbt_bytes: lastRes?.mbt_bytes ?? null,
    file_count: lastRes?.file_count ?? null,
    phases_ms: phasesMs,
    counts: lastRes?.phase_profile?.transpile?.counts ?? null,
    top_funcs: lastRes?.phase_profile?.transpile?.top_funcs?.slice(0, 10) ?? null,
    moon_js_build: jsBuildRes,
  };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const getArg = (flag, def = null) => {
    const i = args.indexOf(flag);
    return i >= 0 ? args[i + 1] : def;
  };
  const mode = getArg("--mode", "smoke");
  const runs = Number(getArg("--runs", mode === "full" ? "3" : "1"));
  const fixturesDir = getArg("--fixtures-dir", "/tmp/phase23-fixtures");
  const unwasmBin = getArg(
    "--bin",
    path.resolve("_build/native/release/build/cmd/main/main.exe"),
  );
  const outPath = getArg("--out", null);
  const noPhaseProfile = args.includes("--no-phase-profile");
  const includeDuckdb = args.includes("--include-duckdb") || mode === "full";
  const includeJsBuild = args.includes("--include-js-build") || mode === "full";

  const env = collectEnvironment(process.cwd(), fixturesDir);
  const availDisk = env.disk_tmp.available_bytes;

  const workloads = {};
  workloads.sqlite3 = runWorkloadTranspile({
    name: "sqlite3",
    wasmPath: path.join(fixturesDir, "sqlite3.wasm"),
    unwasmBin,
    runs,
    extraArgs: ["--max-control-depth", "1024"],
    enablePhaseProfile: !noPhaseProfile,
    runJsBuild: includeJsBuild,
    minDiskBytesForBuild: 500_000_000,
    availDiskBytes: availDisk,
  });

  workloads.unkernel = runWorkloadTranspile({
    name: "unkernel",
    wasmPath: path.join(fixturesDir, "unkernel-up.wasm"),
    unwasmBin,
    runs,
    extraArgs: ["--max-control-depth", "1024"],
    enablePhaseProfile: !noPhaseProfile,
    runJsBuild: includeJsBuild,
    minDiskBytesForBuild: 1_000_000_000,
    availDiskBytes: availDisk,
  });

  if (includeDuckdb) {
    workloads.duckdb_base = runWorkloadTranspile({
      name: "duckdb_base",
      wasmPath: path.join(fixturesDir, "duckdb-base.wasm"),
      unwasmBin,
      runs: mode === "full" ? Math.min(runs, 3) : 1,
      extraArgs: [],
      enablePhaseProfile: !noPhaseProfile,
      runJsBuild: includeJsBuild,
      minDiskBytesForBuild: 4_500_000_000,
      availDiskBytes: availDisk,
    });
  }

  const result = {
    schema: "unwasm-phase23-benchmark-v1",
    mode,
    runs,
    environment: env,
    workloads,
  };

  const jsonText = JSON.stringify(result, null, 2);
  if (outPath) {
    mkdirSync(path.dirname(path.resolve(outPath)), { recursive: true });
    writeFileSync(outPath, jsonText + "\n", "utf8");
    console.log(`Wrote Phase 23 benchmark JSON to ${outPath}`);
  } else {
    console.log(jsonText);
  }
}
