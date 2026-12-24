#!/usr/bin/env node
// Phase 23/24 Pure-JS unkernel boot probe (unified U0..U8 milestone schema).
// - Verifies zero WebAssembly runtime dependency (globalThis.WebAssembly = undefined)
//   and records Pure-JS proof separately from kernel boot milestones.
// - Never reports false-positive success: missing create_instance, invalid instance,
//   missing _start, unexpected trap/JS error, or unexpected normal return of _start
//   all produce `ok: false` and non-zero CLI exit code.
// - Distinguishes expected task-switch boundary via a private non-spoofable Error subclass
//   created strictly inside the probe (not substring matching).
// - Distinguishes actual unkernel fixture (SHA-256 verified) from synthetic fixtures.
// - Never records durations or success values on unexecuted milestones.

import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { pathToFileURL } from "node:url";

export const ACTUAL_UNKERNEL_SHA256 =
  "00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69";

// Private token preventing guest/user code from spoofing the task-switch boundary.
const SWITCH_TOKEN = Symbol("unwasm.unkernel.expected_task_switch_boundary");

class ExpectedTaskSwitchBoundaryError extends Error {
  constructor(importName, args) {
    super(`Expected task-switch boundary reached at ${importName}`);
    this.name = "ExpectedTaskSwitchBoundaryError";
    this[SWITCH_TOKEN] = true;
    this.importName = importName;
    this.args = args;
  }
}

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

function sha256File(filePath) {
  const h = createHash("sha256");
  h.update(readFileSync(filePath));
  return h.digest("hex");
}

function readCString(memBytes, ptr, maxLen = 256) {
  let end = ptr;
  const limit = Math.min(memBytes.length, ptr + maxLen);
  while (end < limit && memBytes[end] !== 0) end++;
  return Buffer.from(memBytes.subarray(ptr, end)).toString("utf8");
}

function makeUnreachedMilestone(id, label, reason) {
  return {
    id,
    label,
    reached: false,
    duration_ms: null,
    reason,
  };
}

function makeReachedMilestone(id, label, durationMs, detail = null) {
  return {
    id,
    label,
    reached: true,
    duration_ms: durationMs === null ? null : Number(durationMs.toFixed(3)),
    reason: null,
    ...(detail ? { detail } : {}),
  };
}

function highestReachedMilestone(milestones) {
  let highest = null;
  for (const key of ["U0", "U1", "U2", "U3", "U4", "U5", "U6", "U7", "U8"]) {
    if (milestones[key]?.reached) {
      highest = key;
    } else {
      break;
    }
  }
  return highest;
}

