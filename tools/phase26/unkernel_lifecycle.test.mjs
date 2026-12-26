#!/usr/bin/env node
// Phase 26.0 Unkernel Lifecycle & Negative Test Suite
// Tests positive lifecycle transitions, echo separation, prompt detection,
// pure-JS audit, scheduler stop/quiescence, and all 9 required negative cases.

import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createCooperativeSwitchHost } from "../phase25/selective_async.mjs";
import {
  auditSplitJsPure,
  createRunChallenge,
  createUnkernelLifecycle,
  BOOT_MODES,
  defaultRunsForMode,
  evaluateShutdownOutcome,
  normalizeBootMode,
  summarizeModeRuns,
  extractGuestOutputLines,
  hasBusyBoxPrompt,
  isPromptLine,
} from "./unkernel_lifecycle.mjs";

function makeFixedChallenge() {
  return createRunChallenge({
    nonce: "a1b2c3d4e5f6",
    fileNonce: "f6e5d4c3b2a1",
    loopNonce: "012345abcdef",
    a: 23,
    b: 17,
    c: 19, // 23 * 17 + 19 = 410
    loopMul: 11,
    loopAdd: 200,
  });
}

function driveHappyPathU9(lc, ch, { switchCount = 12 } = {}) {
  lc.onConsoleChunk("Linux version 7.0.0-unkernel\r\n", { switchCount: 1 });
  lc.onConsoleChunk("Run /init as init process\r\n", { switchCount });
  lc.onConsoleChunk("~ # ", { switchCount });
  assert.equal(lc.milestones.U8?.status, "PASS");

  // 1. uname -a
  lc.onConsoleChunk(
    `${lc.sentCommands[0]}\r\nLinux unkernel 7.0.0 wasm32 GNU/Linux\r\n${ch.nonce}_U9_1_E0\r\n~ # `,
    { switchCount },
  );
  // 2. pwd
  lc.onConsoleChunk(
    `${lc.sentCommands[1]}\r\n/\r\n${ch.nonce}_U9_2_E0\r\n~ # `,
    { switchCount },
  );
  // 3. ls /
  lc.onConsoleChunk(
    `${lc.sentCommands[2]}\r\nbin dev etc init proc sys tmp usr\r\n${ch.nonce}_U9_3_E0\r\n~ # `,
    { switchCount },
  );
  // 4. cat /proc/version
  lc.onConsoleChunk(
    `${lc.sentCommands[3]}\r\nLinux version 7.0.0-unkernel (gcc) #1\r\n${ch.nonce}_U9_4_E0\r\n~ # `,
    { switchCount },
  );
  // 5. dynamic arithmetic challenge
  lc.onConsoleChunk(
    `${lc.sentCommands[4]}\r\n${ch.nonce}_ARITH:${ch.arith.expected}:EXIT:0\r\n~ # `,
    { switchCount },
  );
  // 6. file create
  lc.onConsoleChunk(
    `${lc.sentCommands[5]}\r\n${ch.nonce}_U9_6_E0\r\n~ # `,
    { switchCount },
  );
  // 7. file read
  lc.onConsoleChunk(
    `${lc.sentCommands[6]}\r\n${ch.fileNonce}\r\n${ch.nonce}_U9_7_E0\r\n~ # `,
    { switchCount },
  );
  // 8. file delete
  lc.onConsoleChunk(
    `${lc.sentCommands[7]}\r\n${ch.nonce}_U9_8_E0\r\n~ # `,
    { switchCount },
  );
}

function buildValidU10aOutput(ch) {
  const lines = ch.loop.expected.map(
    (e) => `${ch.loopNonce}_ITER_${e.iter}_VAL_${e.value}_E0`,
  );
  lines.push(`${ch.loopNonce}_U10A_E0`);
  return lines.join("\r\n");
}

// ============================================================================
// Positive Unit & End-to-End Lifecycle Tests
// ============================================================================

test("prompt detection is line-anchored and rejects mid-line # or $", () => {
  assert.equal(isPromptLine("~ # "), true);
  assert.equal(isPromptLine("/ # "), true);
  assert.equal(isPromptLine("/tmp # "), true);
  assert.equal(isPromptLine("root@unkernel:/# "), true);
  assert.equal(isPromptLine("\x1b[32m~ # \x1b[0m"), true);
  assert.equal(isPromptLine("echo hello # comment"), false);
  assert.equal(isPromptLine("value is $42"), false);
  assert.equal(hasBusyBoxPrompt("booting...\r\n~ # "), true);
  assert.equal(hasBusyBoxPrompt("~ # echo running\r\noutput"), false);
});

