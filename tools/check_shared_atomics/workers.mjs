function withResolvers() {
  let resolve, reject;
  const promise = new Promise((res, rej) => { resolve = res; reject = rej; });
  return { promise, resolve, reject };
}

// Differential test of actual Wasm vs emitted/split MoonBit in Node workers.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';
import { Worker, isMainThread, parentPort, workerData } from 'node:worker_threads';

const unsigned = x => typeof x === 'bigint' ? BigInt.asUintN(64, x) : x;
const signed = x => typeof x === 'bigint' ? BigInt.asIntN(64, x) : x;
const MAX_SHARED_PAGES = 32767;
// (module (import "" "" (memory 0 32767 shared)))
const sharedMemoryMaxCheckModule = new WebAssembly.Module(new Uint8Array([
  0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
  0x02, 0x09, 0x01, 0x00, 0x00, 0x02, 0x03, 0x00, 0xff, 0xff, 0x01,
]));

function assertSharedMemoryMaxPages(memory) {
  if (!(memory instanceof WebAssembly.Memory) || !(memory.buffer instanceof SharedArrayBuffer)) {
    throw new TypeError('expected a shared WebAssembly.Memory');
  }
  if (memory.buffer.byteLength > MAX_SHARED_PAGES * 65536) {
    throw new WebAssembly.RuntimeError(
      `shared memory exceeds generated 31-bit address range (${MAX_SHARED_PAGES} pages)`,
    );
  }
  try {
    new WebAssembly.Instance(sharedMemoryMaxCheckModule, { '': { '': memory } });
  } catch (error) {
    if (error instanceof WebAssembly.LinkError) {
      throw new WebAssembly.RuntimeError(
        `shared memory maximum exceeds generated 31-bit address range (${MAX_SHARED_PAGES} pages)`,
        { cause: error },
      );
    }
    throw error;
  }
}

async function makeInstance(root, mode, memory) {
  if (mode === 'wasm') {
    const input = await readFile(resolve(root, 'fixture.wasm'));
    return (await WebAssembly.instantiate(input, { env: { memory } })).instance.exports;
  }
  assert.equal(mode, 'moonbit');
  assertSharedMemoryMaxPages(memory);
  const metadata = JSON.parse(await readFile(resolve(root, 'gen/w2m_meta.json'), 'utf8'));
  const { registerAll } = await import(pathToFileURL(resolve(root, 'split/index.mjs')));
  assert.equal(metadata.memShared, true);
  let bytes;
  const rt = {
    mem: {
      w2m_memory: memory,
      get data() {
        const buffer = memory.buffer;
        if (!bytes || bytes.buffer !== buffer) bytes = new Uint8Array(buffer);
        return bytes;
      },
      get pages() { return memory.buffer.byteLength / 65536; },
      get byte_len() { return memory.buffer.byteLength; },
      max_pages: Math.min(metadata.memMax, MAX_SHARED_PAGES),
    },
  };
  for (const [name, count] of Object.entries(metadata.sigLengths)) rt[name] = Array(count);
  registerAll(rt);
  return Object.fromEntries(Object.entries(metadata.exportsFn).map(([name, [sig, slot]]) => {
    const fn = rt[sig][slot];
    assert.equal(typeof fn, 'function', 'missing split export ' + name);
    return [name, (...args) => signed(fn(rt, ...args.map(unsigned)))];
  }));
}

