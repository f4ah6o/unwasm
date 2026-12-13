#!/usr/bin/env bash
set -euo pipefail

# End-to-end negative CLI tests for tools/roundtrip:
# 1. Positive replay of smoke/sample_case.json
# 2. 1-bit tampered expected value -> MUST fail via actual comparison (expected_oracle_mismatch)
# 3. Malformed JSON -> MUST fail non-zero
# 4. Missing Wasm file -> MUST fail non-zero
# 5. Corrupt Wasm / SHA-256 mismatch -> MUST fail non-zero
# 6. Zero targets -> MUST fail non-zero
# 7. Standalone --oracle wasm5 -> MUST succeed
# 8. Unavailable wasm5 binary with --oracle wasm5 -> MUST fail (no silent fallback to engine)
# 9. Test-only conditional 1-bit fault shrinking -> minimized_nodes < original_nodes,
#    and separate-process replay of both original and minimized cases reproduces
#    the failure with fault and passes without fault.

SMOKE_DIR="${1:?usage: verify_cli_negative_and_shrink.sh <smoke_out_dir>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

RT_BIN="./_build/native/release/build/tools/roundtrip/roundtrip.exe"
if [ ! -x "$RT_BIN" ]; then
  moon build --target native --release tools/roundtrip
fi

expect_fail() {
  local label="$1"
  local pattern="$2"
  shift 2
  set +e
  local out
  out=$("$@" 2>&1)
  local rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    echo "FAIL [$label]: expected non-zero exit, got 0"
    echo "$out"
    exit 1
  fi
  if [ -n "$pattern" ] && ! printf '%s\n' "$out" | grep -qiE "$pattern"; then
    echo "FAIL [$label]: expected output matching /$pattern/, got:"
    echo "$out"
    exit 1
  fi
  echo "PASS negative [$label] (rc=$rc)"
}

# 1. Positive replay
"$RT_BIN" --replay "$SMOKE_DIR/sample_case.json" --out "$WORK/replay_ok"
echo "PASS positive replay"

# 2. 1-bit tampered expected value (must fail at real comparison, NOT schema)
mkdir -p "$WORK/tamper/inputs"
cp "$SMOKE_DIR/inputs/moonc_probe.wasm" "$WORK/tamper/inputs/moonc_probe.wasm"
node -e '
const fs = require("fs");
const c = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const orig = c.expected.value;
const last = orig.slice(-1);
const flipped = last === "0" ? "1" : "0";
c.expected.value = orig.slice(0, -1) + flipped;
fs.writeFileSync(process.argv[2], JSON.stringify(c, null, 2));
' "$SMOKE_DIR/sample_case.json" "$WORK/tamper/case.json"
expect_fail "tampered_expected_1bit" "expected_oracle_mismatch" \
  "$RT_BIN" --replay "$WORK/tamper/case.json" --out "$WORK/tamper_out"

# 3. Malformed JSON
printf '{bad json' > "$WORK/malformed.json"
expect_fail "malformed_json" "schema error|invalid case JSON" \
  "$RT_BIN" --replay "$WORK/malformed.json" --out "$WORK/malformed_out"

# 4. Missing Wasm input
cp "$SMOKE_DIR/sample_case.json" "$WORK/missing_wasm.json"
expect_fail "missing_wasm" "wasm input not found" \
  "$RT_BIN" --replay "$WORK/missing_wasm.json" --out "$WORK/missing_out"

# 5. Corrupt Wasm / SHA-256 mismatch
mkdir -p "$WORK/corrupt/inputs"
cp "$SMOKE_DIR/sample_case.json" "$WORK/corrupt/case.json"
printf 'not a valid wasm' > "$WORK/corrupt/inputs/moonc_probe.wasm"
expect_fail "corrupt_wasm_sha_mismatch" "SHA-256 mismatch" \
  "$RT_BIN" --replay "$WORK/corrupt/case.json" --out "$WORK/corrupt_out"

# 6. Zero targets
node -e '
const fs = require("fs");
const c = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
c.targets = [];
fs.writeFileSync(process.argv[2], JSON.stringify(c, null, 2));
' "$SMOKE_DIR/sample_case.json" "$WORK/zero_targets.json"
expect_fail "zero_targets" "must not be empty" \
  "$RT_BIN" --replay "$WORK/zero_targets.json" --out "$WORK/zero_targets_out"

# 7. Standalone --oracle wasm5 (no engine)
"$RT_BIN" --suite smoke --targets js --modes recover --oracle wasm5 --out "$WORK/wasm5_only"
node -e '
const fs = require("fs");
const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (s.oracle_invocations.engine !== 0) throw new Error("engine should have 0 calls");
if (s.oracle_invocations.wasm5 <= 0) throw new Error("wasm5 should have >0 calls");
console.log("PASS standalone wasm5: engine_calls=0 wasm5_calls=" + s.oracle_invocations.wasm5);
' "$WORK/wasm5_only/summary.json"

# 8. Unavailable wasm5 MUST fail (never fall back to engine)
expect_fail "unavailable_wasm5_no_fallback" "wasm5 oracle binary not found" \
  env W2M_WASM5_ORACLE=/nonexistent/wasm5_oracle.exe \
  "$RT_BIN" --suite smoke --targets js --modes recover --oracle wasm5 --out "$WORK/no_wasm5"

# 9. Test-only conditional 1-bit fault shrinking + dual separate-process replay
expect_fail "fault_injection_triggers_shrink" "SHRUNK expr_0" \
  "$RT_BIN" --inject-fault-shrink --suite smoke --targets js --modes recover --oracle engine,wasm5 --out "$WORK/shrink_out"

node -e '
const fs = require("fs");
const r = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
console.log("Shrink report:", JSON.stringify(r));
if (!(r.minimized_nodes < r.original_nodes)) {
  throw new Error("expected minimized_nodes < original_nodes");
}
' "$WORK/shrink_out/shrink_expr_0/shrink_report.json"

# Replay original and minimized WITH fault -> both must fail (reproducing mismatch)
expect_fail "replay_original_with_fault" "transpiled_mismatch" \
  "$RT_BIN" --inject-fault-shrink --replay "$WORK/shrink_out/shrink_expr_0/original/case.json" --out "$WORK/rep_orig_fault"
expect_fail "replay_minimized_with_fault" "transpiled_mismatch" \
  "$RT_BIN" --inject-fault-shrink --replay "$WORK/shrink_out/shrink_expr_0/minimized/case.json" --out "$WORK/rep_min_fault"

# Replay original and minimized WITHOUT fault -> both must PASS
"$RT_BIN" --replay "$WORK/shrink_out/shrink_expr_0/original/case.json" --out "$WORK/rep_orig_ok"
"$RT_BIN" --replay "$WORK/shrink_out/shrink_expr_0/minimized/case.json" --out "$WORK/rep_min_ok"
echo "PASS all negative replay, unavailable-wasm5, standalone-wasm5, and shrinking checks!"
