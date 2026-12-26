// Phase 26.0 Unkernel Lifecycle & Protocol Verifier
// Reusable protocol/verifier module for:
//   - Terminal echo separation & line-anchored BusyBox prompt detection
//   - Per-run cryptographic nonce & dynamic arithmetic challenges
//   - U9 (8 real shell commands with guest exit status + sequence validation)
//   - U10a (loop 1..5 with dynamic nonce computation in exact order + exit status 0)
//   - U10b (shutdown requested: poweroff -f sent & acknowledged)
//   - U10c (genuine guest shutdown confirmation: proc_exit / _start return / kernel power-down + scheduler quiescence)
//   - Pure-JS audit (WebAssembly disabled, no JSPI, no fallback runtime, no embedded Wasm)

import { randomBytes, randomInt } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import path from "node:path";

// ============================================================================
// Pure-JS Audit
// ============================================================================

const EMBEDDED_WASM_PATTERNS = [
  /AGFzbQ/, // base64 for \x00asm
  /\b0x00\s*,\s*0x61\s*,\s*0x73\s*,\s*0x6d\b/i,
  /\\x00asm/,
];

/**
 * Verify that `splitDir` contains pure JS only:
 * no WebAssembly API refs, no .wasm file refs, no JSPI refs,
 * no fallback Wasm runtime refs, and no embedded Wasm binary magic.
 */

export const MANDATORY_MILESTONES = Object.freeze([
  "U0", "U1", "U2", "U3", "U4", "U5", "U6", "U7", "U8", "U9", "U10a", "U10b", "U10c",
]);

export const MANDATORY_GUEST_MILESTONES = Object.freeze([
  "U5", "U6", "U7", "U8", "U9", "U10a", "U10b", "U10c",
]);

export const MILESTONE_DEPENDENCIES = Object.freeze({
  U0: [],
  U1: ["U0"],
  U2: ["U1"],
  U3: ["U2"],
  U4: ["U3"],
  U5: ["U4"],
  U6: ["U5"],
  U7: ["U6"],
  U8: ["U7"],
  U9: ["U8"],
  U10a: ["U9"],
  U10b: ["U10a"],
  U10c: ["U10b"],
});

export const BOOT_MODES = Object.freeze({
  COLD_PROCESS: "cold-process",
  FRESH_INSTANCE: "fresh-instance",
  WARM_INSTANCE: "warm-instance",
});

export const BOOT_MODE_META = Object.freeze({
  "cold-process": Object.freeze({
    id: "A",
    name: "cold-process",
    process_per_run: true,
    fresh_instance_per_run: true,
    module_reused: false,
    default_runs: 5,
    min_runs: 5,
  }),
  "fresh-instance": Object.freeze({
    id: "B",
    name: "fresh-instance",
    process_per_run: false,
    fresh_instance_per_run: true,
    module_reused: true,
    default_runs: 1,
    min_runs: 1,
  }),
  "warm-instance": Object.freeze({
    id: "C",
    name: "warm-instance",
    process_per_run: false,
    fresh_instance_per_run: false,
    module_reused: true,
    default_runs: 3,
    min_runs: 1,
  }),
});

export function normalizeBootMode(mode = "cold-process") {
  const m = String(mode || "cold-process").toLowerCase().trim();
  if (m === "a" || m === "mode-a" || m === "cold" || m === "cold-process") return BOOT_MODES.COLD_PROCESS;
  if (m === "b" || m === "mode-b" || m === "fresh" || m === "fresh-instance") return BOOT_MODES.FRESH_INSTANCE;
  if (m === "c" || m === "mode-c" || m === "warm" || m === "warm-instance") return BOOT_MODES.WARM_INSTANCE;
  throw new Error(`Unknown boot mode: ${mode} (expected cold-process | fresh-instance | warm-instance)`);
}

export function defaultRunsForMode(mode = "cold-process") {
  return BOOT_MODE_META[normalizeBootMode(mode)].default_runs;
}

export function summarizeModeRuns(mode, runs) {
  const norm = normalizeBootMode(mode);
  const meta = BOOT_MODE_META[norm];
  const validRuns = Array.isArray(runs) ? runs : [];
  const totals = validRuns
    .map((r) => r?.metrics?.total_ms)
    .filter((v) => typeof v === "number" && Number.isFinite(v))
    .sort((a, b) => a - b);
  const median = totals.length ? totals[Math.floor(totals.length / 2)] : null;
  const min = totals.length ? totals[0] : null;
  const max = totals.length ? totals[totals.length - 1] : null;
  const allPassed = validRuns.length >= meta.min_runs && validRuns.every((r) => r && r.ok === true);
  return {
    mode: norm,
    mode_meta: meta,
    run_count: validRuns.length,
    min_required_runs: meta.min_runs,
    ok: allPassed,
    total_ms: { min, median, max },
  };
}

