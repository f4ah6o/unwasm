#!/usr/bin/env bash
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$src/../../.." && pwd)"
out="$(mktemp -d)"
echo "SIMD evidence: $out"
wasm_tools="${WASM_TOOLS:-wasm-tools}"
python3 "$src/make-fixtures.py" "$out"
"$wasm_tools" parse "$out/suite.wat" -o "$out/suite.wasm"
"$wasm_tools" validate "$out/suite.wasm"
node --input-type=module - "$out/suite.wasm" > "$out/expected" <<'JS'
import { readFileSync } from 'node:fs';
const mod = await WebAssembly.instantiate(readFileSync(process.argv[2]));
for (const f of Object.values(mod.instance.exports)) console.log(f().toString());
JS
cd "$root"
moon build --target native cmd/main
_build/native/debug/build/cmd/main/main.exe "$out/suite.wasm" "$out/generated" audit/simd --chunk-size 33
cd "$out/generated"
mkdir probe
cp "$out/main.mbt" probe/main.mbt
printf '%s\n' 'import {"audit/simd/boot" @boot}' 'pkgtype(kind: "executable")' > probe/moon.pkg
for target in js native; do
  moon run --target "$target" probe > "$out/$target" 2> "$out/$target.err" || {
    cat "$out/$target.err"; exit 1;
  }
  diff -u <(paste "$out/cases.txt" "$out/expected") <(paste "$out/cases.txt" "$out/$target")
  echo "$target: $(wc -l <"$out/$target") scalar results match V8"
done
