#!/usr/bin/env node
// Phase 23 environment & fixture metadata collector.
// Records OS, CPU, RAM, disk, MoonBit/Node/Git versions, and fixture SHA-256 digests.

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";

function runQuiet(cmd, args, cwd) {
  try {
    return execFileSync(cmd, args, {
      cwd,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
  } catch {
    return null;
  }
}

export function sha256File(filePath) {
  if (!existsSync(filePath)) return null;
  const h = createHash("sha256");
  h.update(readFileSync(filePath));
  return h.digest("hex");
}

export function inspectFixture(filePath) {
  if (!existsSync(filePath)) {
    return { path: filePath, present: false, bytes: null, sha256: null };
  }
  const st = statSync(filePath);
  return {
    path: filePath,
    present: true,
    bytes: st.size,
    sha256: sha256File(filePath),
  };
}

export function collectEnvironment(repoRoot, fixturesDir = null) {
  const cpus = os.cpus();
  const dfLine = runQuiet("df", ["-B1", "/tmp"], repoRoot);
  let tmpDisk = { total_bytes: null, available_bytes: null };
  if (dfLine) {
    const lines = dfLine.split("\n");
    if (lines.length >= 2) {
      const parts = lines[1].trim().split(/\s+/);
      if (parts.length >= 4) {
        tmpDisk = {
          total_bytes: Number(parts[1]) || null,
          available_bytes: Number(parts[3]) || null,
        };
      }
    }
  }

  const fixtures = {};
  if (fixturesDir) {
    for (const [key, fname] of [
      ["duckdb_base", "duckdb-base.wasm"],
      ["unkernel_up", "unkernel-up.wasm"],
      ["sqlite3", "sqlite3.wasm"],
    ]) {
      fixtures[key] = inspectFixture(path.join(fixturesDir, fname));
    }
  }

  return {
    schema: "unwasm-phase23-env-v1",
    timestamp_utc: new Date().toISOString(),
    os: {
      platform: os.platform(),
      release: os.release(),
      arch: os.arch(),
      uname: runQuiet("uname", ["-a"], repoRoot),
    },
    cpu: {
      model: cpus[0]?.model ?? null,
      logical_cores: cpus.length,
    },
    memory: {
      total_bytes: os.totalmem(),
      free_bytes: os.freemem(),
    },
    disk_tmp: tmpDisk,
    tools: {
      moon: runQuiet("moon", ["version"], repoRoot),
      moonc: runQuiet("moonc", ["-v"], repoRoot),
      node: process.version,
      git: runQuiet("git", ["--version"], repoRoot),
      python3: runQuiet("python3", ["--version"], repoRoot),
      gnu_time: existsSync("/usr/bin/time") ? "/usr/bin/time" : null,
    },
    git: {
      commit: runQuiet("git", ["rev-parse", "HEAD"], repoRoot),
      short_commit: runQuiet("git", ["rev-parse", "--short", "HEAD"], repoRoot),
      branch: runQuiet("git", ["rev-parse", "--abbrev-ref", "HEAD"], repoRoot),
      dirty: (runQuiet("git", ["status", "--porcelain"], repoRoot) || "").length > 0,
    },
    fixtures,
  };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const idx = process.argv.indexOf("--fixtures-dir");
  const fixturesDir = idx >= 0 ? process.argv[idx + 1] : null;
  console.log(JSON.stringify(collectEnvironment(process.cwd(), fixturesDir), null, 2));
}
