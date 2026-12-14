#!/usr/bin/env bash
# S0: reproduce MoonBit V128 / moonbitlang/core/simd capability probe on the pinned toolchain.
# Usage: tools/simd_spec/probe_moonbit_simd.sh
# Requires: export PATH="$HOME/.moon/bin:$PATH"
# Writes the transcript to docs/simd/evidence/moonbit_simd.txt (committed).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
EVIDENCE="$ROOT/docs/simd/evidence/moonbit_simd.txt"
DIR="$ROOT/../../.local/build/simd-s0/mbt_probe"
mkdir -p "$(dirname "$EVIDENCE")"
rm -rf "$DIR" && mkdir -p "$DIR/src"

cat > "$DIR/moon.mod" <<'MOD'
name = "simdprobe"

version = "0.0.1"
MOD
cat > "$DIR/src/moon.pkg" <<'PKG'
import {
  "moonbitlang/core/simd" @simd,
}
options("allow-experimental-packages": ["moonbitlang/core/simd"])
warnings = "-alert_experimental"
PKG
cat > "$DIR/src/main.mbt" <<'MBT'
pub fn xor_lane(lo0 : Int64, hi0 : Int64, lo1 : Int64, hi1 : Int64, lane : Int32) -> UInt32 {
  let a = @simd.i32x4_const(
    (lo0.reinterpret_as_uint64() & 0xFFFFFFFFUL).to_uint(),
    ((lo0.reinterpret_as_uint64() >> 32).to_uint()),
    ((hi0.reinterpret_as_uint64() & 0xFFFFFFFFUL).to_uint()),
    ((hi0.reinterpret_as_uint64() >> 32).to_uint()),
  )
  let b = @simd.i32x4_const(
    (lo1.reinterpret_as_uint64() & 0xFFFFFFFFUL).to_uint(),
    ((lo1.reinterpret_as_uint64() >> 32).to_uint()),
    ((hi1.reinterpret_as_uint64() & 0xFFFFFFFFUL).to_uint()),
    ((hi1.reinterpret_as_uint64() >> 32).to_uint()),
  )
  @simd.i32x4_extract_lane(@simd.v128_xor(a, b), lane)
}
MBT
cat > "$DIR/src/main_wbtest.mbt" <<'MBT'
test "simd xor lane" {
  // lane0: 1 xor 3 = 2
  assert_eq(xor_lane(1L, 0L, 3L, 0L, 0).reinterpret_as_int(), 2)
}

test "simd xor high lane" {
  // lane3 = bits[127:96] = 0x11223344 xor 0x01020304 = 0x10203040
  assert_eq(
    xor_lane(0L, 0x1122334455667788L, 0L, 0x0102030405060708L, 3),
    0x10203040UL.to_uint(),
  )
}
MBT

FAILED=0
: > "$EVIDENCE"
log() { echo "$*" | tee -a "$EVIDENCE"; }

log "# MoonBit V128 / core-simd probe"
log "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "moon: $(moon version 2>&1 | head -1)"
log "moonc: $(moonc -v 2>&1 | head -1)"
for target in native wasm wasm-gc js; do
  log "== moon test --target $target =="
  out=$(cd "$DIR" && moon test --target "$target" 2>&1)
  rc=$?
  log "$(echo "$out" | tail -3)"
  log "exit=$rc"
  if [ "$rc" -ne 0 ] || ! echo "$out" | grep -q "failed: 0"; then
    log "TARGET_FAILED: $target"
    FAILED=1
  fi
done
if [ "$FAILED" -ne 0 ]; then
  echo "PROBE FAILED: at least one target failed (see $EVIDENCE)"
  exit 1
fi
echo "PROBE: all targets passed (see $EVIDENCE)"