test("echo separation strips exact echoed commands and ANSI escapes", () => {
  const sent = ["echo a1b2_ARITH:$((23 * 17 + 19)):EXIT:$?"];
  const raw = `\x1b[0m~ # ${sent[0]}\r\na1b2_ARITH:410:EXIT:0\r\n~ # `;
  const { guestLines, echoedLinesStripped } = extractGuestOutputLines(raw, sent);
  assert.equal(echoedLinesStripped, 1);
  assert.deepEqual(guestLines, ["a1b2_ARITH:410:EXIT:0"]);
});

test("happy path: U5..U8, U9 (8 cmds), U10a (loop 1..5), U10b, U10c via proc_exit", () => {
  const ch = makeFixedChallenge();
  const sent = [];
  const lc = createUnkernelLifecycle({
    challenge: ch,
    pushStdin: (s) => sent.push(s.trim()),
  });

  driveHappyPathU9(lc, ch, { switchCount: 15 });
  assert.equal(lc.milestones.U9?.status, "PASS");
  assert.equal(lc.milestones.U9?.steps_passed, 8);

  // U10a
  lc.onConsoleChunk(
    `${lc.u10aCommand}\r\n${buildValidU10aOutput(ch)}\r\n~ # `,
    { switchCount: 25 },
  );
  assert.equal(lc.milestones.U10a?.status, "PASS");
  assert.equal(lc.milestones.U10b?.status, "PASS");
  assert.equal(sent[sent.length - 1], "poweroff -f");

  const report = lc.finalize({
    outcome: { kind: "proc_exit", code: 0 },
    switchCount: 30,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, true);
  assert.equal(report.milestones.U10c.status, "PASS");
  assert.equal(report.milestones.U10c.kind, "proc_exit");
});

test("happy path: U10c confirmed via kernel_powerdown + scheduler quiescence", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });

  driveHappyPathU9(lc, ch, { switchCount: 10 });
  lc.onConsoleChunk(
    `${lc.u10aCommand}\r\n${buildValidU10aOutput(ch)}\r\n~ # `,
    { switchCount: 20 },
  );
  const ev = lc.onConsoleChunk("reboot: Power down\r\n", { switchCount: 22 });
  assert.equal(ev?.kind, "kernel_powerdown");

  const report = lc.finalize({
    outcome: { kind: "kernel_powerdown", code: 0 },
    switchCount: 22,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, true);
  assert.equal(report.milestones.U10c.status, "PASS");
});

test("scheduler stop() cleanly resolves pending continuations and reaches quiescence", async () => {
  let forkCalls = 0;
  const switcher = createCooperativeSwitchHost({
    onFork: () => {
      forkCalls += 1;
    },
  });

  // Task 1 switches to task 2 (pending waiter created for task 1)
  const p1 = switcher.switchTo(1n, 2n, 1, 0);
  assert.equal(switcher.pendingCount, 1);
  assert.equal(switcher.isQuiescent, false);

  const res = switcher.stop("proc_exit");
  assert.equal(res.stopped, true);
  assert.equal(res.cancelledWaiters, 1);
  assert.equal(res.remainingTasks, 0);
  assert.equal(switcher.isQuiescent, true);
  assert.equal(switcher.pendingCount, 0);

  // Pending promise must resolve cleanly without hanging
  await p1;
  // Queued microtask fork must NOT execute after stop()
  await new Promise((r) => setImmediate(r));
  assert.equal(forkCalls, 0);
});

