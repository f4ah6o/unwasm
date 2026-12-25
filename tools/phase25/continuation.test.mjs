#!/usr/bin/env node
// Phase 25 Step 3: Minimal Wasm Continuation & Task-Switching Tests (Pure JS, no WebAssembly)
// Tests:
//   1. 2-task ping-pong with 100,000+ context switches (bounded memory, O(1) stack depth)
//   2. 3-task round-robin
//   3. Deep suspend/resume (nested frames A -> B -> C -> switch_to)
//   4. Local preservation & loop containing yield
//   5. Linear memory visibility across tasks
//   6. Indirect call (call_indirect) yield
//   7. Selective transformation proof (sync helper stays synchronous)

import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import {
  applySelectiveAsync,
  createCooperativeSwitchHost,
  createRuntimeFromMeta,
} from "./selective_async.mjs";

const REPO_ROOT = path.resolve(
  path.dirname(new URL(import.meta.url).pathname),
  "../..",
);
const MOON_BIN = path.join(os.homedir(), ".moon/bin/moon");

// ============================================================================
// Minimal Wasm Binary Encoder
// ============================================================================

function uleb(v) {
  const out = [];
  let x = v >>> 0;
  do {
    let b = x & 0x7f;
    x >>>= 7;
    if (x !== 0) b |= 0x80;
    out.push(b);
  } while (x !== 0);
  return out;
}

function sleb(v) {
  const out = [];
  let x = BigInt(v);
  while (true) {
    const b = Number(x & 0x7fn);
    x >>= 7n;
    const done =
      (x === 0n && (b & 0x40) === 0) || (x === -1n && (b & 0x40) !== 0);
    out.push(done ? b : b | 0x80);
    if (done) break;
  }
  return out;
}

function strBytes(s) {
  const b = [...Buffer.from(s, "utf8")];
  return [...uleb(b.length), ...b];
}

function section(id, payload) {
  return [id, ...uleb(payload.length), ...payload];
}

function vec(items) {
  return [...uleb(items.length), ...items.flat()];
}

const I32 = 0x7f;
const I64 = 0x7e;

function funcType(params, results) {
  return [0x60, ...uleb(params.length), ...params, ...uleb(results.length), ...results];
}

function funcBody(locals, code) {
  const body = [...vec(locals), ...code, 0x0b];
  return [...uleb(body.length), ...body];
}

/**
 * Build a minimal Wasm module with:
 * - import 0: unkernel.wasm_switch_to(i64, i64, i32, i32) -> i64
 * - memory 0 (1 page)
 * - table 0 (funcref, for call_indirect)
 * - func 1: sync_add(i32, i32) -> i32  (purely synchronous, must NOT become async)
 * - func 2: leaf_yield(i64 prev, i64 next, i32 is_new) -> i64
 * - func 3: mid_frame(i64 prev, i64 next, i32 is_new, i32 delta) -> i64  (calls leaf_yield, preserves local)
 * - func 4: deep_frame(i64 prev, i64 next, i32 is_new, i32 a, i32 b) -> i64 (calls mid_frame, preserves locals)
 * - func 5: indirect_yield(i64 prev, i64 next, i32 is_new, i32 tbl_idx) -> i64 (calls via call_indirect)
 * - func 6: ret_from_fork(i64 prev, i64 next) -> ()
 *   Behavior driven by mem[0] (mode):
 *     mode 0: 2-task ping-pong (switches back to task 1 in a loop, incrementing mem[4] each time)
 *     mode 1: 3-task round-robin (task 2 -> task 3 -> task 1 -> task 2 ...)
 *     mode 2: deep + memory visibility + indirect yield worker
 * - func 7: run_ping_pong(i32 iters) -> i32
 * - func 8: run_round_robin(i32 rounds) -> i32
 * - func 9: run_deep_and_indirect(i32 a, i32 b) -> i32
 */