if (!isMainThread) {
  const { root, mode, memory, job, barrier } = workerData;
  const engine = await makeInstance(root, mode, memory);
  parentPort.postMessage({ phase: 'ready' });
  let result;
  switch (job) {
    case 'wait32':
      result = engine.wait32(0, 0, -1n);
      break;
    case 'wait64':
      result = engine.wait64(8, -1n, -1n);
      break;
    case 'wait-status':
      result = [
        engine.wait32(4, 99, -1n),
        engine.wait32(4, 0, 0n),
        engine.wait64(8, 99n, -1n),
        engine.wait64(8, -1n, 0n),
      ];
      break;
    case 'increment':
      for (let i = 0; i < 50_000; i++) {
        engine.add32(16, 1);
        engine.add64(24, 1n);
      }
      result = true;
      break;
    case 'grow':
      result = engine.grow(1);
      engine.add32(65536, 99);
      break;
    case 'race-grow': {
      const gate = new Int32Array(barrier);
      Atomics.add(gate, 0, 1);
      while (Atomics.load(gate, 0) < 2) {
        // Spin briefly so both workers invoke grow(1) concurrently.
      }
      result = engine.grow(1);
      break;
    }
    default:
      throw new Error('unexpected worker job ' + job);
  }
  parentPort.postMessage({ phase: 'done', result });
} else {
  const root = resolve(process.argv[2]);
  const active = new Set();
  function spawn(mode, memory, job, extra = {}) {
    const worker = new Worker(new URL(import.meta.url), {
      workerData: { root, mode, memory, job, ...extra },
    });
    active.add(worker);
    const ready = withResolvers();
    const done = withResolvers();
    // Make a crash visible even if it precedes the caller waiting for a phase.
    ready.promise.catch(() => {});
    done.promise.catch(() => {});
    worker.on('message', ({ phase, result }) => {
      if (phase === 'ready') ready.resolve();
      if (phase === 'done') done.resolve(result);
    });
    worker.once('error', error => {
      ready.reject(error);
      done.reject(error);
    });
    worker.once('exit', code => {
      active.delete(worker);
      const error = new Error('worker exited before completion, code ' + code);
      ready.reject(error);
      done.reject(error);
    });
    return { ready: ready.promise, done: done.promise };
  }
  async function testWake(memory, notifier, waiterMode, width, count) {
    const waiting = spawn(waiterMode, memory, width === 32 ? 'wait32' : 'wait64');
    await waiting.ready;
    const addr = width === 32 ? 0 : 8;
    const limit = Date.now() + 3_000;
    // Ready is sent before sleeping. Poll notify until it synchronously
    // witnesses an agent registered on exactly this shared wait queue.
    let woken;
    do {
      woken = notifier.notify(addr, count);
      if (!woken) await sleep(1);
    } while (!woken && Date.now() < limit);
    assert.equal(woken, 1, 'cross-worker notify must actually wake a waiter');
    assert.equal(await waiting.done, 0, 'wait returned before a real wake');
  }
  async function run(mode, alternate) {
    const memory = new WebAssembly.Memory({ initial: 1, maximum: 4, shared: true });
    const engine = await makeInstance(root, mode, memory);
    assert.equal(engine.notify(0, 0), 0);
    engine.atomic_store64(8, -1n);
    engine.fence();
    await testWake(memory, engine, alternate, 32, -1); // unsigned Wasm count
    await testWake(memory, engine, alternate, 64, 1);
    assert.deepEqual(await spawn(mode, memory, 'wait-status').done, [1, 2, 1, 2]);
    await Promise.all([
      spawn(mode, memory, 'increment').done,
      spawn(alternate, memory, 'increment').done,
    ]);
    assert.equal(engine.add32(16, 0), 100_000);
    assert.equal(engine.add64(24, 0n), 100_000n);

    engine.aligned_store(-1);
    assert.equal(engine.aligned_load(), -1);
    engine.atomic_store16(32, -1);
    assert.equal(engine.atomic_load16(32), 65535);
    assert.equal(engine.atomic_cas16(32, 0x1ffff, 4), 65535);
    assert.equal(engine.atomic_load16(32), 4);
    engine.atomic_store32(36, -1n);
    assert.equal(engine.atomic_load32(36), 0xffff_ffffn);
    assert.equal(engine.atomic_cas32(36, 0x1_ffff_ffffn, 7n), 0xffff_ffffn);
    assert.equal(engine.atomic_load32(36), 7n);
    engine.atomic_store64(40, -1n);
    assert.equal(engine.atomic_cas64(40, -1n, 0x7fff_ffff_ffff_ffffn), -1n);
    assert.equal(engine.add64(40, 1n), 0x7fff_ffff_ffff_ffffn);
    assert.equal(engine.atomic_load64(40), -0x8000_0000_0000_0000n);
    assert.throws(() => engine.add32(3, 0), /unaligned|alignment/i);
    assert.throws(() => engine.add64(65536, 1n), /out of bounds/i);

    assert.equal(engine.size(), 1);
    assert.equal(await spawn(alternate, memory, 'grow').done, 1);
    assert.equal(engine.size(), 2);
    assert.equal(engine.add32(65536, 0), 99);
    assert.equal(engine.grow(-1), -1);
    assert.equal(engine.grow(2), 2);
    assert.equal(engine.grow(1), -1);
    assert.equal(engine.size(), 4);
  }
  async function testSharedMemoryBoundsAndRace() {
    // 1. External shared memory with maximum > 32767 must be rejected at instantiation.
    for (const badMax of [32768, 65536]) {
      const overMem = new WebAssembly.Memory({ initial: 1, maximum: badMax, shared: true });
      await assert.rejects(
        () => makeInstance(root, 'moonbit', overMem),
        /31-bit address range/,
        `expected external shared memory with maximum=${badMax} to be rejected`,
      );
    }
    // 2. External shared memory with maximum == 32767 must be accepted.
    const maxAllowedMem = new WebAssembly.Memory({ initial: 1, maximum: 32767, shared: true });
    const maxEngine = await makeInstance(root, 'moonbit', maxAllowedMem);
    assert.equal(maxEngine.size(), 1);
    assert.equal(maxEngine.grow(32767), -1);
    assert.equal(maxEngine.size(), 1);

    // 3. Two workers racing grow(1) with 1 page remaining: exactly one wins,
    //    the other returns -1, and final page count never exceeds maximum.
    const raceMem = new WebAssembly.Memory({ initial: 3, maximum: 4, shared: true });
    const raceEngine = await makeInstance(root, 'moonbit', raceMem);
    const barrier = new SharedArrayBuffer(4);
    const results = await Promise.all([
      spawn('moonbit', raceMem, 'race-grow', { barrier }).done,
      spawn('moonbit', raceMem, 'race-grow', { barrier }).done,
    ]);
    results.sort((a, b) => a - b);
    assert.deepEqual(results, [-1, 3], 'concurrent grow at cap must have exactly one winner and one -1');
    assert.equal(raceEngine.size(), 4);
    // 4. Subsequent grow at limit returns -1 and leaves page count unchanged.
    assert.equal(raceEngine.grow(1), -1);
    assert.equal(raceEngine.size(), 4);
    assert.equal(raceEngine.grow(-1), -1);
    assert.equal(raceEngine.size(), 4);
    assert.equal(raceEngine.grow(0), 4);
    assert.equal(raceEngine.size(), 4);
  }
  let deadline;
  try {
    await Promise.race([
      (async () => {
        await run('wasm', 'wasm');
        await run('moonbit', 'moonbit');
        await run('wasm', 'moonbit');
        await run('moonbit', 'wasm');
        await testSharedMemoryBoundsAndRace();
      })(),
      new Promise((_, reject) => {
        deadline = setTimeout(() => reject(new Error('worker test deadline exceeded')), 30_000);
      }),
    ]);
    console.log('Shared atomics PASS: Wasm, generated JS, and mixed worker pairs');
  } finally {
    clearTimeout(deadline);
    await Promise.allSettled([...active].map(worker => worker.terminate()));
  }
}
