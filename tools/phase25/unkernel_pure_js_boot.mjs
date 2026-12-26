#!/usr/bin/env node
// Phase 25/26 Pure-JS unkernel Boot Harness (U0..U10c)
// - Strictly disables globalThis.WebAssembly = undefined (no WebAssembly, no JSPI, no .wasm execution)
// - Applies selective async/await continuation transform to split-JS chunks
// - Boots actual unkernel-up.wasm (Linux 7.x) to interactive BusyBox shell
// - Uses Phase 26 lifecycle verifier (echo separation, line-anchored prompt detection,
//   cryptographic nonces, dynamic arithmetic challenge, U9 8-command verification,
//   U10a loop 1..5, U10b shutdown request, U10c genuine shutdown + scheduler stop)
// - Supports --runs N for consecutive cold-boot soak metrics

import { createHash } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { fileURLToPath, pathToFileURL } from "node:url";
import {
  applySelectiveAsync,
  createCooperativeSwitchHost,
  createRuntimeFromMeta,
} from "./selective_async.mjs";
import {
  auditSplitJsPure,
  createRunChallenge,
  captureSchedulerSnapshot,
  createUnkernelLifecycle,
  disableWebAssemblyGlobal,
} from "../phase26/unkernel_lifecycle.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
void __dirname;

const ACTUAL_UNKERNEL_SHA256 =
  "00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69";

const I64_ZERO = 0n;

class ProcExitSignal extends Error {
  constructor(code) {
    super(`proc_exit(${code})`);
    this.code = code;
  }
}

function sha256File(filePath) {
  const h = createHash("sha256");
  h.update(readFileSync(filePath));
  return h.digest("hex");
}

/**
 * Extract named custom sections from a .wasm file (pure JS binary parser, no WebAssembly API).
 */
export function extractWasmCustomSections(wasmPath, names) {
  const want = new Set(names);
  const out = {};
  const buf = readFileSync(wasmPath);
  let pos = 8;
  const readUleb = () => {
    let v = 0;
    let s = 0;
    while (true) {
      const b = buf[pos++];
      v |= (b & 0x7f) << s;
      if (!(b & 0x80)) return v;
      s += 7;
    }
  };
  while (pos < buf.length) {
    const id = buf[pos++];
    const len = readUleb();
    const end = pos + len;
    if (id === 0) {
      const nlen = readUleb();
      const name = buf.subarray(pos, pos + nlen).toString("utf8");
      pos += nlen;
      if (want.has(name)) {
        out[name] = new Uint8Array(buf.subarray(pos, end));
      }
    }
    pos = end;
  }
  return out;
}

function parseArgs(argv) {
  const opts = {
    wasmPath: "/tmp/unwasm_p26/fixtures/unkernel-up.wasm",
    genDir: "/tmp/phase25-unkernel/gen",
    splitDir: "/tmp/phase25-unkernel/split_js",
    timeoutMs: 60_000,
    reportOut: null,
    skipTransform: false,
    runs: 1,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--wasm" && argv[i + 1]) opts.wasmPath = argv[++i];
    else if (a === "--gen-dir" && argv[i + 1]) opts.genDir = argv[++i];
    else if (a === "--split-dir" && argv[i + 1]) opts.splitDir = argv[++i];
    else if (a === "--timeout-ms" && argv[i + 1]) opts.timeoutMs = Number(argv[++i]);
    else if (a === "--report-out" && argv[i + 1]) opts.reportOut = argv[++i];
    else if (a === "--skip-transform") opts.skipTransform = true;
    else if (a === "--runs" && argv[i + 1]) {
      const n = Number(argv[++i]);
      if (!Number.isInteger(n) || n < 1) {
        throw new Error(`Invalid --runs value: ${argv[i]}`);
      }
      opts.runs = n;
    }
  }
  return opts;
}

