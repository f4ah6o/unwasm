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
grep -E 'rt.mem.atomic_store_i32((?80)?,' "$tmp/gen/chunk_000/funcs.mbt" >/dev/null
grep -E 'rt.mem.atomic_load_i32((?80)?)' "$tmp/gen/chunk_000/funcs.mbt" >/dev/null
moon run --target native tools/build_split_js -- "$tmp/gen" "$tmp/split"
node "$tests/workers.mjs" "$tmp"

# Check the owned shared-memory constructor on JS and the explicit native refusal.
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
  println("owned shared JS memory PASS")
}
MBT
(
  cd "$tmp/gen"
  moon run --target js probe
  if moon run --target native probe >"$tmp/native.log" 2>&1; then
    echo "native unexpectedly accepted shared memory" >&2
    exit 1
  fi
  if ! grep -F 'wasm2moon shared memory is supported only on the JS target' "$tmp/native.log"; then
    cat "$tmp/native.log" >&2
    exit 1
  fi
)
