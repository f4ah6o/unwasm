#!/usr/bin/env node
// Phase 23 Pure-JS unkernel boot probe (U0..U4).
// Verifies zero WebAssembly runtime dependency (globalThis.WebAssembly = undefined),
// scans generated JS for WebAssembly.* / .wasm references, and measures U0..U4 boot stages.

import { readFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { pathToFileURL } from "node:url";

export function auditPureJsNoWasm(jsPath) {
  const src = readFileSync(jsPath, "utf8");
  const wasmGlobalMatches = src.match(/\bWebAssembly\b/g) || [];
  const wasmExtMatches = src.match(/\.wasm\b/g) || [];
  return {
    js_path: jsPath,
    js_bytes: Buffer.byteLength(src, "utf8"),
    webassembly_refs: wasmGlobalMatches.length,
    dot_wasm_refs: wasmExtMatches.length,
    pure_js_verified: wasmGlobalMatches.length === 0 && wasmExtMatches.length === 0,
  };
}

function readCString(memBytes, ptr, maxLen = 256) {
  let end = ptr;
  const limit = Math.min(memBytes.length, ptr + maxLen);
  while (end < limit && memBytes[end] !== 0) end++;
  return Buffer.from(memBytes.subarray(ptr, end)).toString("utf8");
}

export async function runUnkernelPureJsProbe({ jsPath, dataBinPath }) {
  const audit = auditPureJsNoWasm(jsPath);
  if (!audit.pure_js_verified) {
    return {
      ok: false,
      error: `Non-pure-JS references found: WebAssembly=${audit.webassembly_refs}, .wasm=${audit.dot_wasm_refs}`,
      audit,
    };
  }

  // Strictly remove WebAssembly global to prove zero runtime dependency.
  const savedWebAssembly = globalThis.WebAssembly;
  Object.defineProperty(globalThis, "WebAssembly", {
    value: undefined,
    configurable: true,
    writable: true,
  });

  const stages = {
    u0_module_load_ms: null,
    u1_runtime_init_ms: null,
    u2_abi_version_ms: null,
    u3_linux_banner_ms: null,
    u4_start_entry_ms: null,
    u5_user_init: null,
    u5_reason:
      "Single-threaded Pure JS lacks stackful coroutine/JSPI task switching required by unkernel.wasm_switch_to",
  };
  const observed = {
    abi_version: null,
    linux_banner: null,
    host_calls: 0,
    console_bytes: 0,
    console_preview: "",
    u4_stop_reason: null,
  };

  try {
    const t0 = performance.now();
    const mod = await import(pathToFileURL(path.resolve(jsPath)).href + `?t=${Date.now()}`);
    const t1 = performance.now();
    stages.u0_module_load_ms = Number((t1 - t0).toFixed(3));

    const dataBin = dataBinPath ? new Uint8Array(readFileSync(dataBinPath)) : new Uint8Array(0);
    const t2 = performance.now();
    // Construct host import stub table (all 83 unkernel imports are no-op/minimal logging)
    const consoleChunks = [];
    const SWITCH_SENTINEL = "__UNWASM_U4_TASK_SWITCH_BOUNDARY__";
    let memData = null;

    const hostProxy = new Proxy(
      {},
      {
        get(_target, prop) {
          return (...args) => {
            observed.host_calls++;
            const name = String(prop);
            if (name.includes("switch_to")) {
              throw new Error(SWITCH_SENTINEL);
            }
            if (name.includes("console_write") && memData && args.length >= 3) {
              const ptr = args[1] >>> 0;
              const len = args[2] >>> 0;
              if (ptr + len <= memData.length) {
                observed.console_bytes += len;
                consoleChunks.push(Buffer.from(memData.subarray(ptr, ptr + len)).toString("utf8"));
              }
              return len | 0;
            }
            if (name.includes("clock") || name.includes("time")) {
              return 0n;
            }
            return 0;
          };
        },
      },
    );

    const inst = mod.create_instance
      ? mod.create_instance(hostProxy, dataBin)
      : mod.default?.create_instance?.(hostProxy, dataBin);
    const t3 = performance.now();
    stages.u1_runtime_init_ms = Number((t3 - t2).toFixed(3));

    if (!inst) {
      return {
        ok: false,
        error: "create_instance export not found in generated JS bundle",
        audit,
        stages,
        observed,
      };
    }

    memData = inst.mem?.data || inst.rt?.mem?.data || null;

    // U2: kw_abi_version
    const t4 = performance.now();
    if (typeof inst.kw_abi_version === "function") {
      observed.abi_version = inst.kw_abi_version();
    } else if (typeof mod.kw_abi_version === "function") {
      observed.abi_version = mod.kw_abi_version(inst);
    }
    const t5 = performance.now();
    stages.u2_abi_version_ms = Number((t5 - t4).toFixed(3));

    // U3: Read linux_banner from initialized linear memory if exported global exists
    const t6 = performance.now();
    const bannerAddr =
      typeof inst.linux_banner === "number"
        ? inst.linux_banner
        : typeof inst.rt?.g_linux_banner === "number"
          ? inst.rt.g_linux_banner
          : null;
    if (memData && bannerAddr !== null && bannerAddr > 0 && bannerAddr < memData.length) {
      observed.linux_banner = readCString(memData, bannerAddr, 256);
    }
    const t7 = performance.now();
    stages.u3_linux_banner_ms = Number((t7 - t6).toFixed(3));

    // U4: Invoke _start up to task-switch boundary (or clean return)
    const t8 = performance.now();
    try {
      if (typeof inst._start === "function") {
        inst._start();
        observed.u4_stop_reason = "returned";
      } else {
        observed.u4_stop_reason = "no_start_export";
      }
    } catch (err) {
      const msg = String(err?.message || err);
      if (msg.includes(SWITCH_SENTINEL)) {
        observed.u4_stop_reason = "reached_wasm_switch_to";
      } else {
        observed.u4_stop_reason = `trap_or_error: ${msg.slice(0, 160)}`;
      }
    }
    const t9 = performance.now();
    stages.u4_start_entry_ms = Number((t9 - t8).toFixed(3));
    observed.console_preview = consoleChunks.join("").slice(0, 200);

    return {
      ok: true,
      webassembly_disabled: typeof globalThis.WebAssembly === "undefined",
      audit,
      stages,
      observed,
    };
  } finally {
    Object.defineProperty(globalThis, "WebAssembly", {
      value: savedWebAssembly,
      configurable: true,
      writable: true,
    });
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const getArg = (f) => {
    const i = args.indexOf(f);
    return i >= 0 ? args[i + 1] : null;
  };
  const jsPath = getArg("--js");
  const dataBinPath = getArg("--data-bin");
  if (!jsPath) {
    console.error("Usage: node tools/phase23/unkernel_probe.mjs --js <bundle.js> [--data-bin <data.bin>]");
    process.exit(2);
  }
  const res = await runUnkernelPureJsProbe({ jsPath, dataBinPath });
  console.log(JSON.stringify(res, null, 2));
}