export async function runUnkernelPureJsProbe({
  jsPath,
  dataBinPath = null,
  wasmPath = null,
  fixtureSha256 = null,
  fixtureKind = null,
  transpilationVerified = null,
}) {
  const milestones = {
    U0: makeUnreachedMilestone("U0", "fixture verified", "not_executed"),
    U1: makeUnreachedMilestone("U1", "transpilation completed", "not_executed"),
    U2: makeUnreachedMilestone("U2", "MoonBit JS build completed", "not_executed"),
    U3: makeUnreachedMilestone("U3", "generated JS initialized", "not_executed"),
    U4: makeUnreachedMilestone("U4", "kernel entry reached", "not_executed"),
    U5: makeUnreachedMilestone("U5", "kernel boot log emitted", "not_executed"),
    U6: makeUnreachedMilestone("U6", "userspace initialized", "not_executed"),
    U7: makeUnreachedMilestone("U7", "shell prompt reached", "not_executed"),
    U8: makeUnreachedMilestone("U8", "deterministic shell command completed", "not_executed"),
  };

  // Determine fixture provenance (actual unkernel vs synthetic)
  let resolvedSha256 = fixtureSha256 || null;
  if (!resolvedSha256 && wasmPath && existsSync(wasmPath)) {
    resolvedSha256 = sha256File(wasmPath);
  }
  let resolvedKind = fixtureKind || "unknown";
  if (resolvedSha256 === ACTUAL_UNKERNEL_SHA256) {
    resolvedKind = "actual_unkernel";
    milestones.U0 = makeReachedMilestone("U0", "fixture verified", 0, {
      fixture_kind: "actual_unkernel",
      sha256: resolvedSha256,
    });
  } else if (resolvedKind === "synthetic") {
    milestones.U0 = makeReachedMilestone("U0", "fixture verified", 0, {
      fixture_kind: "synthetic",
      sha256: resolvedSha256,
    });
  } else if (resolvedSha256) {
    milestones.U0 = makeReachedMilestone("U0", "fixture verified", 0, {
      fixture_kind: "custom_wasm",
      sha256: resolvedSha256,
    });
  } else {
    milestones.U0 = makeUnreachedMilestone("U0", "fixture verified", "fixture_sha256_not_provided");
  }

  if (transpilationVerified === true) {
    milestones.U1 = makeReachedMilestone("U1", "transpilation completed", null);
  } else {
    milestones.U1 = makeUnreachedMilestone(
      "U1",
      "transpilation completed",
      "not_verified_by_standalone_probe",
    );
  }

  if (!jsPath || !existsSync(jsPath)) {
    milestones.U2 = makeUnreachedMilestone("U2", "MoonBit JS build completed", "js_bundle_missing");
    return {
      schema: "unwasm-phase23-unkernel-probe-v2",
      ok: false,
      fixture_kind: resolvedKind,
      fixture_sha256: resolvedSha256,
      pure_js_proof: {
        webassembly_disabled: false,
        static_audit_passed: false,
        passed: false,
        error: `JS bundle not found: ${jsPath}`,
      },
      kernel_boot: {
        ok: false,
        highest_milestone: highestReachedMilestone(milestones),
        stop_reason: "js_bundle_missing",
        failure_reason: `JS bundle not found: ${jsPath}`,
      },
      audit: null,
      milestones,
      observed: null,
    };
  }

  const audit = auditPureJsNoWasm(jsPath);
  milestones.U2 = makeReachedMilestone("U2", "MoonBit JS build completed", 0, {
    js_bytes: audit.js_bytes,
  });

  if (!audit.pure_js_verified) {
    const errMsg = `Non-pure-JS references found: WebAssembly=${audit.webassembly_refs}, .wasm=${audit.dot_wasm_refs}`;
    milestones.U3 = makeUnreachedMilestone("U3", "generated JS initialized", "webassembly_dependency_detected");
    return {
      schema: "unwasm-phase23-unkernel-probe-v2",
      ok: false,
      fixture_kind: resolvedKind,
      fixture_sha256: resolvedSha256,
      pure_js_proof: {
        webassembly_disabled: false,
        static_audit_passed: false,
        webassembly_refs: audit.webassembly_refs,
        dot_wasm_refs: audit.dot_wasm_refs,
        passed: false,
        error: errMsg,
      },
      kernel_boot: {
        ok: false,
        highest_milestone: highestReachedMilestone(milestones),
        stop_reason: "webassembly_dependency_detected",
        failure_reason: errMsg,
      },
      audit,
      milestones,
      observed: null,
    };
  }

  // Strictly remove WebAssembly global before loading/executing generated JS.
  const savedWebAssembly = globalThis.WebAssembly;
  Object.defineProperty(globalThis, "WebAssembly", {
    value: undefined,
    configurable: true,
    writable: true,
  });

  const observed = {
    abi_version: null,
    linux_banner: null,
    host_calls: 0,
    host_call_names: {},
    console_bytes: 0,
    console_preview: "",
    u4_stop_reason: null,
    u4_error: null,
  };

  try {
    const webassemblyDisabled = typeof globalThis.WebAssembly === "undefined";
    const tInit0 = performance.now();
    let mod;
    try {
      mod = await import(pathToFileURL(path.resolve(jsPath)).href + `?t=${Date.now()}-${Math.random()}`);
    } catch (err) {
      const msg = String(err?.message || err);
      milestones.U3 = makeUnreachedMilestone("U3", "generated JS initialized", `import_failed: ${msg.slice(0, 160)}`);
      return {
        schema: "unwasm-phase23-unkernel-probe-v2",
        ok: false,
        fixture_kind: resolvedKind,
        fixture_sha256: resolvedSha256,
        pure_js_proof: {
          webassembly_disabled: webassemblyDisabled,
          static_audit_passed: true,
          webassembly_refs: audit.webassembly_refs,
          dot_wasm_refs: audit.dot_wasm_refs,
          passed: webassemblyDisabled,
          error: null,
        },
        kernel_boot: {
          ok: false,
          highest_milestone: highestReachedMilestone(milestones),
          stop_reason: "module_import_failed",
          failure_reason: msg,
        },
        audit,
        milestones,
        observed,
      };
    }

    const createInstance =
      typeof mod.create_instance === "function"
        ? mod.create_instance
        : typeof mod.default?.create_instance === "function"
          ? mod.default.create_instance
          : null;

    if (!createInstance) {
      milestones.U3 = makeUnreachedMilestone("U3", "generated JS initialized", "create_instance_missing");
      return {
        schema: "unwasm-phase23-unkernel-probe-v2",
        ok: false,
        fixture_kind: resolvedKind,
        fixture_sha256: resolvedSha256,
        pure_js_proof: {
          webassembly_disabled: webassemblyDisabled,
          static_audit_passed: true,
          webassembly_refs: audit.webassembly_refs,
          dot_wasm_refs: audit.dot_wasm_refs,
          passed: webassemblyDisabled,
          error: null,
        },
        kernel_boot: {
          ok: false,
          highest_milestone: highestReachedMilestone(milestones),
          stop_reason: "create_instance_missing",
          failure_reason: "create_instance export not found in generated JS bundle",
        },
        audit,
        milestones,
        observed,
      };
    }

    const dataBin = dataBinPath ? new Uint8Array(readFileSync(dataBinPath)) : new Uint8Array(0);
    const consoleChunks = [];
    let memData = null;

    const hostProxy = new Proxy(
      {},
      {
        get(_target, prop) {
          if (typeof prop === "symbol") return undefined;
          const name = String(prop);
          return (...args) => {
            observed.host_calls++;
            observed.host_call_names[name] = (observed.host_call_names[name] || 0) + 1;
            if (name === "wasm_switch_to" || name.endsWith("_switch_to") || name.includes("switch_to")) {
              throw new ExpectedTaskSwitchBoundaryError(name, args);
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

    let inst;
    try {
      inst = createInstance(hostProxy, dataBin);
    } catch (err) {
      const msg = String(err?.message || err);
      milestones.U3 = makeUnreachedMilestone("U3", "generated JS initialized", `create_instance_threw: ${msg.slice(0, 160)}`);
      return {
        schema: "unwasm-phase23-unkernel-probe-v2",
        ok: false,
        fixture_kind: resolvedKind,
        fixture_sha256: resolvedSha256,
        pure_js_proof: {
          webassembly_disabled: webassemblyDisabled,
          static_audit_passed: true,
          webassembly_refs: audit.webassembly_refs,
          dot_wasm_refs: audit.dot_wasm_refs,
          passed: webassemblyDisabled,
          error: null,
        },
        kernel_boot: {
          ok: false,
          highest_milestone: highestReachedMilestone(milestones),
          stop_reason: "create_instance_threw",
          failure_reason: msg,
        },
        audit,
        milestones,
        observed,
      };
    }

    if (!inst || typeof inst !== "object" || Array.isArray(inst)) {
      milestones.U3 = makeUnreachedMilestone("U3", "generated JS initialized", "invalid_instance_object");
      return {
        schema: "unwasm-phase23-unkernel-probe-v2",
        ok: false,
        fixture_kind: resolvedKind,
        fixture_sha256: resolvedSha256,
        pure_js_proof: {
          webassembly_disabled: webassemblyDisabled,
          static_audit_passed: true,
          webassembly_refs: audit.webassembly_refs,
          dot_wasm_refs: audit.dot_wasm_refs,
          passed: webassemblyDisabled,
          error: null,
        },
        kernel_boot: {
          ok: false,
          highest_milestone: highestReachedMilestone(milestones),
          stop_reason: "invalid_instance_object",
          failure_reason: `create_instance returned invalid value (${typeof inst})`,
        },
        audit,
        milestones,
        observed,
      };
    }

    const tInit1 = performance.now();
    memData = inst.mem?.data || inst.rt?.mem?.data || null;

    if (typeof inst.kw_abi_version === "function") {
      observed.abi_version = inst.kw_abi_version();
    } else if (typeof mod.kw_abi_version === "function") {
      observed.abi_version = mod.kw_abi_version(inst);
    }

    const bannerAddr =
      typeof inst.linux_banner === "number"
        ? inst.linux_banner
        : typeof inst.rt?.g_linux_banner === "number"
          ? inst.rt.g_linux_banner
          : null;
    if (memData && bannerAddr !== null && bannerAddr > 0 && bannerAddr < memData.length) {
      observed.linux_banner = readCString(memData, bannerAddr, 256);
    }

    milestones.U3 = makeReachedMilestone("U3", "generated JS initialized", tInit1 - tInit0, {
      abi_version: observed.abi_version,
      linux_banner_present: observed.linux_banner !== null,
    });

    // U4: kernel entry reached (_start MUST exist and reach expected task-switch boundary)
    if (typeof inst._start !== "function") {
      observed.u4_stop_reason = "missing_start_export";
      milestones.U4 = makeUnreachedMilestone("U4", "kernel entry reached", "missing_start_export");
      return {
        schema: "unwasm-phase23-unkernel-probe-v2",
        ok: false,
        fixture_kind: resolvedKind,
        fixture_sha256: resolvedSha256,
        pure_js_proof: {
          webassembly_disabled: webassemblyDisabled,
          static_audit_passed: true,
          webassembly_refs: audit.webassembly_refs,
          dot_wasm_refs: audit.dot_wasm_refs,
          passed: webassemblyDisabled,
          error: null,
        },
        kernel_boot: {
          ok: false,
          highest_milestone: highestReachedMilestone(milestones),
          stop_reason: "missing_start_export",
          failure_reason: "_start export is missing on instance",
        },
        audit,
        milestones,
        observed,
      };
    }

    const tStart0 = performance.now();
    let u4Ok = false;
    let failureReason = null;
    try {
      inst._start();
      // A real kernel _start should not return normally without hitting task switching or console boot.
      observed.u4_stop_reason = "unexpected_normal_return";
      failureReason = "_start returned normally without reaching expected task-switch boundary";
      milestones.U4 = makeUnreachedMilestone("U4", "kernel entry reached", "unexpected_normal_return");
    } catch (err) {
      const tStart1 = performance.now();
      if (err instanceof ExpectedTaskSwitchBoundaryError && err[SWITCH_TOKEN] === true) {
        u4Ok = true;
        observed.u4_stop_reason = "expected_task_switch_boundary";
        milestones.U4 = makeReachedMilestone("U4", "kernel entry reached", tStart1 - tStart0, {
          boundary_import: err.importName,
        });
      } else {
        const msg = String(err?.message || err);
        const isWasmTrap = /wasm trap:|out of bounds|unreachable|divide by zero|integer overflow/i.test(msg);
        observed.u4_stop_reason = isWasmTrap ? "unexpected_wasm_trap" : "unexpected_js_error";
        observed.u4_error = msg.slice(0, 240);
        failureReason = `${observed.u4_stop_reason}: ${observed.u4_error}`;
        milestones.U4 = makeUnreachedMilestone("U4", "kernel entry reached", observed.u4_stop_reason);
      }
    }

    observed.console_preview = consoleChunks.join("").slice(0, 512);

    // U5: kernel boot log emitted (only if U4 succeeded AND console output was emitted)
    if (u4Ok && observed.console_bytes > 0) {
      milestones.U5 = makeReachedMilestone("U5", "kernel boot log emitted", null, {
        console_bytes: observed.console_bytes,
      });
    } else if (u4Ok) {
      milestones.U5 = makeUnreachedMilestone(
        "U5",
        "kernel boot log emitted",
        "no_console_output_before_task_switch_boundary",
      );
    }

    if (u4Ok) {
      milestones.U6 = makeUnreachedMilestone(
        "U6",
        "userspace initialized",
        "requires_cooperative_or_stackful_task_switching_and_initramfs",
      );
      milestones.U7 = makeUnreachedMilestone(
        "U7",
        "shell prompt reached",
        "u6_not_reached",
      );
      milestones.U8 = makeUnreachedMilestone(
        "U8",
        "deterministic shell command completed",
        "u7_not_reached",
      );
    }

    return {
      schema: "unwasm-phase23-unkernel-probe-v2",
      ok: u4Ok && webassemblyDisabled,
      fixture_kind: resolvedKind,
      fixture_sha256: resolvedSha256,
      pure_js_proof: {
        webassembly_disabled: webassemblyDisabled,
        static_audit_passed: true,
        webassembly_refs: audit.webassembly_refs,
        dot_wasm_refs: audit.dot_wasm_refs,
        passed: webassemblyDisabled,
        error: null,
      },
      kernel_boot: {
        ok: u4Ok,
        highest_milestone: highestReachedMilestone(milestones),
        stop_reason: observed.u4_stop_reason,
        failure_reason: failureReason,
      },
      audit,
      milestones,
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
  const wasmPath = getArg("--wasm");
  const fixtureSha256 = getArg("--fixture-sha256");
  const fixtureKind = getArg("--fixture-kind");
  if (!jsPath) {
    console.error(
      "Usage: node tools/phase23/unkernel_probe.mjs --js <bundle.js> [--data-bin <data.bin>] [--wasm <file.wasm>] [--fixture-kind <actual_unkernel|synthetic>]",
    );
    process.exit(2);
  }
  const res = await runUnkernelPureJsProbe({
    jsPath,
    dataBinPath,
    wasmPath,
    fixtureSha256,
    fixtureKind,
  });
  console.log(JSON.stringify(res, null, 2));
  if (!res.ok) {
    process.exit(1);
  }
}
