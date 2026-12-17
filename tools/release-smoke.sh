#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
"$1" --help
printf '\000asm\001\000\000\000' > "$work/minimal.wasm"
mkdir "$work/generated"
"$1" "$work/minimal.wasm" "$work/generated" smoke
test -s "$work/generated/moon.mod"
test -s "$work/generated/w2m_meta.json"
