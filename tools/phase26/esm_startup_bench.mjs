#!/usr/bin/env node
/**
 * Phase 26-E: ESM Startup & Generated Code Size Benchmark
 *
 * Compares split-ESM output modes produced by `tools/build_split_js`:
 *   - no-minify            (--no-minify)
 *   - minify               (--minify)
 *   - fast-minify          (--fast-minify)
 *   - fast-minify-hoisted  (--fast-minify --hoist-shared)
 *   - lazy-hoisted         (--lazy --fast-minify --hoist-shared)
 *   - bundle               (--bundle)
 */

import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { spawnSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, "../..");

export function measureDirJsSizes(dir) {
  let rawBytes = 0;
  let gzipBytes = 0;
  let jsFiles = 0;
  let sharedBytes = 0;
  const entries = fs.readdirSync(dir).sort();
  for (const name of entries) {
    if (!name.endsWith(".mjs") && !name.endsWith(".js")) continue;
    const full = path.join(dir, name);
    const buf = fs.readFileSync(full);
    rawBytes += buf.length;
    gzipBytes += zlib.gzipSync(buf, { level: 6 }).length;
    jsFiles += 1;
    if (name === "_shared.mjs") {
      sharedBytes = buf.length;
    }
  }
  return { jsFiles, rawBytes, gzipBytes, sharedBytes };
}

export function median(values) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 === 1
    ? sorted[mid]
    : (sorted[mid - 1] + sorted[mid]) / 2;
}

export function measureColdImport(splitDir, { runs = 3 } = {}) {
  const indexUrl = pathToFileURL(path.join(splitDir, "index.mjs")).href;
  const probeScript = `
    import { performance } from "node:perf_hooks";
    const t0 = performance.now();
    const mod = await import(${JSON.stringify(indexUrl)});
    const t1 = performance.now();
    const exportsList = Object.keys(mod).sort();
    const ok = typeof mod.registerAll === "function";
    console.log(JSON.stringify({
      ok,
      importMs: Number((t1 - t0).toFixed(3)),
      exports: exportsList,
      rssBytes: process.memoryUsage().rss,
      heapUsedBytes: process.memoryUsage().heapUsed,
    }));
  `;
  const samples = [];
  let last = null;
  for (let i = 0; i < runs; i++) {
    const res = spawnSync(process.execPath, ["--input-type=module", "-e", probeScript], {
      encoding: "utf8",
      timeout: 60000,
    });
    if (res.status !== 0) {
      throw new Error(
        `Cold import failed for ${splitDir} (status=${res.status}): ${res.stderr || res.stdout}`
      );
    }
    const parsed = JSON.parse(res.stdout.trim().split("\n").pop());
    if (!parsed.ok) {
      throw new Error(`Module ${splitDir}/index.mjs missing registerAll export`);
    }
    samples.push(parsed);
    last = parsed;
  }
  return {
    runs,
    importMsMedian: Number(median(samples.map((s) => s.importMs)).toFixed(3)),
    rssMiBMedian: Number((median(samples.map((s) => s.rssBytes)) / (1024 * 1024)).toFixed(2)),
    heapMiBMedian: Number((median(samples.map((s) => s.heapUsedBytes)) / (1024 * 1024)).toFixed(2)),
    exports: last ? last.exports : [],
  };
}

export const BENCH_MODES = [
  { id: "no-minify", flags: ["--no-minify"] },
  { id: "minify", flags: ["--minify"] },
  { id: "fast-minify", flags: ["--fast-minify"] },
  { id: "fast-minify-hoisted", flags: ["--fast-minify", "--hoist-shared"] },
  { id: "lazy-hoisted", flags: ["--lazy", "--fast-minify", "--hoist-shared"] },
  { id: "bundle", flags: ["--bundle"] },
];

export function runModeBench(projDir, outRoot, { modes = BENCH_MODES, runs = 3 } = {}) {
  const results = [];
  for (const mode of modes) {
    const outDir = path.join(outRoot, mode.id);
    fs.rmSync(outDir, { recursive: true, force: true });
    fs.mkdirSync(outDir, { recursive: true });
    const t0 = performance.now();
    const res = spawnSync(
      "moon",
      ["run", "tools/build_split_js", "--", projDir, outDir, ...mode.flags],
      {
        cwd: REPO_ROOT,
        encoding: "utf8",
        timeout: 300000,
      }
    );
    const buildMs = Number((performance.now() - t0).toFixed(2));
    if (res.status !== 0) {
      throw new Error(
        `build_split_js failed for mode=${mode.id}: ${res.stderr || res.stdout}`
      );
    }
    const sizes = measureDirJsSizes(outDir);
    const cold = measureColdImport(outDir, { runs });
    results.push({
      mode: mode.id,
      flags: mode.flags,
      buildMs,
      ...sizes,
      ...cold,
    });
  }
  const base = results[0];
  for (const r of results) {
    r.rawReductionPct = base
      ? Number((((base.rawBytes - r.rawBytes) / base.rawBytes) * 100).toFixed(2))
      : 0;
    r.gzipReductionPct = base
      ? Number((((base.gzipBytes - r.gzipBytes) / base.gzipBytes) * 100).toFixed(2))
      : 0;
    r.importSpeedup = base && r.importMsMedian > 0
      ? Number((base.importMsMedian / r.importMsMedian).toFixed(2))
      : 1;
  }
  return {
    schema: "unwasm-phase26-esm-startup-v1",
    nodeVersion: process.version,
    projectDir: projDir,
    runsPerMode: runs,
    modes: results,
  };
}

function main() {
  const args = process.argv.slice(2);
  let projDir = null;
  let outRoot = null;
  let runs = 3;
  let reportOut = null;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--project") projDir = args[++i];
    else if (args[i] === "--out-dir") outRoot = args[++i];
    else if (args[i] === "--runs") runs = Number(args[++i]);
    else if (args[i] === "--report") reportOut = args[++i];
  }
  if (!projDir || !outRoot) {
    console.error(
      "Usage: node tools/phase26/esm_startup_bench.mjs --project <projDir> --out-dir <outRoot> [--runs N] [--report file.json]"
    );
    process.exit(2);
  }
  const report = runModeBench(projDir, outRoot, { runs });
  if (reportOut) {
    fs.writeFileSync(reportOut, JSON.stringify(report, null, 2) + "\n");
  }
  console.log(JSON.stringify(report, null, 2));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main();
}
