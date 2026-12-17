# Pure MoonBit QuickJS (`unwasm` example)

Transpiles upstream `bellard/quickjs` (`quickjs.c`, `libregexp.c`, `libunicode.c`, `cutils.c`, `dtoa.c`) via `clang --target=wasm32-wasi` + `unwasm --inline-data --override memcpy,memmove,memset --drop-overridden` into a 100% Pure MoonBit ES2023 engine demonstrating:

- **Function Overrides (`@rt.Overrides`)**: C `memcpy`, `memmove`, and `memset` bodies are dropped at transpile time (`--drop-overridden`) and replaced with Pure MoonBit `@rt.Memory::copy` / `@rt.Memory::fill` hooks with call telemetry (`QuickJS::override_stats()`).
- **Snapshot / Restore & VM Fork (`Runtime::snapshot` / `restore`)**: `QuickJS::snapshot()` / `QuickJS::restore(bytes)` / `QuickJS::from_snapshot(bytes)` serialize the live QuickJS heap into a sparse `W2MS` binary snapshot for instant time-travel rollback or cold-start-free VM cloning.
- **JS Evaluation & Host Callbacks**: `QuickJS::eval(code)` (with exception capture) and `hostLog(...)` callbacks from JS into MoonBit.

## Build & Test (all 4 targets: `wasm`, `wasm-gc`, `js`, `native`)

Requires `clang`, `lld` (`wasm-ld`), `wasi-libc`, and `moon`.

```bash
moon run tools/build_example -- quickjs /tmp/quickjs_pure
```

## API

```moonbit
let js1 = @quickjs.QuickJS::new()
let _ = js1.eval("let count = 10; function inc(n) { count += n; return count; } inc(5)")
let snap = js1.snapshot()

// Fork a brand-new VM directly from the snapshot (skipping qjs_init & prelude)
let js2 = @quickjs.QuickJS::from_snapshot(snap).unwrap()
let _ = js1.eval("inc(100)") // Ok("115")
let _ = js2.eval("inc(1)")   // Ok("16")

// Roll back js1 to the snapshot
let _ = js1.restore(snap)
let _ = js1.eval("count")    // Ok("15")
```
