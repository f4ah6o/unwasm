#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tests="$root/tools/check_shared_atomics"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cd "$root"
wasm-tools parse "$tests/fixture.wat" -o "$tmp/fixture.wasm"
moon build --target native cmd/main
_build/native/debug/build/cmd/main/main.exe "$tmp/fixture.wasm" "$tmp/gen" test/atomics
# Optimizations must not turn constant-aligned atomic accesses into plain loads/stores.
grep -E 'rt\.mem\.atomic_store_i32\((@rt\.mem_addr\(80, 0\)|80),' "$tmp/gen/chunk_000/funcs.mbt" >/dev/null
grep -E 'rt\.mem\.atomic_load_i32\((@rt\.mem_addr\(80, 0\)|80)\)' "$tmp/gen/chunk_000/funcs.mbt" >/dev/null
moon run --target native tools/build_split_js -- "$tmp/gen" "$tmp/split"
node "$tests/workers.mjs" "$tmp"

# Check the owned shared-memory constructor on JS and the single-threaded native scalar fallback.
mkdir "$tmp/gen/probe"
cat >"$tmp/gen/probe/moon.pkg" <<'PKG'
import {
  "test/atomics/rt" @rt,
}

pkgtype(kind: "executable")
PKG
cat >"$tmp/gen/probe/main.mbt" <<'MBT'
fn main {
  let mem = @rt.Memory::new(0, 2)
  mem.atomic_fence()
  if mem.grow(1) != 0 { abort("expected shared memory.grow to succeed") }
  mem.store_i32(0, 42)
  if mem.atomic_load_i32(0) != 42 { abort("expected shared value 42") }
  let capped = @rt.Memory::new(1, 65536)
  if capped.grow(32767) != -1 { abort("expected grow past 32767 cap to fail") }
  if capped.pages != 1 { abort("expected failed grow to leave pages unchanged") }
  println("owned shared memory probe PASS")
}
MBT
(
  cd "$tmp/gen"
  echo "[js] running owned shared-memory probe (SharedArrayBuffer + Atomics)"
  moon run --target js probe
  echo "[native] running single-threaded scalar fallback probe"
  moon run --target native probe
)
