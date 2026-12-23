#!/usr/bin/env bash
# Phase 20 SIGSEGV reproduction / regression probe for `transpile_with_ssa`.
#
# Background: the native build of unwasm used to crash with SIGSEGV on large
# inputs.  tools/duckdb_legacy_eh/run-sql.sh only raises the stack limit
# (`ulimit -s 262144 || ulimit -s 65536`), which masks but does not fix
# unbounded recursion over nested control structures.
#
# This script drives tools/phase20_conformance, which calls the public
# `transpile_with_ssa` API on synthetic modules, at the caller's current stack
# limit.  It never changes `ulimit`.
#
# Usage:
#   bash tools/phase20_conformance/sigsegv_probe.sh [--require-guard] [--release]
#
# Exit status:
#   0  every run either completed cleanly or returned an explicit
#      `TRANSPILE_ERROR` (no signal exit).
#   1  a run died by signal (rc >= 128), e.g. SIGSEGV (139) / SIGBUS (135),
#      or `--require-guard` did not observe the nesting guard.
#
# `--require-guard` additionally requires:
#   deep-blocks 512  -> PASS
#   deep-blocks 513  -> TRANSPILE_ERROR mentioning "control nesting depth exceeds"
#   deep-blocks 1500 -> TRANSPILE_ERROR mentioning "control nesting depth exceeds"
#   deep-blocks-bytes 512  -> PASS (decoded + transpiled)
#   deep-blocks-bytes 513  -> DECODE_ERROR mentioning "control nesting depth exceeds"
#   deep-blocks-bytes 1500 -> DECODE_ERROR mentioning "control nesting depth exceeds"
# This is the regression test for the MAX_CONTROL_NESTING_DEPTH guard patch
# (see docs/ssa/phase20-conformance.md and .local/phase20-e/parent-patch.diff).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REQUIRE_GUARD=0
PROFILE="debug"
for arg in "$@"; do
  case "$arg" in
    --require-guard) REQUIRE_GUARD=1 ;;
    --release) PROFILE="release" ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

cd "$ROOT"
export PATH="$HOME/.moon/bin:$PATH"
if [[ "$PROFILE" == "release" ]]; then
  moon build --target native --release tools/phase20_conformance >/dev/null || exit 1
  BIN="$ROOT/_build/native/release/build/tools/phase20_conformance/phase20_conformance.exe"
else
  moon build --target native tools/phase20_conformance >/dev/null || exit 1
  BIN="$ROOT/_build/native/debug/build/tools/phase20_conformance/phase20_conformance.exe"
fi
[[ -x "$BIN" ]] || { echo "probe binary not found: $BIN" >&2; exit 1; }

echo "host: $(uname -srm)"
echo "moon: $(moon version 2>&1 | head -1)"
echo "profile: $PROFILE"
echo "soft stack limit: $(ulimit -s) KB"
echo

FAIL=0
run_case() {
  local shape="$1" n="$2" want="${3:-clean}"
  local out rc last
  out="$("$BIN" "$shape" "$n" 2>&1)"
  rc=$?
  last="$(printf '%s\n' "$out" | tail -1)"
  local verdict
  if [[ $rc -ge 128 ]]; then
    verdict="CRASH(signal $((rc - 128)))"
    FAIL=1
  elif [[ $rc -ne 0 ]]; then
    verdict="ERROR(rc=$rc)"
    FAIL=1
  elif [[ "$want" == "guard" ]]; then
    if [[ ( "$last" == TRANSPILE_ERROR* || "$last" == DECODE_ERROR* ) && "$last" == *"control nesting depth exceeds"* ]]; then
      verdict="PASS(guard)"
    else
      verdict="FAIL(expected nesting guard, got: ${last:0:120})"
      FAIL=1
    fi
  elif [[ "$want" == "pass" ]]; then
    if [[ "$last" == PASS* ]]; then
      verdict="PASS"
    else
      verdict="FAIL(expected PASS, got: ${last:0:120})"
      FAIL=1
    fi
  elif [[ "$last" == PASS* || "$last" == TRANSPILE_ERROR* ]]; then
    verdict="OK(clean)"
  else
    verdict="FAIL(unexpected output: ${last:0:120})"
    FAIL=1
  fi
  printf '%-12s n=%-6s rc=%-3s %-22s %s\n' "$shape" "$n" "$rc" "$verdict" "${last:0:140}"
}

# The historical workaround only raised the stack; at the default 8 MB macOS
# stack the unpatched debug build crashes around depth 1500.
run_case deep-blocks 64
run_case deep-blocks 512 pass
run_case deep-blocks 513 guard
run_case deep-blocks 1500 guard
run_case deep-ifs 1500 guard
run_case deep-blocks-bytes 512 pass
run_case deep-blocks-bytes 513 guard
run_case deep-blocks-bytes 1500 guard
run_case deep-adds 2000
run_case chain 600
run_case wide 600

# V8 accepts the same 513-deep input that unwasm now rejects explicitly.
if command -v node >/dev/null 2>&1; then
  V8_TMP="$(mktemp -d)"
  python3 "$SCRIPT_DIR/make_deep_wasm.py" 513 "$V8_TMP/deep513.wasm"
  V8_OUT="$(node -e '
    const fs = require("fs");
    const m = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
    const i = new WebAssembly.Instance(m);
    process.stdout.write(String(i.exports.f(7)));
  ' "$V8_TMP/deep513.wasm" 2>&1)"
  V8_RC=$?
  rm -rf "$V8_TMP"
  if [[ $V8_RC -eq 0 && "$V8_OUT" == "7" ]]; then
    echo "V8 check: 513-deep wasm accepted, f(7)=7"
  else
    echo "V8 check: FAIL (rc=$V8_RC out=${V8_OUT:0:120})"
    FAIL=1
  fi
else
  echo "V8 check: skipped (node not found)"
fi

echo
if [[ $FAIL -ne 0 ]]; then
  if [[ $REQUIRE_GUARD -eq 1 ]]; then
    echo "RESULT: FAIL (crash or missing nesting guard; see docs/ssa/phase20-conformance.md)"
  else
    echo "RESULT: FAIL (a run died by signal; the compiler still overflows the native stack)"
  fi
  exit 1
fi
if [[ $REQUIRE_GUARD -eq 1 ]]; then
  echo "RESULT: PASS (deep nesting is rejected by an explicit error, never by a signal)"
else
  echo "RESULT: PASS (no signal exits)"
fi
