# Phase 24 Remaining Issues & Next Steps

1. **unkernel `U6`–`U8` boot (`wasm_switch_to`)**: Full-fidelity Pure-JS task switching without JSPI or `WebAssembly` requires Asyncify-style scoped state-machine lowering (preserving stack frames across yield points).
2. **`emscripten-core.mjs` & `emitter_pkg.mbt` runtime overhead**: Per-call `BigInt.asIntN`/`asUintN`/`splitOk`/`unwrapSplit` and unconditional `Snapshot`/`restore` closure allocation remain high-value targets for DuckDB-Wasm startup/SQL speedups.
3. **Chunk-level parallel lowering**: MoonBit stdlib lacks OS threads; multi-process chunk lowering via `@async.all(..., max_concurrency=N)` + `@async/process.spawn` is a promising Phase 25 candidate.
4. **SROA coverage expansion**: Adding safe non-wrapping pointer arithmetic provenance (`sroa-d1:wrap-unproven`) and cross-block domination can expand beyond the initial exact-match linear-region D1 forwarding.
