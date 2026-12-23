# Step 2 loop unrolling differential tests

`run.mjs` exercises the adaptive loop-unrolling pass (`internal/moon_backend/loop_unroll.mbt`)
against the original Wasm executed by V8 (Node's `WebAssembly`).

```sh
node tools/loop_unroll/run.mjs
# optional:
node tools/loop_unroll/run.mjs --targets native,js,wasm-gc --keep
```

What it checks for K1-K4 (`tools/perf_compare/workloads.mjs`):

- `f(n)` values for many lengths, including residuals 0..9 and non-multiples of
  4/8/16, on the generated MoonBit `wasm` target executed in V8 (trap equivalence
  included).
- Direct kernel calls (`sum`/`axpy`/`dot`/`copy`) for normal, zero-trip,
  last-1-byte-OOB, second-iteration-OOB, and `u32` wrap-boundary arguments.
- The same V8-oracle values embedded in a generated MoonBit test package and run
  with `moon test --target native|js|wasm-gc`.
- A side-effecting loop (`mem[i] = 0xCD` before a trapping load) comparing the
  memory bytes after the trap between the original Wasm and the generated
  slow-path loop (multi-iteration guard-fail and `u32` wrap base).
- Extra loop shapes: a do-while bottom-exit sum loop and a parallel-pointer
  (`p += 4; q += 4`) copy loop, compared against the V8 oracle.

Last local run: `checks=407 failures=0`.
