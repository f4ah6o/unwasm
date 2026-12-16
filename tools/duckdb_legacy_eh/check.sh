#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")"/../.. && pwd)"
src="$root/tools/duckdb_legacy_eh"
out="$(mktemp -d)"
wasm_tools="${WASM_TOOLS:-wasm-tools}"
echo "Test logs: $out" >&2
cd "$root"
moon build --target native cmd/main
cli="$root/_build/native/debug/build/cmd/main/main.exe"
"$wasm_tools" parse "$src/fixture.wat" -o "$out/fixture.wasm"
"$wasm_tools" validate --features legacy-exceptions "$out/fixture.wasm"
oracle=$(node "$src/oracle.mjs" "$out/fixture.wasm")
"$cli" "$out/fixture.wasm" "$out/generated" audit/eh --chunk-size 1
cd "$out/generated"
mkdir probe
cp "$src/probe.mbt.in" probe/main.mbt
cat >probe/moon.pkg <<'PKG'
import {
  "audit/eh/boot" @boot,
  "audit/eh/rt" @rt,
  "moonbitlang/core/env",
}
pkgtype(kind: "executable")
PKG
for target in js native; do
  moon run --target "$target" probe >"$out/$target.out" 2>"$out/$target.err"
  [[ "$(tail -n1 "$out/$target.out")" == "$oracle" ]]
  # Run native trap with core dumps disabled. A module bug such as a compile
  # failure cannot satisfy this check: the same executable has already run.
  case "$target" in
    js) exe=(node _build/js/debug/build/probe/probe.js);;
    native) exe=(_build/native/debug/build/probe/probe.exe);;
  esac
  (ulimit -c 0; "${exe[@]}" --probe-trap) >"$out/$target.trap" 2>&1 && {
    echo "$target unexpectedly caught the Wasm trap" >&2; exit 1;
  }
  grep -q 'wasm trap: unreachable' "$out/$target.trap"
  echo "$target matches V8: $oracle; uncaught tag/payload and noncatchable trap passed"
done
(
  cd "$root"
  moon run --target native tools/build_split_js -- "$out/generated" "$out/split"
)
node "$src/split-fixture.mjs" "$out/generated" "$out/split"