test("pure-JS audit passes clean JS and rejects WebAssembly/JSPI/embedded Wasm", () => {
  const dir = mkdtempSync(path.join(os.tmpdir(), "unwasm-p26-audit-"));
  try {
    writeFileSync(path.join(dir, "chunk_000.mjs"), "export function f(x) { return x + 1; }\n");
    const clean = auditSplitJsPure(dir);
    assert.equal(clean.pure_js_verified, true);

    writeFileSync(
      path.join(dir, "chunk_001.mjs"),
      "const s = new WebAssembly.Suspending(() => {}); const b = 'AGFzbQE=';\n",
    );
    const dirty = auditSplitJsPure(dir);
    assert.equal(dirty.pure_js_verified, false);
    assert.ok(dirty.webassembly_refs > 0);
    assert.ok(dirty.jspi_refs > 0);
    assert.ok(dirty.embedded_wasm_refs > 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// ============================================================================
// 9 Required Negative Test Cases
// ============================================================================

test("NEG 1: terminal echo only (no real guest output) must NEVER pass U9", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });

  lc.onConsoleChunk("Linux version 7.0.0\r\nRun /init as init process\r\n~ # ", { switchCount: 5 });
  // Echo the exact uname command back with prompt, but NO guest output
  lc.onConsoleChunk(`${lc.sentCommands[0]}\r\n~ # `, { switchCount: 6 });

  const report = lc.finalize({
    outcome: { kind: "timeout", code: -1 },
    switchCount: 6,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U9.status, "FAIL");
  assert.equal(report.milestones.U9.steps_passed, 0);
});

test("NEG 2: fake marker injected without command execution must NEVER pass", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });

  // Inject fake markers BEFORE prompt / BEFORE any command is sent
  lc.onConsoleChunk(
    `P25_ECHO_OK\r\nP25_U9_DONE\r\n${ch.nonce}_ARITH:${ch.arith.expected}:EXIT:0\r\n${ch.loopNonce}_U10A_E0\r\n`,
    { switchCount: 10 },
  );

  const report = lc.finalize({
    outcome: { kind: "proc_exit", code: 0 },
    switchCount: 10,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, false);
  assert.notEqual(report.milestones.U9.status, "PASS");
  assert.notEqual(report.milestones.U10a.status, "PASS");
  assert.notEqual(report.milestones.U10b.status, "PASS");
});

test("NEG 3: incomplete loop (missing iteration) must FAIL U10a", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });

  driveHappyPathU9(lc, ch, { switchCount: 10 });
  // Omit iteration 3
  const lines = ch.loop.expected
    .filter((e) => e.iter !== 3)
    .map((e) => `${ch.loopNonce}_ITER_${e.iter}_VAL_${e.value}_E0`);
  lines.push(`${ch.loopNonce}_U10A_E0`);
  lc.onConsoleChunk(`${lc.u10aCommand}\r\n${lines.join("\r\n")}\r\n~ # `, {
    switchCount: 15,
  });

  assert.equal(lc.milestones.U10a?.status, "FAIL");
  const report = lc.finalize({
    outcome: { kind: "proc_exit", code: 0 },
    switchCount: 15,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U10a.status, "FAIL");
});

test("NEG 4: wrong arithmetic result must FAIL U9", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });

  lc.onConsoleChunk("Linux version 7.0.0\r\nRun /init as init process\r\n~ # ", { switchCount: 5 });
  // Steps 1..4 pass
  lc.onConsoleChunk(
    `${lc.sentCommands[0]}\r\nLinux unkernel 7.0.0\r\n${ch.nonce}_U9_1_E0\r\n~ # `,
    { switchCount: 6 },
  );
  lc.onConsoleChunk(`${lc.sentCommands[1]}\r\n/\r\n${ch.nonce}_U9_2_E0\r\n~ # `, {
    switchCount: 7,
  });
  lc.onConsoleChunk(
    `${lc.sentCommands[2]}\r\nbin proc dev\r\n${ch.nonce}_U9_3_E0\r\n~ # `,
    { switchCount: 8 },
  );
  lc.onConsoleChunk(
    `${lc.sentCommands[3]}\r\nLinux version 7.0.0\r\n${ch.nonce}_U9_4_E0\r\n~ # `,
    { switchCount: 9 },
  );
  // Step 5: wrong arithmetic result (expected + 1)
  lc.onConsoleChunk(
    `${lc.sentCommands[4]}\r\n${ch.nonce}_ARITH:${ch.arith.expected + 1}:EXIT:0\r\n~ # `,
    { switchCount: 10 },
  );

  assert.equal(lc.milestones.U9?.status, "FAIL");
  assert.match(lc.milestones.U9.label, /wrong arithmetic result/);
});

test("NEG 5: poweroff failure (non-zero exit or applet not found) must FAIL/BLOCK U10c", () => {
  // Case 5a: poweroff applet missing -> BLOCKED
  const chA = makeFixedChallenge();
  const lcA = createUnkernelLifecycle({ challenge: chA });
  driveHappyPathU9(lcA, chA, { switchCount: 10 });
  lcA.onConsoleChunk(`${lcA.u10aCommand}\r\n${buildValidU10aOutput(chA)}\r\n~ # `, {
    switchCount: 15,
  });
  const evA = lcA.onConsoleChunk("sh: poweroff: not found\r\n~ # ", {
    switchCount: 16,
  });
  assert.equal(evA?.kind, "poweroff_error");
  assert.equal(evA?.status, "BLOCKED");
  const reportA = lcA.finalize({
    outcome: { kind: "timeout", code: -1 },
    switchCount: 16,
    schedulerQuiescent: true,
  });
  assert.equal(reportA.ok, false);
  assert.equal(reportA.milestones.U10c.status, "BLOCKED");

  // Case 5b: non-zero proc_exit -> FAIL
  const evalNz = evaluateShutdownOutcome({
    outcome: { kind: "proc_exit", code: 1 },
    consoleText: "",
    schedulerQuiescent: true,
    shutdownRequested: true,
  });
  assert.equal(evalNz.status, "FAIL");
  assert.equal(evalNz.confirmed, false);
});

