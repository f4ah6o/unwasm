# Phase 24 unkernel Pure-JS Boot Proof (`U0`–`U5`)

With `globalThis.WebAssembly = undefined` and `--data-bin data.bin`:

- **Fixture**: `unkernel-up.wasm` (`11,081,691` B, SHA-256 `00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69`)
- **U0–U2**: Transpiled (`--fast-memory --max-control-depth 1024 --override ".La64.jit.*,.Lemu.jitcore.*" --drop-overridden`), built to `probe_entry.js` (`268,046,566` B unminified, `webassembly_refs: 0`, `dot_wasm_refs: 0`).
- **U3**: `create_instance` completed in **`139.5 ms`**.
- **U4**: `kw_abi_version() = 7`, `linux_banner` = `"Linux version 7.3.8+ (unkernel@unkernel) (Ubuntu clang version 22.1.8 ..."`, `_start()` ran **`516.9 ms`**.
- **U5**: Emitted **`2,088` bytes** of actual Linux boot log (144 `fd_write` calls) through `VFS: Finished mounting rootfs on nullfs`.
- **U6 boundary**: Cleanly stopped at `HOST_STOP:wasm_switch_to(prev=1025792,next=12868992,is_new=1,prev_dead=0)`.

Full-fidelity `U6`–`U8` boot requires Asyncify-style scoped state-machine lowering for `wasm_switch_to` (tracked in `remaining-issues.md`).
