# Verify generated shared-memory atomics

Run `bash tools/check_shared_atomics/check.sh` from the repository, using
MoonBit 1.0.0-rc2+, wasm-tools 1.264.0, and a Node version supporting
`Promise.withResolvers` and worker threads.

The fixture instantiates the original Wasm (oracle) and separately runs
the ESM generated from MoonBit. It verifies waits and wakes across real
workers (including raw Wasm ↔ converted JS), contended i32/i64 RMW,
unsigned narrow CAS, wraparound, alignment and bounds traps, and growth
visible across workers. It also checks that safe-address optimizations
do not replace shared atomic loads/stores with ordinary memory accesses.

The split host supplies `rt.mem.w2m_memory` (the imported shared
`WebAssembly.Memory`), `data` (a live Uint8Array of its entire buffer),
`pages`, `byte_len`, and `max_pages`. The worker host remains responsible
for instance-local state and memory initialization. The JS target uses
little-endian typed arrays, a browser/Node shared memory, and a worker
for blocking waits. Generated shared-memory allocation and growth are
limited to the existing runtime's 31-bit address range. Non-JS targets
(native / wasm) do not have `SharedArrayBuffer` and fall back to the
single-threaded scalar memory and atomics implementation (`atomic_notify`
returns `0`; `atomic_wait` returns `2` / timed-out on match) rather than
concurrent multi-worker synchronization.
This test is not a DuckDB pthread or browser integration test.