test("NEG 6: scheduler hang (timeout without shutdown) must FAIL U10c", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });
  driveHappyPathU9(lc, ch, { switchCount: 10 });
  lc.onConsoleChunk(`${lc.u10aCommand}\r\n${buildValidU10aOutput(ch)}\r\n~ # `, {
    switchCount: 15,
  });
  // No proc_exit, no _start return, no kernel powerdown log -> timeout
  const report = lc.finalize({
    outcome: { kind: "timeout", code: -1 },
    switchCount: 15,
    schedulerQuiescent: false,
  });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U10c.status, "FAIL");
  assert.match(report.milestones.U10c.reason, /non_genuine_shutdown_kind:timeout/);
});

test("NEG 7: missing task switch (switchCount < 2) must FAIL U6 and overall run", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });

  const ev = lc.onConsoleChunk("Linux version 7.0.0\r\n~ # ", { switchCount: 1 });
  assert.equal(ev?.kind, "missing_task_switch");

  const report = lc.finalize({
    outcome: { kind: "proc_exit", code: 0 },
    switchCount: 1,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U6.status, "FAIL");
});

test("NEG 8: guest panic ('Kernel panic') must FAIL U10c and overall run", () => {
  const ch = makeFixedChallenge();
  const lc = createUnkernelLifecycle({ challenge: ch });
  driveHappyPathU9(lc, ch, { switchCount: 10 });

  const ev = lc.onConsoleChunk(
    "Kernel panic - not syncing: Attempted to kill init!\r\n",
    { switchCount: 12 },
  );
  assert.equal(ev?.kind, "kernel_panic");

  const report = lc.finalize({
    outcome: { kind: "proc_exit", code: 0 },
    switchCount: 12,
    schedulerQuiescent: true,
  });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U10c.status, "FAIL");
  assert.equal(report.milestones.U10c.label, "kernel_panic");
});

test("NEG 9: host forced termination (host timer / SIGKILL / u10_complete) cannot count as U10c PASS", () => {
  for (const kind of ["host_timer", "sigkill", "SIGKILL", "host_forced_termination", "u10_complete"]) {
    const res = evaluateShutdownOutcome({
      outcome: { kind, code: 0 },
      consoleText: "",
      schedulerQuiescent: true,
      shutdownRequested: true,
    });
    assert.equal(res.status, "FAIL", `Expected ${kind} to FAIL U10c`);
    assert.equal(res.confirmed, false, `Expected ${kind} not to confirm shutdown`);
  }
});


test("P26 recovery: missing U5 fails overallOk", () => {
  const challenge = createRunChallenge();
  const lc = createUnkernelLifecycle({ challenge });
  lc.onConsoleChunk("Run /init as init process\n/ # ", 3);
  const report = lc.finalize({ outcome: { kind: "proc_exit", code: 0 }, switchCount: 3, schedulerQuiescent: true });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U5.status, "FAIL");
});

test("P26 recovery: missing U7 fails overallOk", () => {
  const challenge = createRunChallenge();
  const lc = createUnkernelLifecycle({ challenge });
  lc.onConsoleChunk("Linux version 6.1.0\n/ # ", 3);
  const report = lc.finalize({ outcome: { kind: "proc_exit", code: 0 }, switchCount: 3, schedulerQuiescent: true });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U7.status, "FAIL");
});

test("P26 recovery: missing ABI result (U4) fails overallOk when host milestones supplied", () => {
  const challenge = createRunChallenge();
  const lc = createUnkernelLifecycle({
    challenge,
    initialMilestones: {
      U0: { id: "U0", status: "PASS", reached: true, at_ms: 1 },
      U1: { id: "U1", status: "PASS", reached: true, at_ms: 2 },
      U2: { id: "U2", status: "PASS", reached: true, at_ms: 3 },
      U3: { id: "U3", status: "PASS", reached: true, at_ms: 4 },
    },
  });
  const report = lc.finalize({ outcome: { kind: "proc_exit", code: 0 }, switchCount: 3, schedulerQuiescent: true });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U4.status, "FAIL");
});

