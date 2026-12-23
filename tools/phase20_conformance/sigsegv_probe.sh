#!/usr/bin/env bash
# Phase 20 SIGSEGV reproduction / regression probe for `transpile_with_ssa`.
#
# Background: the native build of unwasm used to crash with SIGSEGV on large
# inputs.  tools/duckdb_legacy_eh/run-sql.sh only raises the stack limit
# (`ulimit -s 262144 || ulimit -s 65536`), which masks but does not fix
# unbounded recursion over nested control structures.
#
# This script drives tools/phase20_conformance, which calls the public
# `transpile_with_ssa` API on synthetic modules.  By default it uses the
# caller's stack limit; `--stack-kb N` runs every case in a child shell with
# `ulimit -s N` (e.g. 1024 emulates the Windows 1 MB default stack).
#
# Usage:
#   bash tools/phase20_conformance/sigsegv_probe.sh [--require-guard] [--release] [--stack-kb N]
#
# Exit status:
#   0  every run either completed cleanly or returned an explicit
#      `TRANSPILE_ERROR` (no signal exit).
#   1  a run died by signal (rc >= 128), e.g. SIGSEGV (139) / SIGBUS (135),
#      or `--require-guard` did not observe the nesting guard.
#
# `--require-guard` additionally requires:
#   deep-blocks / deep-loops / deep-tries / deep-ifs 256 -> PASS
#   deep-blocks / deep-loops / deep-tries / deep-ifs 257 -> TRANSPILE_ERROR
#     mentioning "control nesting depth exceeds"
#   deep-blocks-bytes 256 -> PASS (decoded + transpiled)
#   deep-blocks-bytes 257/1500 -> TRANSPILE_ERROR mentioning the limit
#   (the decoder itself is iterative and no longer has a depth limit)
# This is the regression test for the MAX_CONTROL_NESTING_DEPTH=256 guard
# (see docs/ssa/phase20-conformance.md and .local/phase20-e/parent-patch.diff).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REQUIRE_GUARD=0
PROFILE="debug"
STACK_KB=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-guard) REQUIRE_GUARD=1 ;;
    --release) PROFILE="release" ;;
    --stack-kb)
      [[ $# -ge 2 ]] || { echo "missing value for --stack-kb" >&2; exit 2; }
      STACK_KB="$2"; shift ;;
    --stack-kb=*) STACK_KB="${1#--stack-kb=}" ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
if [[ "$STACK_KB" == "" ]]; then
  STACK_KB="${P20_STACK_KB:-}"
fi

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
echo "requested stack limit: ${STACK_KB:-inherited ($(ulimit -s) KB)}"
echo

FAIL=0
run_case() {
  local shape="$1" n="$2" want="${3:-clean}"
  local out rc last
  if [[ -n "$STACK_KB" ]]; then
    out="$(bash -c 'ulimit -s "$1" 2>/dev/null || { echo "cannot set stack limit $1" >&2; exit 2; }; shift; exec "$@"' _ "$STACK_KB" "$BIN" "$shape" "$n" 2>&1)"
  else
    out="$("$BIN" "$shape" "$n" 2>&1)"
  fi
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
    if [[ "$last" == TRANSPILE_ERROR* && "$last" == *"control nesting depth exceeds"* ]]; then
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

# The historical workaround only raised the stack.  With the iterative decoder
# + lower fast path, 256 still compiles and 257+ is rejected by the explicit
# limit even at the 1 MB Windows-like debug stack.
run_case deep-blocks 64
run_case deep-blocks 256 pass
run_case deep-blocks 257 guard
run_case deep-blocks 1500 guard
run_case deep-loops 256 pass
run_case deep-loops 257 guard
run_case deep-loops 1500 guard
run_case deep-tries 256 pass
run_case deep-tries 257 guard
run_case deep-tries 1500 guard
run_case deep-ifs 256 pass
run_case deep-ifs 257 guard
run_case deep-ifs 1500 guard
run_case deep-blocks-bytes 256 pass
run_case deep-blocks-bytes 257 guard
run_case deep-blocks-bytes 1500 guard
run_case deep-adds 2000
run_case chain 600
run_case wide 600

# V8 accepts the same 513-deep input that unwasm rejects explicitly.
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
