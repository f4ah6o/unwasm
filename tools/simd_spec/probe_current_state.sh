#!/usr/bin/env bash
# S0: re-check the current decoder behavior on the pinned base tree.
#
# Usage: tools/simd_spec/probe_current_state.sh [target-dir]
# Requires: export PATH="$HOME/.moon/bin:$PATH"
#
# PASS criteria (all three):
#   1. v128_type.wasm      -> "Decoded:" (v128 value type is readable)
#   2. simd_const.wasm     -> "unsupported opcode 0x253" (0xFD is rejected)
#   3. control_i32.wasm    -> "Decoded:" (probe builder is not malformed)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BASE_SHA="c7585c2"
EVIDENCE="$ROOT/docs/simd/evidence/current_state.txt"
mkdir -p "$(dirname "$EVIDENCE")"
TARGET_DIR="${1:-$ROOT/../../.local/build/simd-s0}"
WORK="$ROOT/../../.local/build/simd-s0/probe_wasm"
OUT="$ROOT/../../.local/build/simd-s0/probe_out"

export PATH="$HOME/.moon/bin:$PATH"
rm -rf "$WORK" "$OUT"
mkdir -p "$WORK" "$OUT"
python3 "$SCRIPT_DIR/make_probe_wasm.py" "$WORK"

{
echo "# S0 current-state probe"
echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "head: $(git -C "$ROOT" rev-parse HEAD)"
if ! git -C "$ROOT" merge-base --is-ancestor "$BASE_SHA" HEAD; then
  echo "FAIL: base $BASE_SHA is not an ancestor of HEAD"
  exit 1
fi
echo "base-ok: $BASE_SHA (ancestor)"
echo "== build CLI (target-dir: $TARGET_DIR) =="
moon build --target native --target-dir "$TARGET_DIR" cmd/main >/dev/null

run_case() {
  local name="$1"
  local want="$2"
  local log="$OUT/$name.log"
  set +e
  moon run --target native --target-dir "$TARGET_DIR" cmd/main -- \
    "$WORK/$name.wasm" "$OUT/$name" >"$log" 2>&1
  local rc=$?
  set -e
  echo "== $name.wasm (exit $rc) =="
  sed -n '1,6p' "$log"
  if ! grep -q -- "$want" "$log"; then
    echo "FAIL: expected substring '$want' in $log" >&2
    return 1
  fi
  echo "PASS: found '$want'"
}

run_case v128_type "Decoded:"
run_case simd_const "unsupported opcode 0x253"
run_case control_i32 "Decoded:"

echo "== node WebAssembly SIMD oracle =="
ORACLE_OUT="$(node -e '
  const fs = require("fs");
  const bytes = fs.readFileSync(process.argv[1]);
  const inst = new WebAssembly.Instance(new WebAssembly.Module(bytes));
  process.stdout.write(String(inst.exports.f()));
' "$WORK/node_simd_oracle.wasm")"
echo "f() = $ORACLE_OUT (expected 42)"
if [ "$ORACLE_OUT" != "42" ]; then
  echo "FAIL: Node WebAssembly SIMD returned '$ORACLE_OUT', expected 42" >&2
  exit 1
fi
echo "PASS: Node WebAssembly SIMD executed v128.const/extract_lane"

echo "ALL PROBES PASSED"
} 2>&1 | tee "$EVIDENCE"