function buildTaskSwitchTestWasm() {
  // Types:
  // 0: (i64, i64, i32, i32) -> (i64)  [wasm_switch_to]
  // 1: (i32, i32) -> (i32)            [sync_add, run_deep_and_indirect]
  // 2: (i64, i64, i32) -> (i64)       [leaf_yield]
  // 3: (i64, i64, i32, i32) -> (i64)  [same as 0, for mid_frame / indirect_yield]
  // 4: (i64, i64, i32, i32, i32) -> (i64) [deep_frame]
  // 5: (i64, i64) -> ()               [ret_from_fork]
  // 6: (i32) -> (i32)                 [run_ping_pong, run_round_robin]
  const types = [
    funcType([I64, I64, I32, I32], [I64]), // 0
    funcType([I32, I32], [I32]),           // 1
    funcType([I64, I64, I32], [I64]),      // 2
    funcType([I64, I64, I32, I32, I32], [I64]), // 3
    funcType([I64, I64], []),              // 4
    funcType([I32], [I32]),                // 5
  ];

  // Imports: func 0 = unkernel.wasm_switch_to : type 0
  const imports = [
    [...strBytes("unkernel"), ...strBytes("wasm_switch_to"), 0x00, ...uleb(0)],
  ];

  // Functions (indices 1..9):
  const funcTypeIndices = [
    1, // f1: sync_add
    2, // f2: leaf_yield
    0, // f3: mid_frame
    3, // f4: deep_frame
    0, // f5: indirect_yield
    4, // f6: ret_from_fork
    5, // f7: run_ping_pong
    5, // f8: run_round_robin
    1, // f9: run_deep_and_indirect
  ];

  // Table 0: funcref, min 2, max 2 (slot 0 = f2 leaf_yield, slot 1 = f1 sync_add)
  const tables = [[0x70, 0x01, ...uleb(2), ...uleb(2)]];

  // Memory 0: min 1 page
  const memories = [[0x00, ...uleb(1)]];

  // Exports
  const exports = [
    [...strBytes("memory"), 0x02, ...uleb(0)],
    [...strBytes("sync_add"), 0x00, ...uleb(1)],
    [...strBytes("ret_from_fork"), 0x00, ...uleb(6)],
    [...strBytes("run_ping_pong"), 0x00, ...uleb(7)],
    [...strBytes("run_round_robin"), 0x00, ...uleb(8)],
    [...strBytes("run_deep_and_indirect"), 0x00, ...uleb(9)],
  ];

  // Element segment: table 0, offset 0, [f2, f1]
  const elems = [
    [0x00, 0x41, ...sleb(0), 0x0b, ...uleb(2), ...uleb(2), ...uleb(1)],
  ];

  // f1: sync_add(a, b) = a + b
  const f1 = funcBody([], [0x20, 0, 0x20, 1, 0x6a]);

  // f2: leaf_yield(prev, next, is_new) = wasm_switch_to(prev, next, is_new, 0)
  const f2 = funcBody([], [0x20, 0, 0x20, 1, 0x20, 2, 0x41, 0, 0x10, 0]);

  // f3: mid_frame(prev, next, is_new, delta) -> i64
  // local 4 = i64; r = leaf_yield(prev, next, is_new); return r + i64.extend_i32_s(delta)
  const f3 = funcBody(
    [[1, I64]],
    [
      0x20, 0, 0x20, 1, 0x20, 2, 0x10, 2, // call leaf_yield
      0x21, 4,                             // local.set 4
      0x20, 4,
      0x20, 3, 0xac,                       // i64.extend_i32_s(delta)
      0x7c,                                // i64.add
    ],
  );

  // f4: deep_frame(prev, next, is_new, a, b) -> i64
  // r = mid_frame(prev, next, is_new, a); return r + i64.extend_i32_s(b)
  const f4 = funcBody(
    [],
    [
      0x20, 0, 0x20, 1, 0x20, 2, 0x20, 3, 0x10, 3, // call mid_frame
      0x20, 4, 0xac,                                // i64.extend_i32_s(b)
      0x7c,                                         // i64.add
    ],
  );

  // f5: indirect_yield(prev, next, is_new, tbl_idx) -> i64
  // call_indirect type 2 (prev, next, is_new) [tbl_idx]
  const f5 = funcBody(
    [],
    [0x20, 0, 0x20, 1, 0x20, 2, 0x20, 3, 0x11, 2, 0],
  );

  // f6: ret_from_fork(prev: i64, next: i64) -> ()
  // mem[0] = mode (0 = ping-pong, 1 = 3-task RR, 2 = deep+mem worker)
  // mem[4] = counter
  // mem[8] = target iters
  // mem[12] = shared payload
  const f6 = funcBody(
    [[1, I32]], // local 2 = mode
    [
      0x41, 0, 0x28, 2, 0, // i32.load 0
      0x21, 2,             // local.set 2 (mode)

      // if mode == 0 (ping-pong worker, task 2):
      0x20, 2, 0x45,       // i32.eqz
      0x04, 0x40,          // if void
        0x03, 0x40,        // loop
          // mem[4] += 1
          0x41, 4,
          0x41, 4, 0x28, 2, 0,
          0x41, 1, 0x6a,
          0x36, 2, 0,
          // if mem[4] >= mem[8]: switch_to(next, 1, 0, 1 [prev_dead]); return
          0x41, 4, 0x28, 2, 0,
          0x41, 8, 0x28, 2, 0,
          0x4e, // i32.ge_s
          0x04, 0x40,
            0x20, 1, 0x42, 1, 0x41, 0, 0x41, 1, 0x10, 0, 0x1a, // switch_to(next, 1, 0, 1)
            0x0f, // return
          0x0b,
          // else switch_to(next, 1, 0, 0); br 0
          0x20, 1, 0x42, 1, 0x41, 0, 0x41, 0, 0x10, 0, 0x1a,
          0x0c, 0,
        0x0b,
      0x0b,

      // if mode == 1 (3-task round-robin):
      // task 2 switches to task 3 (is_new on first visit: mem[16] == 0)
      // task 3 switches to task 1
      0x20, 2, 0x41, 1, 0x46, // mode == 1
      0x04, 0x40,
        0x03, 0x40, // loop
          // mem[4] += 1
          0x41, 4,
          0x41, 4, 0x28, 2, 0,
          0x41, 1, 0x6a,
          0x36, 2, 0,
          // if next == 2:
          0x20, 1, 0x42, 2, 0x51, // i64.eq
          0x04, 0x40,
            // is_new = (mem[16] == 0) ? 1 : 0; mem[16] = 1
            0x41, 16, 0x28, 2, 0, 0x45,
            0x04, 0x40,
              0x41, 16, 0x41, 1, 0x36, 2, 0,
              0x20, 1, 0x42, 3, 0x41, 1, 0x41, 0, 0x10, 0, 0x1a, // switch_to(2, 3, 1, 0)
            0x05,
              // if mem[4] >= mem[8]: switch_to(2, 3, 0, 1); return
              0x41, 4, 0x28, 2, 0, 0x41, 8, 0x28, 2, 0, 0x4e,
              0x04, 0x40,
                0x20, 1, 0x42, 3, 0x41, 0, 0x41, 1, 0x10, 0, 0x1a,
                0x0f,
              0x0b,
              0x20, 1, 0x42, 3, 0x41, 0, 0x41, 0, 0x10, 0, 0x1a,
            0x0b,
          0x05,
            // task 3: switch back to task 1
            0x41, 4, 0x28, 2, 0, 0x41, 8, 0x28, 2, 0, 0x4e,
            0x04, 0x40,
              0x20, 1, 0x42, 1, 0x41, 0, 0x41, 1, 0x10, 0, 0x1a,
              0x0f,
            0x0b,
            0x20, 1, 0x42, 1, 0x41, 0, 0x41, 0, 0x10, 0, 0x1a,
          0x0b,
          0x0c, 0,
        0x0b,
      0x0b,

      // mode == 2 (deep + memory visibility + indirect yield worker):
      // mem[12] = mem[12] * 3 + 7; switch_to(next, 1, 0, 0);
      // mem[12] = mem[12] + 100; switch_to(next, 1, 0, 1);
      0x41, 12,
      0x41, 12, 0x28, 2, 0,
      0x41, 3, 0x6c,
      0x41, 7, 0x6a,
      0x36, 2, 0,
      0x20, 1, 0x42, 1, 0x41, 0, 0x41, 0, 0x10, 0, 0x1a,
      0x41, 12,
      0x41, 12, 0x28, 2, 0,
      0x41, ...sleb(100), 0x6a,
      0x36, 2, 0,
      0x20, 1, 0x42, 1, 0x41, 0, 0x41, 1, 0x10, 0, 0x1a,
    ],
  );

  // f7: run_ping_pong(iters: i32) -> i32
  // mem[0] = 0; mem[4] = 0; mem[8] = iters;
  // local 1 = i = 0; local 2 = acc = 0;
  // first switch_to(1, 2, 1, 0); then loop while i < iters - 1: switch_to(1, 2, 0, 0), acc += 1, i += 1
  // returns mem[4] + acc
  const f7 = funcBody(
    [[2, I32]], // local 1 = i, local 2 = acc
    [
      0x41, 0, 0x41, 0, 0x36, 2, 0, // mem[0] = 0
      0x41, 4, 0x41, 0, 0x36, 2, 0, // mem[4] = 0
      0x41, 8, 0x20, 0, 0x36, 2, 0, // mem[8] = iters
      // first switch: is_new = 1
      0x42, 1, 0x42, 2, 0x41, 1, 0x41, 0, 0x10, 0, 0x1a,
      0x41, 1, 0x21, 1, // i = 1
      0x41, 1, 0x21, 2, // acc = 1
      0x02, 0x40,       // block
        0x03, 0x40,     // loop
          0x20, 1, 0x20, 0, 0x4e, // i >= iters
          0x0d, 1,                // br_if 1
          0x42, 1, 0x42, 2, 0x41, 0, 0x41, 0, 0x10, 0, 0x1a,
          0x20, 1, 0x41, 1, 0x6a, 0x21, 1, // i += 1
          0x20, 2, 0x41, 1, 0x6a, 0x21, 2, // acc += 1
          0x0c, 0,
        0x0b,
      0x0b,
      0x41, 4, 0x28, 2, 0, // mem[4]
      0x20, 2,             // acc
      0x6a,                // mem[4] + acc
    ],
  );

  // f8: run_round_robin(rounds: i32) -> i32
  // mem[0] = 1; mem[4] = 0; mem[8] = rounds * 2; mem[16] = 0;
  // task 1 switches to task 2 (is_new=1 first, then is_new=0) `rounds` times
  // returns mem[4]
  const f8 = funcBody(
    [[1, I32]], // local 1 = i
    [
      0x41, 0, 0x41, 1, 0x36, 2, 0,          // mem[0] = 1
      0x41, 4, 0x41, 0, 0x36, 2, 0,          // mem[4] = 0
      0x41, 8, 0x20, 0, 0x41, 2, 0x6c, 0x36, 2, 0, // mem[8] = rounds * 2
      0x41, 16, 0x41, 0, 0x36, 2, 0,         // mem[16] = 0
      // first switch: task 1 -> task 2 (is_new = 1)
      0x42, 1, 0x42, 2, 0x41, 1, 0x41, 0, 0x10, 0, 0x1a,
      0x41, 1, 0x21, 1, // i = 1
      0x02, 0x40,
        0x03, 0x40,
          0x20, 1, 0x20, 0, 0x4e,
          0x0d, 1,
          0x42, 1, 0x42, 2, 0x41, 0, 0x41, 0, 0x10, 0, 0x1a,
          0x20, 1, 0x41, 1, 0x6a, 0x21, 1,
          0x0c, 0,
        0x0b,
      0x0b,
      0x41, 4, 0x28, 2, 0,
    ],
  );

  // f9: run_deep_and_indirect(a: i32, b: i32) -> i32
  // mem[0] = 2; mem[12] = a;
  // r1 = deep_frame(1, 2, 1, a, b)  -> returns 2 + a + b, mem[12] is now a*3+7
  // r2 = indirect_yield(1, 2, 0, 0) -> returns 2, mem[12] is now (a*3+7)+100
  // returns i32.wrap_i64(r1 + r2) + mem[12]
  const f9 = funcBody(
    [[2, I64]], // local 2 = r1, local 3 = r2
    [
      0x41, 0, 0x41, 2, 0x36, 2, 0, // mem[0] = 2
      0x41, 12, 0x20, 0, 0x36, 2, 0, // mem[12] = a
      0x42, 1, 0x42, 2, 0x41, 1, 0x20, 0, 0x20, 1, 0x10, 4, // deep_frame
      0x21, 2,
      0x42, 1, 0x42, 2, 0x41, 0, 0x41, 0, 0x10, 5, // indirect_yield
      0x21, 3,
      0x20, 2, 0x20, 3, 0x7c, 0xa7, // i32.wrap_i64(r1 + r2)
      0x41, 12, 0x28, 2, 0,         // mem[12]
      0x6a,
    ],
  );

  const codes = [f1, f2, f3, f4, f5, f6, f7, f8, f9];

  return Uint8Array.from([
    0x00, 0x61, 0x73, 0x6d, // magic
    0x01, 0x00, 0x00, 0x00, // version 1
    ...section(1, vec(types)),
    ...section(2, vec(imports)),
    ...section(3, vec(funcTypeIndices.map((t) => uleb(t)))),
    ...section(4, vec(tables)),
    ...section(5, vec(memories)),
    ...section(7, vec(exports)),
    ...section(9, vec(elems)),
    ...section(10, vec(codes)),
  ]);
}

