# username/wasm2moon
## Proving optimization guards

Run `moon prove` from the module root with Z3 on PATH (Ubuntu: `sudo apt install z3`).
Linux CI requires a successful run with at least one proved goal. Z3 is only
needed for proofs, not for normal builds, tests, or generated programs.

`internal/div_guard` checks the shared i32/i64 signed division guard: success
requires a nonzero divisor fact and excludes the MIN / -1 pair. This assumes
sound range facts and the correct MIN argument; it does not prove range
inference or generated code. Keep `moon test` as a separate check.