test("P26 recovery: shell prompt only without U9/U10a/U10b fails overallOk", () => {
  const challenge = createRunChallenge();
  const lc = createUnkernelLifecycle({ challenge });
  lc.onConsoleChunk("Linux version 6.1.0\nRun /init as init process\n/ # ", { switchCount: 4 });
  const report = lc.finalize({ outcome: { kind: "proc_exit", code: 0 }, switchCount: 4, schedulerQuiescent: true });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U9.status, "FAIL");
});

test("P26 recovery: shell output before kernel initialization fails U8 and overallOk", () => {
  const challenge = createRunChallenge();
  const lc = createUnkernelLifecycle({ challenge });
  lc.onConsoleChunk("/ # ", { switchCount: 4 });
  const report = lc.finalize({ outcome: { kind: "proc_exit", code: 0 }, switchCount: 4, schedulerQuiescent: true });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U8.status, "FAIL");
});

test("P26 recovery: out-of-order events (/init before kernel banner) fail U7 and overallOk", () => {
  const challenge = createRunChallenge();
  const lc = createUnkernelLifecycle({ challenge });
  lc.onConsoleChunk("Run /init as init process\nLinux version 6.1.0\n", { switchCount: 4 });
  const report = lc.finalize({ outcome: { kind: "proc_exit", code: 0 }, switchCount: 4, schedulerQuiescent: true });
  assert.equal(report.ok, false);
  assert.equal(report.milestones.U7.status, "FAIL");
});

test("P26 recovery: scheduler cleanup independence records pre/post state and rejects host-only cleanup", () => {
  const res = evaluateShutdownOutcome({
    outcome: { kind: "timeout", code: -1 },
    consoleText: "",
    schedulerQuiescent: true,
    shutdownRequested: true,
    schedulerStateBeforeCleanup: { stopped: false, quiescent: false, pending_continuations: 2, active_tasks: 3 },
    hostCleanupResult: { cancelled: 2 },
    schedulerStateAfterCleanup: { stopped: true, quiescent: true, pending_continuations: 0, active_tasks: 0 },
    remainingTimers: 0,
  });
  assert.equal(res.status, "FAIL");
  assert.equal(res.guest_shutdown_confirmed, false);
  assert.equal(res.host_forced_cleanup_only, true);
  assert.equal(res.pending_continuations_before_cleanup, 2);
  assert.equal(res.active_tasks_before_cleanup, 3);
  assert.equal(res.scheduler_state_after_cleanup.quiescent, true);

  const leaked = evaluateShutdownOutcome({
    outcome: { kind: "proc_exit", code: 0 },
    consoleText: "",
    schedulerQuiescent: true,
    shutdownRequested: true,
    remainingTimers: 1,
  });
  assert.equal(leaked.status, "FAIL");
  assert.equal(leaked.remaining_timers, 1);
});

test("P26 recovery: Mode A/B/C cold-boot separation and run count defaults", () => {
  assert.equal(normalizeBootMode("cold-process"), BOOT_MODES.COLD_PROCESS);
  assert.equal(normalizeBootMode("fresh-instance"), BOOT_MODES.FRESH_INSTANCE);
  assert.equal(normalizeBootMode("warm-instance"), BOOT_MODES.WARM_INSTANCE);
  assert.equal(defaultRunsForMode("cold-process"), 5);
  assert.equal(defaultRunsForMode("fresh-instance"), 1);
  assert.equal(defaultRunsForMode("warm-instance"), 3);

  const coldTooFew = summarizeModeRuns("cold-process", [{ ok: true, metrics: { total_ms: 100 } }]);
  assert.equal(coldTooFew.ok, false);
  const coldOk = summarizeModeRuns(
    "cold-process",
    [100, 110, 120, 130, 140].map((t) => ({ ok: true, metrics: { total_ms: t } })),
  );
  assert.equal(coldOk.ok, true);
  assert.equal(coldOk.total_ms.median, 120);
});

test("Phase 29: isPromptLine accepts single-token label prefix like unkernel 'base ~ # '", () => {
  assert.equal(isPromptLine("\x1b[33mbase\x1b[0m ~ # "), true);
  assert.equal(isPromptLine("base ~ # "), true);
  assert.equal(isPromptLine("two words ~ # "), false);
});