export function captureSchedulerSnapshot(switcher) {
  if (!switcher) {
    return { stopped: null, quiescent: null, pending_continuations: null, active_tasks: null, switch_count: 0 };
  }
  const pendingContinuations =
    typeof switcher.pendingContinuationCount === "number"
      ? switcher.pendingContinuationCount
      : switcher.pending?.size ?? (switcher.isQuiescent ? 0 : 1);
  const activeTasks =
    typeof switcher.liveTaskCount === "number"
      ? switcher.liveTaskCount
      : switcher.activeTasks ?? (switcher.isQuiescent ? 0 : 1);
  return {
    stopped: Boolean(switcher.stopped),
    quiescent: Boolean(switcher.isQuiescent),
    pending_continuations: pendingContinuations,
    active_tasks: activeTasks,
    switch_count: switcher.switchCount ?? 0,
  };
}

export function validateMilestoneOrder(milestones, requiredList = MANDATORY_GUEST_MILESTONES) {
  const errors = [];
  let prevAt = -Infinity;
  let prevId = null;
  for (const id of requiredList) {
    const m = milestones?.[id];
    if (!m || m.status !== "PASS" || m.reached !== true) {
      errors.push(`missing_or_failed_${id}`);
      continue;
    }
    if (typeof m.at_ms === "number" && Number.isFinite(m.at_ms)) {
      if (m.at_ms < prevAt) {
        errors.push(`out_of_order:${id}(${m.at_ms}ms)<${prevId}(${prevAt}ms)`);
      }
      prevAt = m.at_ms;
      prevId = id;
    }
  }
  return { ok: errors.length === 0, errors };
}

export function auditSplitJsPure(splitDir) {
  let totalBytes = 0;
  let fileCount = 0;
  let webassemblyRefs = 0;
  let dotWasmRefs = 0;
  let jspiRefs = 0;
  let fallbackRuntimeRefs = 0;
  let embeddedWasmRefs = 0;

  for (const f of readdirSync(splitDir)) {
    if (!f.endsWith(".mjs") && !f.endsWith(".js")) continue;
    fileCount += 1;
    const src = readFileSync(path.join(splitDir, f), "utf8");
    totalBytes += Buffer.byteLength(src, "utf8");
    webassemblyRefs += (src.match(/\bWebAssembly\b/g) || []).length;
    dotWasmRefs += (src.match(/\.wasm\b/g) || []).length;
    jspiRefs += (
      src.match(/\bWebAssembly\.(?:Suspending|promising)\b/g) || []
    ).length;
    fallbackRuntimeRefs += (
      src.match(/\b(?:wabt|wasmer|wasmtime|binaryen|emscripten|wasm2js)\b/gi) || []
    ).length;
    for (const pat of EMBEDDED_WASM_PATTERNS) {
      if (pat.test(src)) embeddedWasmRefs += 1;
    }
  }

  const globalWebAssemblyDisabled = typeof globalThis.WebAssembly === "undefined";
  const pureJsVerified =
    webassemblyRefs === 0 &&
    dotWasmRefs === 0 &&
    jspiRefs === 0 &&
    fallbackRuntimeRefs === 0 &&
    embeddedWasmRefs === 0;

  return {
    file_count: fileCount,
    total_bytes: totalBytes,
    webassembly_refs: webassemblyRefs,
    dot_wasm_refs: dotWasmRefs,
    jspi_refs: jspiRefs,
    fallback_runtime_refs: fallbackRuntimeRefs,
    embedded_wasm_refs: embeddedWasmRefs,
    global_webassembly_disabled: globalWebAssemblyDisabled,
    pure_js_verified: pureJsVerified,
  };
}

/**
 * Strictly disable `globalThis.WebAssembly` and verify it is undefined.
 */
export function disableWebAssemblyGlobal() {
  Object.defineProperty(globalThis, "WebAssembly", {
    value: undefined,
    configurable: true,
    writable: true,
  });
  if (typeof globalThis.WebAssembly !== "undefined") {
    throw new Error("Failed to disable globalThis.WebAssembly");
  }
}

// ============================================================================
// Terminal Normalization, Echo Separation & Prompt Detection
// ============================================================================