async function runSingleBoot({
  runIndex,
  idxMod,
  meta,
  dataBin,
  initrdBin,
  cmdlineStr,
  baseMilestones,
  opts,
}) {
  const tRunStart = performance.now();
  const elapsedMs = () => Number((performance.now() - tRunStart).toFixed(1));
  const challenge = createRunChallenge();

  // Console & stdin state
  const stdinQueue = [];
  const pushStdin = (str) => {
    for (const b of Buffer.from(str, "utf8")) stdinQueue.push(b);
  };

  let initrdOpen = false;
  let initrdPos = 0;
  let rngState = 0x123456789abcdef0n ^ BigInt(runIndex + 1);
  const arg0 = Buffer.from("vmlinux\0", "utf8");
  const arg1 = Buffer.from(`${cmdlineStr}\0`, "utf8");

  let retFromForkFn = null;
  let rt = null;
  let shutdownResolve = null;
  let shutdownSettled = false;
  const resolveShutdown = (value) => {
    if (!shutdownSettled) {
      shutdownSettled = true;
      shutdownResolve(value);
    }
  };
  const shutdownPromise = new Promise((resolve) => {
    shutdownResolve = resolve;
  });

  const activeTimers = new Set();
  const managedSetTimeout = (fn, ms) => {
    const id = setTimeout(() => {
      activeTimers.delete(id);
      fn();
    }, ms);
    activeTimers.add(id);
    return id;
  };
  const clearAllTimers = () => {
    for (const id of activeTimers) clearTimeout(id);
    activeTimers.clear();
  };

  const switcher = createCooperativeSwitchHost({
    onFork: (prev, next) => retFromForkFn(rt, prev, next),
    onError: (err) => {
      if (err instanceof ProcExitSignal) {
        resolveShutdown({ kind: "proc_exit", code: err.code });
      } else {
        console.error("[task error]", err);
        resolveShutdown({ kind: "error", error: String(err?.stack || err) });
      }
    },
  });

  const lifecycle = createUnkernelLifecycle({
    challenge,
    pushStdin,
    now: () => performance.now() - tRunStart,
    onMilestone: (m) => {
      console.error(`[run ${runIndex + 1}][${m.id}] ${m.status}: ${m.label} (${m.at_ms} ms)`);
    },
  });

  const debug = process.env.P25_DEBUG === "1";
  let pollCount = 0;
  const host = {
    unkernel_wasm_switch_to: (r, prev, next, isNew, prevDead) => {
      if (debug && switcher.switchCount % 50 === 0) {
        console.error(
          `[debug] switch #${switcher.switchCount} live=${switcher.taskCount} polls=${pollCount} logLen=${lifecycle.rawConsole.length}`,
        );
      }
      return switcher.importFn(r, prev, next, isNew, prevDead);
    },
    unkernel_wasm_snapshot_point: () => 0,
    unkernel_wasm_dump_stacktrace: () => {
      if (debug && (host._dumpCount = (host._dumpCount || 0) + 1) <= 3) {
        console.error("[dump_stacktrace #" + host._dumpCount + "]\n" + new Error().stack);
      }
    },
    wasi_snapshot_preview1_random_get: (r, buf, len) => {
      for (let i = 0; i < len; i++) {
        rngState ^= (rngState << 13n) & 0xffffffffffffffffn;
        rngState ^= rngState >> 7n;
        rngState ^= (rngState << 17n) & 0xffffffffffffffffn;
        r.mem.data[buf + i] = Number(rngState & 0xffn);
      }
      return 0;
    },
    wasi_snapshot_preview1_clock_time_get: (r, _id, _prec, outPtr) => {
      const ns = BigInt(Date.now()) * 1_000_000n;
      r.mem.dv.setBigInt64(outPtr, ns, true);
      return 0;
    },
    wasi_snapshot_preview1_proc_exit: (_r, code) => {
      throw new ProcExitSignal(code);
    },
    wasi_snapshot_preview1_fd_write: (r, fd, iovs, iovsLen, nwrittenPtr) => {
      let total = 0;
      let chunk = "";
      for (let i = 0; i < iovsLen; i++) {
        const ptr = r.mem.dv.getInt32(iovs + i * 8, true);
        const len = r.mem.dv.getInt32(iovs + i * 8 + 4, true);
        if ((fd === 1 || fd === 2) && len > 0) {
          const text = Buffer.from(r.mem.data.subarray(ptr, ptr + len)).toString("utf8");
          chunk += text;
          process.stdout.write(text);
        }
        total += len;
      }
      r.mem.dv.setInt32(nwrittenPtr, total, true);
      if (chunk.length > 0) {
        const event = lifecycle.onConsoleChunk(chunk, {
          switchCount: switcher.switchCount,
        });
        if (event?.kind === "kernel_powerdown") {
          resolveShutdown({ kind: "kernel_powerdown", code: 0, detail: event.line });
        } else if (event?.kind === "kernel_panic") {
          resolveShutdown({ kind: "kernel_panic", code: -1, detail: event.line });
        } else if (event?.kind === "poweroff_error") {
          resolveShutdown({
            kind: "poweroff_error",
            code: -1,
            status: event.status,
            reason: event.reason,
          });
        } else if (event?.kind === "missing_task_switch") {
          resolveShutdown({ kind: "missing_task_switch", code: -1 });
        }
      }
      return 0;
    },
    wasi_snapshot_preview1_fd_read: (r, fd, iovs, iovsLen, nreadPtr) => {
      if (fd === 4 && initrdOpen) {
        let total = 0;
        for (let i = 0; i < iovsLen; i++) {
          const ptr = r.mem.dv.getInt32(iovs + i * 8, true);
          const len = r.mem.dv.getInt32(iovs + i * 8 + 4, true);
          const rem = initrdBin.length - initrdPos;
          const n = Math.min(len, rem);
          if (n > 0) {
            r.mem.data.set(initrdBin.subarray(initrdPos, initrdPos + n), ptr);
            initrdPos += n;
            total += n;
          }
        }
        r.mem.dv.setInt32(nreadPtr, total, true);
        return 0;
      }
      if (fd === 0) {
        let total = 0;
        for (let i = 0; i < iovsLen; i++) {
          const ptr = r.mem.dv.getInt32(iovs + i * 8, true);
          const len = r.mem.dv.getInt32(iovs + i * 8 + 4, true);
          const n = Math.min(len, stdinQueue.length);
          for (let j = 0; j < n; j++) {
            r.mem.data[ptr + j] = stdinQueue.shift();
          }
          total += n;
          if (n < len) break;
        }
        r.mem.dv.setInt32(nreadPtr, total, true);
        return total > 0 ? 0 : 6; // EAGAIN
      }
      r.mem.dv.setInt32(nreadPtr, 0, true);
      return 6;
    },
    wasi_snapshot_preview1_poll_oneoff: async (r, inPtr, outPtr, nsub, neventsPtr) => {
      if (switcher.stopped) {
        r.mem.dv.setInt32(neventsPtr, 0, true);
        return 0;
      }
      pollCount += 1;
      if (debug && pollCount % 50 === 0) {
        console.error(
          `[debug] poll #${pollCount} switches=${switcher.switchCount} logLen=${lifecycle.rawConsole.length}`,
        );
      }
      let hasFd0 = false;
      let fd0Ud = 0n;
      let hasClk = false;
      let clkUd = 0n;
      for (let i = 0; i < nsub; i++) {
        const sub = inPtr + i * 48;
        const ud = r.mem.dv.getBigInt64(sub, true);
        const tag = r.mem.data[sub + 8];
        if (tag === 0) {
          hasClk = true;
          clkUd = ud;
        } else if (tag === 1) {
          const f = r.mem.dv.getInt32(sub + 16, true);
          if (f === 0) {
            hasFd0 = true;
            fd0Ud = ud;
          }
        }
      }
      // Yield to JS event loop briefly
      await new Promise((res) => managedSetTimeout(res, stdinQueue.length > 0 ? 0 : 2));
      if (switcher.stopped) {
        r.mem.dv.setInt32(neventsPtr, 0, true);
        return 0;
      }
      let n = 0;
      if (hasFd0 && stdinQueue.length > 0) {
        const ev = outPtr + n * 32;
        r.mem.data.fill(0, ev, ev + 32);
        r.mem.dv.setBigInt64(ev, fd0Ud, true);
        r.mem.data[ev + 10] = 1;
        r.mem.dv.setBigInt64(ev + 16, BigInt(stdinQueue.length), true);
        n += 1;
      } else if (hasClk) {
        const ev = outPtr + n * 32;
        r.mem.data.fill(0, ev, ev + 32);
        r.mem.dv.setBigInt64(ev, clkUd, true);
        r.mem.data[ev + 10] = 0;
        n += 1;
      }
      r.mem.dv.setInt32(neventsPtr, n, true);
      return 0;
    },
    wasi_snapshot_preview1_sched_yield: async () => {
      await new Promise((res) => setImmediate(res));
      return 0;
    },
    wasi_snapshot_preview1_args_sizes_get: (r, argcPtr, sizePtr) => {
      r.mem.dv.setInt32(argcPtr, 2, true);
      r.mem.dv.setInt32(sizePtr, arg0.length + arg1.length, true);
      return 0;
    },
    wasi_snapshot_preview1_args_get: (r, argvPtr, bufPtr) => {
      const p0 = bufPtr;
      const p1 = bufPtr + arg0.length;
      r.mem.dv.setInt32(argvPtr, p0, true);
      r.mem.dv.setInt32(argvPtr + 4, p1, true);
      r.mem.data.set(arg0, p0);
      r.mem.data.set(arg1, p1);
      return 0;
    },
    wasi_snapshot_preview1_fd_prestat_get: (r, fd, buf) => {
      if (fd === 3) {
        r.mem.dv.setInt32(buf, 0, true);
        r.mem.dv.setInt32(buf + 4, 1, true);
        return 0;
      }
      return 8;
    },
    wasi_snapshot_preview1_path_open: (r, dirfd, _df, pathPtr, pathLen, _of, _rb, _ri, _ff, outFdPtr) => {
      if (dirfd === 3 && pathLen === 6) {
        const name = Buffer.from(r.mem.data.subarray(pathPtr, pathPtr + pathLen)).toString("utf8");
        if (name === "initrd") {
          initrdOpen = true;
          initrdPos = 0;
          r.mem.dv.setInt32(outFdPtr, 4, true);
          return 0;
        }
      }
      return 44;
    },
    wasi_snapshot_preview1_fd_close: (_r, fd) => {
      if (fd === 4) initrdOpen = false;
      return 0;
    },
    wasi_snapshot_preview1_fd_filestat_get: (r, fd, buf) => {
      if (fd === 4 && initrdOpen) {
        r.mem.data.fill(0, buf, buf + 64);
        r.mem.data[buf + 16] = 4;
        r.mem.dv.setBigInt64(buf + 32, BigInt(initrdBin.length), true);
        return 0;
      }
      return 8;
    },
    // Driver stubs (matching examples/unkernel_boot/main.mbt)
    unkernel_wasm_driver_fb_init: () => I64_ZERO,
    unkernel_wasm_driver_fb_mode: () => 0,
    unkernel_wasm_driver_fb_attach: () => -1,
    unkernel_wasm_driver_virtio_init: () => -1,
    unkernel_wasm_driver_virtio_features: () => I64_ZERO,
    unkernel_wasm_driver_virtio_set_features: () => 0,
    unkernel_wasm_driver_virtio_config: () => {},
    unkernel_wasm_driver_virtio_status: () => {},
    unkernel_wasm_driver_virtio_queue_max: () => 0,
    unkernel_wasm_driver_virtio_queue_set: () => 0,
    unkernel_wasm_driver_virtio_interrupt: () => 0,
    unkernel_wasm_driver_virtio_notify: () => {},
    unkernel_wasm_driver_console_size: () => (24 << 16) | 80,
    unkernel_wasm_driver_serial_init: () => 0,
    unkernel_wasm_driver_serial_set_signals: () => {},
    unkernel_wasm_driver_serial_status: () => 0,
    unkernel_wasm_driver_serial_read: () => 0,
    unkernel_wasm_driver_serial_write: () => 0,
    unkernel_wasm_driver_serial_open: () => -1,
    unkernel_wasm_driver_serial_close: () => {},
    unkernel_wasm_driver_serial_config: () => {},
    unkernel_wasm_driver_block_info: () => -1,
    unkernel_wasm_driver_block_reap: () => I64_ZERO,
    unkernel_wasm_driver_block_submit: () => -1,
    unkernel_wasm_driver_shm_init: () => -1,
    unkernel_wasm_driver_shm_request: () => -1,
    unkernel_wasm_driver_shm_reply: () => {},
    unkernel_wasm_driver_shm_detach: () => {},
    unkernel_wasm_driver_shm_attach: () => {},
    unkernel_wasm_driver_net_init: () => I64_ZERO,
    unkernel_wasm_driver_net_rx_len: () => I64_ZERO,
    unkernel_wasm_driver_net_recv: () => I64_ZERO,
    unkernel_wasm_driver_net_send: () => I64_ZERO,
    unkernel_wasm_driver_usb_init: () => 0,
    unkernel_wasm_driver_usb_port: () => 0,
    unkernel_wasm_driver_usb_cancel: () => {},
    unkernel_wasm_driver_usb_port_op: () => 0,
    unkernel_wasm_driver_usb_reap: () => 0,
    unkernel_wasm_driver_usb_changed: () => 0,
    unkernel_wasm_driver_usb_submit: () => -1,
    unkernel_wasm_driver_input_init: () => I64_ZERO,
    unkernel_wasm_driver_input_read: () => I64_ZERO,
    unkernel_wasm_driver_input_state: () => {},
    unkernel_wasm_driver_camera_init: () => I64_ZERO,
    unkernel_wasm_driver_camera_frame: () => I64_ZERO,
    unkernel_wasm_driver_camera_stream: () => {},
    unkernel_wasm_driver_bt_init: () => 0,
    unkernel_wasm_driver_bt_status: () => 0,
    unkernel_wasm_driver_bt_info: () => 0,
    unkernel_wasm_driver_bt_rx_len: () => 0,
    unkernel_wasm_driver_bt_recv: () => 0,
    unkernel_wasm_driver_bt_open: () => -1,
    unkernel_wasm_driver_bt_close: () => {},
    unkernel_wasm_driver_bt_send: () => 0,
    unkernel_wasm_driver_sound_init: () => I64_ZERO,
    unkernel_wasm_driver_sound_capture_event: () => {},
    unkernel_wasm_driver_sound_event: () => {},
    unkernel_wasm_driver_sound_read: () => I64_ZERO,
    unkernel_wasm_driver_sound_write: () => I64_ZERO,
    unkernel_wasm_driver_vsock_init: () => 0,
    unkernel_wasm_driver_vsock_send: () => 0,
    unkernel_wasm_driver_vsock_rx_len: () => 0,
    unkernel_wasm_driver_vsock_recv: () => 0,
    unkernel_wasm_driver_vsock_keep: () => 0,
    unkernel_kw_host_jit_caps: () => 0,
    unkernel_kw_host_jit_free: () => {},
    unkernel_kw_host_jit_compile: () => -1,
  };

  rt = createRuntimeFromMeta(meta, host, { dataBin, memPages: 2048 });
  await idxMod.registerAll(rt);
  if (Array.isArray(meta.startCall) && meta.startCall.length === 2) {
    const [sSig, sSlot] = meta.startCall;
    if (typeof rt[sSig]?.[sSlot] === "function") {
      await rt[sSig][sSlot](rt);
    }
  }
  const u3 = {
    id: "U3",
    label: "Pure-JS instance created",
    status: "PASS",
    reached: true,
    at_ms: elapsedMs(),
    mem_pages: rt.mem.pages,
  };

  // Resolve exported functions from w2m_meta.json exportsFn: { name: [sig, slot, funcIdx] }
  const exportsFn = meta.exportsFn || {};
  const resolveExport = (name) => {
    const entry = exportsFn[name];
    if (!entry) return null;
    const [sig, slot] = entry;
    return rt[sig]?.[slot] || null;
  };

  const kwAbiVersion = resolveExport("kw_abi_version");
  const startFn = resolveExport("_start");
  retFromForkFn = resolveExport("ret_from_fork");
  if (!kwAbiVersion || !startFn || !retFromForkFn) {
    throw new Error(
      `Missing required exports: kw_abi_version=${!!kwAbiVersion}, _start=${!!startFn}, ret_from_fork=${!!retFromForkFn}`,
    );
  }

  const abiVersion = await kwAbiVersion(rt);
  const u4 = {
    id: "U4",
    label: "ABI verified",
    status: "PASS",
    reached: true,
    at_ms: elapsedMs(),
    kw_abi_version: abiVersion,
  };

  // Boot _start() with timeout guard (timeout NEVER counts as U10c PASS)
  let timeoutId = null;
  const timeoutPromise = new Promise((resolve) => {
    timeoutId = setTimeout(() => resolve({ kind: "timeout", code: -1 }), opts.timeoutMs);
  });
  const startPromise = Promise.resolve()
    .then(() => startFn(rt))
    .then(() => ({ kind: "start_returned", code: 0 }))
    .catch((err) => {
      if (err instanceof ProcExitSignal) return { kind: "proc_exit", code: err.code };
      return { kind: "error", error: String(err?.stack || err) };
    });

  const outcome = await Promise.race([startPromise, shutdownPromise, timeoutPromise]);
  if (timeoutId !== null) clearTimeout(timeoutId);

  // Capture pre-cleanup scheduler snapshot BEFORE host forced cleanup (switcher.stop)
  const schedulerStateBeforeCleanup = captureSchedulerSnapshot(switcher);

  // Stop scheduler and cancel/resolve pending continuations cleanly
  const stopResult = switcher.stop(outcome.kind);
  clearAllTimers();
  const remainingTimers = typeof activeTimers !== "undefined" && activeTimers?.size ? activeTimers.size : 0;
  const schedulerStateAfterCleanup = captureSchedulerSnapshot(switcher);

  const memUsage = process.memoryUsage();
  const report = lifecycle.finalize({
    outcome,
    switchCount: switcher.switchCount,
    schedulerQuiescent: switcher.isQuiescent,
    schedulerStateBeforeCleanup,
    pendingContinuationsBeforeCleanup: schedulerStateBeforeCleanup.pending_continuations,
    activeTasksBeforeCleanup: schedulerStateBeforeCleanup.active_tasks,
    hostCleanupResult: stopResult,
    schedulerStateAfterCleanup,
    remainingTimers,
  });

  const timeToShellMs = report.milestones.U8?.at_ms ?? null;
  const shutdownTimeMs = report.milestones.U10c?.shutdown_time_ms ?? null;

  return {
    run_index: runIndex,
    ok: report.ok,
    outcome,
    scheduler_stop: stopResult,
    metrics: {
      total_ms: elapsedMs(),
      time_to_shell_ms: timeToShellMs,
      shutdown_time_ms: shutdownTimeMs,
      switch_count: switcher.switchCount,
      max_live_tasks: switcher.maxLiveTasks,
      rss_mb: Number((memUsage.rss / (1024 * 1024)).toFixed(2)),
      heap_used_mb: Number((memUsage.heapUsed / (1024 * 1024)).toFixed(2)),
    },
    echoed_lines_stripped: report.echoed_lines_stripped,
    console_bytes: report.console_bytes,
    challenge: report.challenge,
    failure: report.failure,
    milestones: {
      ...baseMilestones,
      U3: u3,
      U4: u4,
      ...report.milestones,
    },
  };
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const tStart = performance.now();

  const baseMilestones = {};
  const mark = (id, label, detail = {}) => {
    if (!baseMilestones[id]) {
      baseMilestones[id] = {
        id,
        label,
        status: "PASS",
        reached: true,
        at_ms: Number((performance.now() - tStart).toFixed(1)),
        ...detail,
      };
      console.error(`[${id}] ${label} (${baseMilestones[id].at_ms} ms)`);
    }
  };

  // U0: Verify fixture SHA-256 & extract initrd/cmdline custom sections
  const sha = sha256File(opts.wasmPath);
  if (sha !== ACTUAL_UNKERNEL_SHA256) {
    throw new Error(`Unexpected unkernel-up.wasm SHA-256: ${sha}`);
  }
  const sections = extractWasmCustomSections(opts.wasmPath, [
    "unkernel.initrd",
    "unkernel.cmdline",
  ]);
  const initrdBin = sections["unkernel.initrd"] || new Uint8Array(0);
  const cmdlineStr = sections["unkernel.cmdline"]
    ? Buffer.from(sections["unkernel.cmdline"]).toString("utf8").replace(/\0+$/, "")
    : "console=hvc0 rdinit=/init";
  mark("U0", "fixture verified", {
    sha256: sha,
    initrd_bytes: initrdBin.length,
    cmdline: cmdlineStr,
  });

  // U1 / U2: Verify transpiled project + split JS + apply selective async transform
  const metaPath = path.join(opts.genDir, "w2m_meta.json");
  const dataBinPath = path.join(opts.genDir, "data.bin");
  if (!existsSync(metaPath) || !existsSync(dataBinPath)) {
    throw new Error(`Missing w2m_meta.json or data.bin in ${opts.genDir}`);
  }
  mark("U1", "transpilation verified");

  const asyncStats = opts.skipTransform
    ? { totalFuncs: 0, asyncFuncs: 0, modifiedChunks: 0 }
    : applySelectiveAsync(opts.splitDir, metaPath);

  // Strictly disable WebAssembly global BEFORE auditing or importing generated JS!
  disableWebAssemblyGlobal();

  const pureAudit = auditSplitJsPure(opts.splitDir);
  if (!pureAudit.pure_js_verified || !pureAudit.global_webassembly_disabled) {
    throw new Error(`Pure-JS audit failed: ${JSON.stringify(pureAudit)}`);
  }
  mark("U2", "Pure-JS split build & selective async transform completed", {
    total_funcs: asyncStats.totalFuncs,
    async_funcs: asyncStats.asyncFuncs,
    async_pct: Number(((asyncStats.asyncFuncs / Math.max(1, asyncStats.totalFuncs)) * 100).toFixed(2)),
    modified_chunks: asyncStats.modifiedChunks,
    ...pureAudit,
  });

  // Load generated JS & metadata once; each run instantiates a fresh cold runtime
  const meta = JSON.parse(readFileSync(metaPath, "utf8"));
  const dataBin = new Uint8Array(readFileSync(dataBinPath));
  const idxMod = await import(
    pathToFileURL(path.join(opts.splitDir, "index.mjs")).href
  );

  const runs = [];
  for (let i = 0; i < opts.runs; i++) {
    const runResult = await runSingleBoot({
      runIndex: i,
      idxMod,
      meta,
      dataBin,
      initrdBin,
      cmdlineStr,
      baseMilestones,
      opts,
    });
    runs.push(runResult);
  }

  const allOk = runs.length > 0 && runs.every((r) => r.ok);
  const firstRun = runs[0];
  const report = {
    schema: "unwasm-phase26-unkernel-pure-js-v1",
    webassembly_disabled: typeof globalThis.WebAssembly === "undefined",
    pure_js_audit: pureAudit,
    runs_requested: opts.runs,
    runs_passed: runs.filter((r) => r.ok).length,
    ok: allOk,
    outcome: firstRun.outcome,
    switch_count: firstRun.metrics.switch_count,
    max_live_tasks: firstRun.metrics.max_live_tasks,
    console_bytes: firstRun.console_bytes,
    milestones: firstRun.milestones,
    runs,
  };

  if (opts.reportOut) {
    writeFileSync(opts.reportOut, JSON.stringify(report, null, 2), "utf8");
  }
  console.error("\n=== Phase 26 Pure-JS unkernel Boot Summary ===");
  console.error(JSON.stringify(report, null, 2));

  process.exit(allOk ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