// ============================================================================
// Test Suite
// ============================================================================

test("Phase 25 minimal continuation & task-switching suite (Pure JS, WebAssembly disabled)", async () => {
  const workDir = mkdtempSync(path.join(os.tmpdir(), "unwasm-p25-cont-"));
  const wasmPath = path.join(workDir, "task_switch.wasm");
  const genDir = path.join(workDir, "gen");
  const splitDir = path.join(workDir, "split_js");

  try {
    writeFileSync(wasmPath, buildTaskSwitchTestWasm());

    const env = {
      ...process.env,
      PATH: `${path.join(os.homedir(), ".moon/bin")}:${process.env.PATH || ""}`,
    };

    // 1. Transpile with unwasm
    execFileSync(
      MOON_BIN,
      ["run", "cmd/main", "--", wasmPath, genDir, "test/taskswitch"],
      { cwd: REPO_ROOT, env, stdio: "pipe" },
    );

    // 2. Build split JS (--no-minify so selective async transform can read clean JS)
    execFileSync(
      MOON_BIN,
      ["run", "tools/build_split_js", "--", genDir, splitDir, "--no-minify"],
      { cwd: REPO_ROOT, env, stdio: "pipe" },
    );

    // 3. Apply selective async/await transformation
    const metaPath = path.join(genDir, "w2m_meta.json");
    const stats = applySelectiveAsync(splitDir, metaPath);
    assert.ok(stats.asyncFuncs > 0, "Expected at least one async function");
    assert.ok(
      stats.asyncFuncs < stats.totalFuncs,
      `Expected selective transform (${stats.asyncFuncs} < ${stats.totalFuncs})`,
    );

    // 4. Disable globalThis.WebAssembly completely!
    const savedWebAssembly = globalThis.WebAssembly;
    Object.defineProperty(globalThis, "WebAssembly", {
      value: undefined,
      configurable: true,
      writable: true,
    });

    try {
      assert.equal(typeof globalThis.WebAssembly, "undefined");

      // Load generated split JS module
      const idxMod = await import(
        pathToFileURL(path.join(splitDir, "index.mjs")).href
      );
      const meta = JSON.parse(readFileSync(metaPath, "utf8"));

      let retFromForkFn = null;
      const switcher = createCooperativeSwitchHost({
        onFork: (prev, next) => retFromForkFn(rt, prev, next),
        onError: (err) => {
          throw err;
        },
      });
      const host = {
        unkernel_wasm_switch_to: switcher.importFn,
      };
      const rt = createRuntimeFromMeta(meta, host);
      await idxMod.registerAll(rt);

      // Look up exported functions via w2m_meta.json
      const exportByName = new Map();
      for (const [sig, slot, _cname, fname] of meta.chunkAssigns || []) {
        exportByName.set(fname, rt[sig][slot]);
      }
      // f_1 = sync_add, f_6 = ret_from_fork, f_7 = run_ping_pong,
      // f_8 = run_round_robin, f_9 = run_deep_and_indirect
      const syncAdd = exportByName.get("f_1");
      retFromForkFn = exportByName.get("f_6");
      const runPingPong = exportByName.get("f_7");
      const runRoundRobin = exportByName.get("f_8");
      const runDeepAndIndirect = exportByName.get("f_9");

      assert.ok(syncAdd && retFromForkFn && runPingPong && runRoundRobin && runDeepAndIndirect);

      // Test A: Selective transformation proof — sync_add MUST remain synchronous!
      assert.equal(
        syncAdd.constructor.name,
        "Function",
        "sync_add must remain a synchronous Function, not AsyncFunction",
      );
      assert.equal(syncAdd(rt, 19, 23), 42);

      // Test B: Deep suspend/resume + local preservation + memory visibility + indirect call yield
      // a = 10, b = 5:
      //   deep_frame returns prev_from_task2 (2) + a (10) + b (5) = 17
      //   indirect_yield returns prev_from_task2 (2)
      //   mem[12] = (10 * 3 + 7) + 100 = 137
      //   total = 17 + 2 + 137 = 156
      const deepRes = await runDeepAndIndirect(rt, 10, 5);
      assert.equal(deepRes, 156, "deep + local preservation + memory visibility + call_indirect yield");

      // Test C: 3-task round-robin (100 rounds = 300 switches)
      const rrRes = await runRoundRobin(rt, 100);
      assert.equal(rrRes, 200, "3-task round-robin counter");

      // Test D: 2-task ping-pong with 100,000+ context switches (50,000 iterations * 2 = 100,000 switches)
      const switchesBefore = switcher.switchCount;
      const heapBefore = process.memoryUsage().heapUsed;
      const ppRes = await runPingPong(rt, 50_000);
      const heapAfter = process.memoryUsage().heapUsed;
      const totalSwitches = switcher.switchCount - switchesBefore;

      assert.equal(ppRes, 100_000, "2-task ping-pong 50,000 iterations");
      assert.ok(
        totalSwitches >= 100_000,
        `Expected >= 100,000 context switches, got ${totalSwitches}`,
      );
      assert.ok(
        switcher.maxLiveTasks <= 4,
        `Expected bounded live tasks, got ${switcher.maxLiveTasks}`,
      );
      const heapDeltaMb = (heapAfter - heapBefore) / (1024 * 1024);
      assert.ok(
        heapDeltaMb < 64,
        `Expected bounded memory growth (< 64 MB), got ${heapDeltaMb.toFixed(2)} MB`,
      );
    } finally {
      Object.defineProperty(globalThis, "WebAssembly", {
        value: savedWebAssembly,
        configurable: true,
        writable: true,
      });
    }
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