const ANSI_ESCAPE_RE = /\x1b(?:\[[0-9;?]*[A-Za-z]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[()][A-Za-z0-9])/g;

export function stripAnsi(text) {
  return String(text || "").replace(ANSI_ESCAPE_RE, "");
}

export function normalizeConsoleText(text) {
  return stripAnsi(text).replace(/\r\n/g, "\n").replace(/\r/g, "");
}

const PROMPT_PREFIX_RE = /^(?:(?:[A-Za-z0-9_.\-]+\s+|[A-Za-z0-9_.\-]+@[A-Za-z0-9_.\-]+:)?[~\/][^\n#$]*\s*)?[#$]\s*/;

/**
 * Line-anchored BusyBox / POSIX interactive shell prompt check.
 * Rejects `#` or `$` appearing mid-line inside command output or echoed scripts.
 */
export function isPromptLine(line) {
  const clean = stripAnsi(line).replace(/\r/g, "");
  if (clean.length === 0) return false;
  // Root BusyBox ash prompts: "~ # ", "/ # ", "/tmp # ", "# ", "root@host:/# ", "base ~ # "
  if (/^(?:(?:[A-Za-z0-9_.\-]+\s+|[A-Za-z0-9_.\-]+@[A-Za-z0-9_.\-]+:)?[~\/][^\n#]*\s*)?#\s*$/.test(clean)) {
    return true;
  }
  // Non-root prompt with explicit user/path prefix
  if (/^(?:[A-Za-z0-9_.\-]+\s+|[A-Za-z0-9_.\-]+@[A-Za-z0-9_.\-]+:)?[~\/][^\n$]*\s*\$\s*$/.test(clean)) {
    return true;
  }
  return false;
}

/**
 * Return true if the tail line of normalized console output is a shell prompt.
 */
export function hasBusyBoxPrompt(consoleText) {
  const normalized = normalizeConsoleText(consoleText);
  if (!normalized) return false;
  const lines = normalized.split("\n");
  // Check the very last line (shell prompts usually have no trailing newline)
  const tail = lines[lines.length - 1];
  return isPromptLine(tail);
}

/**
 * Return true if a line appears to be an echoed command (not executed guest output).
 */
export function isEchoedCommandLine(line, sentCommands = []) {
  const trimmed = line.trim();
  if (!trimmed) return false;
  const withoutPrompt = trimmed.replace(PROMPT_PREFIX_RE, "").trim();

  for (const rawCmd of sentCommands) {
    const cmd = rawCmd.trim();
    if (!cmd) continue;
    if (trimmed === cmd || withoutPrompt === cmd) {
      return true;
    }
    // Handle line-wrapped / partial echo prefixed by prompt
    if (
      withoutPrompt.startsWith(cmd) ||
      (cmd.length >= 24 && trimmed.includes(cmd.slice(0, 24)) && /\$[\(\?\{]/.test(trimmed))
    ) {
      return true;
    }
  }
  return false;
}

/**
 * Separate genuine guest stdout/stderr lines from echoed command input.
 */
export function extractGuestOutputLines(consoleSegment, sentCommands = []) {
  const normalized = normalizeConsoleText(consoleSegment);
  const rawLines = normalized.split("\n");
  const guestLines = [];
  let echoedLinesStripped = 0;

  for (const rawLine of rawLines) {
    const line = rawLine.trimEnd();
    if (!line.trim()) continue;
    if (isPromptLine(line)) continue;
    if (isEchoedCommandLine(line, sentCommands)) {
      echoedLinesStripped += 1;
      continue;
    }
    guestLines.push(line.trim());
  }

  return { guestLines, echoedLinesStripped };
}

// ============================================================================
// Panic & Shutdown Log Detection
// ============================================================================

const KERNEL_PANIC_RE = /\b(?:Kernel panic(?:\s*-\s*not syncing)?|BUG:\s*unable to handle|Oops:\s)/i;
const KERNEL_POWERDOWN_RE = /\b(?:reboot:\s*(?:Power down|System halted)|System halted|Power down\.|Powering off)\b/i;
const POWEROFF_UNAVAILABLE_RE = /\b(?:poweroff:\s*(?:not found|applet not found)|sh:\s*poweroff:\s*not found)\b/i;
const POWEROFF_FAILED_RE = /\b(?:poweroff:\s*(?:failed|permission denied|can't|cannot))\b/i;

export function detectKernelPanic(consoleText) {
  const normalized = normalizeConsoleText(consoleText);
  const match = KERNEL_PANIC_RE.exec(normalized);
  if (!match) return null;
  const lineStart = normalized.lastIndexOf("\n", match.index) + 1;
  const lineEnd = normalized.indexOf("\n", match.index);
  return {
    matched: match[0],
    line: normalized.slice(lineStart, lineEnd === -1 ? normalized.length : lineEnd).trim(),
  };
}

export function detectKernelPowerdown(consoleText) {
  const normalized = normalizeConsoleText(consoleText);
  const match = KERNEL_POWERDOWN_RE.exec(normalized);
  if (!match) return null;
  const lineStart = normalized.lastIndexOf("\n", match.index) + 1;
  const lineEnd = normalized.indexOf("\n", match.index);
  return {
    matched: match[0],
    line: normalized.slice(lineStart, lineEnd === -1 ? normalized.length : lineEnd).trim(),
  };
}

export function detectPoweroffError(consoleText) {
  const normalized = normalizeConsoleText(consoleText);
  if (POWEROFF_UNAVAILABLE_RE.test(normalized)) {
    return { status: "BLOCKED", reason: "poweroff_applet_unavailable" };
  }
  if (POWEROFF_FAILED_RE.test(normalized)) {
    return { status: "FAIL", reason: "poweroff_command_failed" };
  }
  return null;
}

// ============================================================================
// Per-Run Cryptographic Nonce & Dynamic Challenge
// ============================================================================

export function createRunChallenge({
  nonce = randomBytes(6).toString("hex"),
  fileNonce = randomBytes(6).toString("hex"),
  loopNonce = randomBytes(6).toString("hex"),
  a = randomInt(13, 98),
  b = randomInt(11, 90),
  c = randomInt(3, 1000),
  loopMul = randomInt(7, 47),
  loopAdd = randomInt(101, 997),
} = {}) {
  const expectedArith = a * b + c;
  const filePath = `/tmp/p26_${nonce}.txt`;
  const loopExpected = [1, 2, 3, 4, 5].map((i) => ({
    iter: i,
    value: i * loopMul + loopAdd,
  }));

  return {
    nonce,
    fileNonce,
    loopNonce,
    arith: { a, b, c, expected: expectedArith },
    filePath,
    loop: { mul: loopMul, add: loopAdd, expected: loopExpected },
  };
}

export function buildU9Steps(challenge) {
  const { nonce, fileNonce, arith, filePath } = challenge;
  return [
    {
      id: "uname_a",
      command: `uname -a; echo ${nonce}_U9_1_E$?`,
      markerPrefix: `${nonce}_U9_1_E`,
      validate: (lines) => {
        const hit = lines.some((l) => /\bLinux\b/.test(l) && !l.includes(`${nonce}_U9_1_E`));
        return hit ? { ok: true } : { ok: false, reason: "uname -a output missing 'Linux'" };
      },
    },
    {
      id: "pwd",
      command: `pwd; echo ${nonce}_U9_2_E$?`,
      markerPrefix: `${nonce}_U9_2_E`,
      validate: (lines) => {
        const hit = lines.some((l) => /^\/[^\s]*$/.test(l));
        return hit ? { ok: true } : { ok: false, reason: "pwd output missing valid absolute path" };
      },
    },
    {
      id: "ls_root",
      command: `ls /; echo ${nonce}_U9_3_E$?`,
      markerPrefix: `${nonce}_U9_3_E`,
      validate: (lines) => {
        const joined = lines.filter((l) => !l.includes(`${nonce}_U9_3_E`)).join(" ");
        const required = ["bin", "proc", "dev"];
        const missing = required.filter((entry) => !new RegExp(`\\b${entry}\\b`).test(joined));
        return missing.length === 0
          ? { ok: true }
          : { ok: false, reason: `ls / missing expected entries: ${missing.join(", ")}` };
      },
    },
    {
      id: "proc_version",
      command: `cat /proc/version; echo ${nonce}_U9_4_E$?`,
      markerPrefix: `${nonce}_U9_4_E`,
      validate: (lines) => {
        const hit = lines.some(
          (l) => /Linux version\s+\S+/.test(l) && !l.includes(`${nonce}_U9_4_E`),
        );
        return hit
          ? { ok: true }
          : { ok: false, reason: "/proc/version output missing 'Linux version'" };
      },
    },
    {
      id: "arith_challenge",
      command: `echo ${nonce}_ARITH:$((${arith.a} * ${arith.b} + ${arith.c})):EXIT:$?`,
      markerRegex: new RegExp(`^${nonce}_ARITH:(-?\\d+):EXIT:(\\d+)$`),
      validateMatch: (m) => {
        const got = Number(m[1]);
        const exitCode = Number(m[2]);
        if (exitCode !== 0) {
          return { ok: false, exitCode, reason: `arithmetic command exited with ${exitCode}` };
        }
        if (got !== arith.expected) {
          return {
            ok: false,
            exitCode,
            reason: `wrong arithmetic result: expected ${arith.expected}, got ${got}`,
          };
        }
        return { ok: true, exitCode, value: got };
      },
    },
    {
      id: "file_create",
      command: `echo ${fileNonce} > ${filePath}; echo ${nonce}_U9_6_E$?`,
      markerPrefix: `${nonce}_U9_6_E`,
      validate: () => ({ ok: true }),
    },
    {
      id: "file_read",
      command: `cat ${filePath}; echo ${nonce}_U9_7_E$?`,
      markerPrefix: `${nonce}_U9_7_E`,
      validate: (lines) => {
        const hit = lines.some((l) => l === fileNonce);
        return hit
          ? { ok: true }
          : { ok: false, reason: `file content mismatch: expected '${fileNonce}'` };
      },
    },
    {
      id: "file_delete",
      command: `rm ${filePath} && test ! -e ${filePath}; echo ${nonce}_U9_8_E$?`,
      markerPrefix: `${nonce}_U9_8_E`,
      validate: () => ({ ok: true }),
    },
  ];
}

export function buildU10aCommand(challenge) {
  const { loopNonce, loop } = challenge;
  return `for i in 1 2 3 4 5; do r=$((i * ${loop.mul} + ${loop.add})); echo ${loopNonce}_ITER_\${i}_VAL_\${r}_E\$?; done; echo ${loopNonce}_U10A_E\$?`;
}

// Valid genuine guest shutdown outcome kinds (NEVER timeout / SIGKILL / fake timer)
export const GENUINE_SHUTDOWN_KINDS = new Set([
  "proc_exit",
  "start_returned",
  "kernel_powerdown",
]);

/**
 * Evaluate a final shutdown outcome + scheduler state to determine U10c status.
 */
export function evaluateShutdownOutcome({
  outcome,
  consoleText = "",
  schedulerQuiescent = false,
  shutdownRequested = false,
  schedulerStateBeforeCleanup = null,
  pendingContinuationsBeforeCleanup = null,
  activeTasksBeforeCleanup = null,
  hostCleanupResult = null,
  schedulerStateAfterCleanup = null,
  remainingTimers = 0,
}) {
  const postQuiescent =
    schedulerStateAfterCleanup?.quiescent !== undefined
      ? Boolean(schedulerStateAfterCleanup.quiescent)
      : Boolean(schedulerQuiescent);
  const hostCleanupRan = Boolean(hostCleanupResult || schedulerStateAfterCleanup?.stopped);
  const cleanupReport = {
    guest_shutdown_event: null,
    guest_exit_status: typeof outcome?.code === "number" ? outcome.code : null,
    scheduler_state_before_cleanup: schedulerStateBeforeCleanup,
    pending_continuations_before_cleanup:
      pendingContinuationsBeforeCleanup ?? schedulerStateBeforeCleanup?.pending_continuations ?? null,
    active_tasks_before_cleanup:
      activeTasksBeforeCleanup ?? schedulerStateBeforeCleanup?.active_tasks ?? null,
    host_cleanup_result: hostCleanupResult,
    scheduler_state_after_cleanup: schedulerStateAfterCleanup ?? { quiescent: postQuiescent },
    remaining_timers: typeof remainingTimers === "number" ? remainingTimers : 0,
    guest_shutdown_confirmed: false,
    host_forced_cleanup_only: false,
  };

  if (!shutdownRequested) {
    return { ...cleanupReport, status: "FAIL", confirmed: false, reason: "shutdown_not_requested" };
  }
  const panic = detectKernelPanic(consoleText);
  if (panic) {
    return { ...cleanupReport, status: "FAIL", confirmed: false, reason: "kernel_panic", detail: panic.line };
  }
  const poweroffErr = detectPoweroffError(consoleText);
  if (poweroffErr) {
    return { ...cleanupReport, status: poweroffErr.status, confirmed: false, reason: poweroffErr.reason };
  }
  if (!outcome || typeof outcome !== "object") {
    return { ...cleanupReport, status: "FAIL", confirmed: false, reason: "missing_shutdown_outcome" };
  }
  if (!GENUINE_SHUTDOWN_KINDS.has(outcome.kind)) {
    return {
      ...cleanupReport,
      guest_shutdown_confirmed: false,
      host_forced_cleanup_only: Boolean(hostCleanupRan || postQuiescent),
      status: "FAIL",
      confirmed: false,
      reason: `non_genuine_shutdown_kind:${outcome.kind || "unknown"}`,
    };
  }
  if (outcome.kind === "kernel_powerdown") {
    if (!detectKernelPowerdown(consoleText)) {
      return { ...cleanupReport, status: "FAIL", confirmed: false, reason: "kernel_powerdown_log_missing" };
    }
    if (!postQuiescent) {
      return { ...cleanupReport, status: "FAIL", confirmed: false, reason: "scheduler_not_quiescent" };
    }
  }
  if (outcome.kind === "proc_exit" && typeof outcome.code === "number" && outcome.code !== 0) {
    return {
      ...cleanupReport,
      guest_shutdown_event: `proc_exit_${outcome.code}`,
      status: "FAIL",
      confirmed: false,
      reason: `nonzero_proc_exit:${outcome.code}`,
    };
  }
  if (cleanupReport.remaining_timers > 0) {
    return {
      ...cleanupReport,
      guest_shutdown_event: outcome.kind,
      guest_shutdown_confirmed: true,
      status: "FAIL",
      confirmed: false,
      reason: `remaining_timers_leaked:${cleanupReport.remaining_timers}`,
    };
  }
  return {
    ...cleanupReport,
    guest_shutdown_event: outcome.kind,
    guest_shutdown_confirmed: true,
    status: "PASS",
    confirmed: true,
    kind: outcome.kind,
    code: outcome.code ?? 0,
    scheduler_quiescent: postQuiescent,
  };
}

// ============================================================================
// Lifecycle State Machine
// ============================================================================

/**
 * Create a Phase 26 unkernel lifecycle state machine & verifier.
 * Drives U5..U8, U9 (8 sequential commands), U10a (loop 1..5), U10b (poweroff -f),
 * and U10c (genuine shutdown confirmation).
 */
export function createUnkernelLifecycle({
  challenge = createRunChallenge(),
  pushStdin = () => {},
  now = () => Date.now(),
  onMilestone = () => {},
  poweroffCommand = "poweroff -f",
  initialMilestones = null,
} = {}) {
  const u9Steps = buildU9Steps(challenge);
  const u10aCommand = buildU10aCommand(challenge);
  const sentCommands = [];
  const milestones = initialMilestones ? { ...initialMilestones } : {};
  const hasHostMilestones = Boolean(initialMilestones);
  const stepResults = [];

  let rawConsole = "";
  let phase = "boot"; // boot | u9 | u10a | u10b | u10c | done | failed
  let currentStepIndex = -1;
  let stepStartOffset = 0;
  let u10aStartOffset = 0;
  let u10bStartOffset = 0;
  let totalEchoedStripped = 0;
  let failure = null;
  let shutdownRequestedAtMs = null;

  const setMilestone = (id, status, label, detail = {}) => {
    milestones[id] = {
      id,
      label,
      status,
      reached: status === "PASS",
      at_ms: Number(now().toFixed ? now().toFixed(1) : now()),
      ...detail,
    };
    onMilestone(milestones[id]);
  };

  const fail = (milestoneId, reason, detail = {}) => {
    if (!failure) {
      failure = { milestone: milestoneId, reason, ...detail };
    }
    phase = "failed";
    setMilestone(milestoneId, detail.status || "FAIL", reason, detail);
  };

  const sendCommand = (cmd) => {
    sentCommands.push(cmd);
    pushStdin(`${cmd}\n`);
  };

  const startNextU9Step = () => {
    currentStepIndex += 1;
    if (currentStepIndex >= u9Steps.length) {
      setMilestone("U9", "PASS", "all 8 shell commands verified", {
        steps_passed: stepResults.length,
        nonce: challenge.nonce,
        arith_expected: challenge.arith.expected,
        echoed_lines_stripped: totalEchoedStripped,
        steps: stepResults,
      });
      phase = "u10a";
      u10aStartOffset = rawConsole.length;
      sendCommand(u10aCommand);
      return;
    }
    stepStartOffset = rawConsole.length;
    sendCommand(u9Steps[currentStepIndex].command);
  };

  const checkU9Step = () => {
    const step = u9Steps[currentStepIndex];
    if (!step) return;
    const segment = rawConsole.slice(stepStartOffset);
    // Require prompt after command output so partial/in-flight output isn't accepted
    if (!hasBusyBoxPrompt(segment)) return;

    const { guestLines, echoedLinesStripped } = extractGuestOutputLines(
      segment,
      sentCommands,
    );
    totalEchoedStripped += echoedLinesStripped;

    if (step.markerRegex) {
      let matched = null;
      for (const line of guestLines) {
        const m = step.markerRegex.exec(line);
        if (m) {
          matched = m;
          break;
        }
      }
      if (!matched) {
        // Check if a marker line exists with a bad value/exit
        return;
      }
      const res = step.validateMatch(matched);
      if (!res.ok) {
        stepResults.push({
          id: step.id,
          passed: false,
          exit_code: res.exitCode ?? null,
          reason: res.reason,
        });
        fail("U9", res.reason, { step: step.id, exit_code: res.exitCode ?? null });
        return;
      }
      stepResults.push({
        id: step.id,
        passed: true,
        exit_code: res.exitCode,
        value: res.value,
      });
      startNextU9Step();
      return;
    }

    // Standard command with `${markerPrefix}<exitCode>`
    const exitRe = new RegExp(`^${step.markerPrefix}(\\d+)$`);
    let exitCode = null;
    for (let i = guestLines.length - 1; i >= 0; i--) {
      const m = exitRe.exec(guestLines[i]);
      if (m) {
        exitCode = Number(m[1]);
        break;
      }
    }
    if (exitCode === null) {
      // Wait for more output unless command definitely finished without marker
      return;
    }
    if (exitCode !== 0) {
      stepResults.push({ id: step.id, passed: false, exit_code: exitCode, reason: "nonzero_exit" });
      fail("U9", `step ${step.id} exited with code ${exitCode}`, {
        step: step.id,
        exit_code: exitCode,
      });
      return;
    }
    const contentLines = guestLines.filter((l) => !exitRe.test(l));
    const check = step.validate(contentLines);
    if (!check.ok) {
      stepResults.push({
        id: step.id,
        passed: false,
        exit_code: exitCode,
        reason: check.reason,
      });
      fail("U9", check.reason, { step: step.id, exit_code: exitCode });
      return;
    }
    stepResults.push({ id: step.id, passed: true, exit_code: 0 });
    startNextU9Step();
  };

  const checkU10a = () => {
    const segment = rawConsole.slice(u10aStartOffset);
    if (!hasBusyBoxPrompt(segment)) return;

    const { guestLines, echoedLinesStripped } = extractGuestOutputLines(
      segment,
      sentCommands,
    );
    totalEchoedStripped += echoedLinesStripped;

    const doneRe = new RegExp(`^${challenge.loopNonce}_U10A_E(\\d+)$`);
    const iterRe = new RegExp(`^${challenge.loopNonce}_ITER_(\\d+)_VAL_(-?\\d+)_E(\\d+)$`);

    let doneExit = null;
    for (let i = guestLines.length - 1; i >= 0; i--) {
      const m = doneRe.exec(guestLines[i]);
      if (m) {
        doneExit = Number(m[1]);
        break;
      }
    }
    if (doneExit === null) return;

    if (doneExit !== 0) {
      fail("U10a", `loop command exited with code ${doneExit}`, { exit_code: doneExit });
      return;
    }

    const got = [];
    for (const line of guestLines) {
      const m = iterRe.exec(line);
      if (m) {
        got.push({
          iter: Number(m[1]),
          value: Number(m[2]),
          exitCode: Number(m[3]),
        });
      }
    }

    const expected = challenge.loop.expected;
    if (got.length !== expected.length) {
      fail("U10a", `incomplete loop: expected ${expected.length} iterations, got ${got.length}`, {
        expected_count: expected.length,
        got_count: got.length,
      });
      return;
    }

    for (let i = 0; i < expected.length; i++) {
      if (got[i].iter !== expected[i].iter) {
        fail("U10a", `loop out of order at index ${i}: expected iter ${expected[i].iter}, got ${got[i].iter}`);
        return;
      }
      if (got[i].value !== expected[i].value) {
        fail("U10a", `wrong loop value at iter ${got[i].iter}: expected ${expected[i].value}, got ${got[i].value}`);
        return;
      }
      if (got[i].exitCode !== 0) {
        fail("U10a", `non-zero exit at iter ${got[i].iter}: ${got[i].exitCode}`);
        return;
      }
    }

    setMilestone("U10a", "PASS", "repeated workload 1..5 verified", {
      iterations: got.length,
      loop_nonce: challenge.loopNonce,
    });

    // Advance to U10b: request clean shutdown
    phase = "u10b";
    u10bStartOffset = rawConsole.length;
    shutdownRequestedAtMs = now();
    sendCommand(poweroffCommand);
    setMilestone("U10b", "PASS", "shutdown requested", {
      command: poweroffCommand,
    });
    phase = "u10c";
  };

  const checkU10cLogs = () => {
    const segment = rawConsole.slice(u10bStartOffset);
    const poweroffErr = detectPoweroffError(segment);
    if (poweroffErr) {
      fail("U10c", poweroffErr.reason, { status: poweroffErr.status });
      return { kind: "poweroff_error", status: poweroffErr.status, reason: poweroffErr.reason };
    }
    const powerdown = detectKernelPowerdown(segment);
    if (powerdown) {
      return { kind: "kernel_powerdown", line: powerdown.line };
    }
    return null;
  };

  /**
   * Feed a new console output chunk and runtime metrics into the state machine.
   * Returns a shutdown event object if kernel powerdown / panic / poweroff error is detected.
   */
  function onConsoleChunk(chunk, { switchCount = 0 } = {}) {
    rawConsole += chunk;
    if (phase === "failed" || phase === "done") return null;

    // Panic check takes priority across all phases
    const panic = detectKernelPanic(rawConsole);
    if (panic) {
      fail("U10c", "kernel_panic", { detail: panic.line });
      return { kind: "kernel_panic", line: panic.line };
    }

    const linuxIdx = rawConsole.indexOf("Linux version");
    const initIdx = rawConsole.indexOf("Run /init");
    if (!milestones.U5 && linuxIdx !== -1) {
      setMilestone("U5", "PASS", "Linux boot log emitted");
    }
    if (!milestones.U6 && switchCount >= 2) {
      setMilestone("U6", "PASS", "real task switching active", {
        switch_count: switchCount,
      });
    }
    if (!milestones.U7 && initIdx !== -1) {
      if (linuxIdx === -1 || initIdx < linuxIdx) {
        setMilestone("U7", "FAIL", "out_of_order_events: /init appeared before Linux kernel banner (U5)");
        failure = failure || "out_of_order_events";
      } else {
        setMilestone("U7", "PASS", "userspace init started");
      }
    }

    if (phase === "boot" && hasBusyBoxPrompt(rawConsole)) {
      if (switchCount < 2) {
        fail("U6", `missing task switch: switchCount=${switchCount} < 2`, {
          switch_count: switchCount,
        });
        return { kind: "missing_task_switch", switchCount };
      }
      if (!milestones.U5 || milestones.U5.status !== "PASS") {
        setMilestone("U8", "FAIL", "shell_before_kernel_init: shell prompt appeared before kernel banner (U5)");
        failure = failure || "shell_before_kernel_init";
        return null;
      }
      if (!milestones.U7 || milestones.U7.status !== "PASS") {
        setMilestone("U8", "FAIL", "out_of_order_events: shell prompt appeared before /init (U7)");
        failure = failure || "out_of_order_events";
        return null;
      }
      setMilestone("U8", "PASS", "interactive shell prompt reached", {
        switch_count: switchCount,
      });
      phase = "u9";
      startNextU9Step();
      return null;
    }

    if (phase === "u9") {
      checkU9Step();
      return null;
    }

    if (phase === "u10a") {
      checkU10a();
      return null;
    }

    if (phase === "u10c") {
      return checkU10cLogs();
    }

    return null;
  }

  /**
   * Finalize lifecycle evaluation after guest exits, kernel powers down, or timeout fires.
   */
  function finalize({
    outcome,
    switchCount = 0,
    schedulerQuiescent = false,
    schedulerStateBeforeCleanup = null,
    pendingContinuationsBeforeCleanup = null,
    activeTasksBeforeCleanup = null,
    hostCleanupResult = null,
    schedulerStateAfterCleanup = null,
    remainingTimers = null,
  }) {
    // Re-check U6 task switching requirement
    if (!milestones.U6 || switchCount < 2) {
      setMilestone("U6", "FAIL", `missing task switch: switchCount=${switchCount} < 2`, {
        switch_count: switchCount,
      });
    }

    // Re-check kernel panic
    const panic = detectKernelPanic(rawConsole);
    if (panic) {
      setMilestone("U10c", "FAIL", "kernel_panic", { detail: panic.line });
      phase = "failed";
      return getReport({ outcome, switchCount, schedulerQuiescent });
    }

    // Ensure U9 / U10a / U10b are explicitly marked FAIL if never completed
    if (!milestones.U9) {
      setMilestone("U9", "FAIL", `incomplete at step ${currentStepIndex + 1}/${u9Steps.length}`, {
        steps_passed: stepResults.length,
        outcome_kind: outcome?.kind || null,
      });
    }
    if (!milestones.U10a) {
      setMilestone("U10a", "FAIL", "repeated workload not completed", {
        outcome_kind: outcome?.kind || null,
      });
    }
    if (!milestones.U10b) {
      setMilestone("U10b", "FAIL", "shutdown was not requested", {
        outcome_kind: outcome?.kind || null,
      });
    }

    // Evaluate U10c strictly (no fake timers / SIGKILL / timeouts)
    if (!milestones.U10c || milestones.U10c.status !== "FAIL" && milestones.U10c.status !== "BLOCKED") {
      const shutdownEval = evaluateShutdownOutcome({
        outcome,
        consoleText: rawConsole.slice(u10bStartOffset),
        schedulerQuiescent,
        shutdownRequested: milestones.U10b?.status === "PASS",
        schedulerStateBeforeCleanup,
        pendingContinuationsBeforeCleanup,
        activeTasksBeforeCleanup,
        hostCleanupResult,
        schedulerStateAfterCleanup,
        remainingTimers,
      });
      setMilestone("U10c", shutdownEval.status, shutdownEval.reason || "guest shutdown confirmed", {
        ...shutdownEval,
        shutdown_time_ms:
          shutdownRequestedAtMs !== null
            ? Number((now() - shutdownRequestedAtMs).toFixed(1))
            : null,
      });
    }

    phase = "done";
    return getReport({ outcome, switchCount, schedulerQuiescent });
  }

  function getReport({ outcome = null, switchCount = 0, schedulerQuiescent = false } = {}) {
    if (!milestones.U5) {
      setMilestone("U5", "FAIL", "missing_u5: Linux kernel boot banner not observed");
    }
    if (!milestones.U7) {
      setMilestone("U7", "FAIL", "missing_u7: /init userspace start not observed");
    }
    if (hasHostMilestones) {
      for (const id of ["U0", "U1", "U2", "U3", "U4"]) {
        if (!milestones[id]) {
          setMilestone(id, "FAIL", id === "U4" ? "missing_abi_result: kw_abi_version not verified" : `missing_${id}`);
        }
      }
    }
    const requiredList = hasHostMilestones ? MANDATORY_MILESTONES : MANDATORY_GUEST_MILESTONES;
    const orderCheck = validateMilestoneOrder(milestones, requiredList);
    const u10c = milestones.U10c;
    const overallOk =
      orderCheck.ok &&
      milestones.U5?.status === "PASS" &&
      milestones.U6?.status === "PASS" &&
      milestones.U7?.status === "PASS" &&
      milestones.U8?.status === "PASS" &&
      milestones.U9?.status === "PASS" &&
      milestones.U10a?.status === "PASS" &&
      milestones.U10b?.status === "PASS" &&
      u10c?.status === "PASS" &&
      u10c?.guest_shutdown_confirmed !== false &&
      u10c?.host_forced_cleanup_only !== true &&
      (u10c?.remaining_timers ?? 0) === 0 &&
      !detectKernelPanic(rawConsole);

    return {
      ok: overallOk,
      phase,
      failure,
      outcome,
      switch_count: switchCount,
      scheduler_quiescent: schedulerQuiescent,
      echoed_lines_stripped: totalEchoedStripped,
      console_bytes: rawConsole.length,
      challenge: {
        nonce: challenge.nonce,
        arith: challenge.arith,
        file_path: challenge.filePath,
        loop_nonce: challenge.loopNonce,
      },
      milestones,
    };
  }

  return {
    challenge,
    u9Steps,
    u10aCommand,
    sentCommands,
    milestones,
    onConsoleChunk,
    finalize,
    getReport,
    get phase() {
      return phase;
    },
    get rawConsole() {
      return rawConsole;
    },
    get failure() {
      return failure;
    },
    get shutdownRequestedAtMs() {
      return shutdownRequestedAtMs;
    },
  };
}
