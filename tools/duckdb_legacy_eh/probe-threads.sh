#!/usr/bin/env bash
# Probe the official threads binary, independently of any JS worker host.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
input="$(realpath "${1:?usage: probe-threads.sh <official-threads.wasm> <new-generated-dir> [wasm-tools]}")"
output="$(realpath -m "${2:?supply a new generated directory}")"
wasm_tools="${3:-wasm-tools}"
[[ ! -e "$output" ]] || { echo "Already exists: $output" >&2; exit 2; }

# @duckdb/duckdb-wasm@1.33.1-dev128.0, dist/duckdb-threads.wasm
printf '%s  %s\n' a5d97cd38500219dcd2b446d29c37988193103c93944441a2714d8c663facee3 "$input" | sha256sum -c -
"$wasm_tools" validate --features legacy-exceptions "$input"
echo "Official threads Wasm validation: PASS"
"$wasm_tools" print "$input" | LC_ALL=C awk '
  $1 ~ /^\((import|start|tag)$/ &&
    ($0 ~ /\(memory.* shared\)/ || $1 != "(import") { print }
  $1 ~ /^(v128|i8x16|i16x8|i32x4|i64x2|f32x4|f64x2)\./ {
    ++simd[$1]; ++simd_count
  }
  $1 ~ /^(atomic\.fence|(i32|i64|memory)\.atomic\.)/ {
    ++atomic[$1]; ++atomic_count
  }
  $1 ~ /^(try|catch|catch_all|rethrow|delegate|throw|try_table|throw_ref)$/ {
    ++exception[$1]
  }
  END {
    for (op in simd) { ++simd_distinct }
    for (op in atomic) { ++atomic_distinct }
    printf "SIMD: %d instructions, %d distinct opcodes\n", simd_count, simd_distinct
    printf "Atomics: %d instructions, %d distinct opcodes\n", atomic_count, atomic_distinct
    printf "EH: try=%d catch=%d catch_all=%d rethrow=%d delegate=%d throw=%d try_table=%d throw_ref=%d\n",
      exception["try"], exception["catch"], exception["catch_all"],
      exception["rethrow"], exception["delegate"], exception["throw"],
      exception["try_table"], exception["throw_ref"]
  }'
cd "$root"
moon build --target native cmd/main
ulimit -s 65536
# Propagate the converter status. This is a source-generation test, not a runtime test.
exec _build/native/debug/build/cmd/main/main.exe "$input" "$output" audit/duckdb_threads --no-opt
