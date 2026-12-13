#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")"/../.. && pwd)"
out="$(realpath -m "${1:?usage: transpile-base.sh <new-output-dir>}")"
[[ ! -e "$out" ]] || { echo "Output already exists: $out" >&2; exit 2; }
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
version=1.33.1-dev128.0
url="https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-$version.tgz"
curl -fsSL "$url" -o "$tmp/duckdb-wasm.tgz"
integrity=$(openssl dgst -sha512 -binary "$tmp/duckdb-wasm.tgz" | openssl base64 -A)
[[ "$integrity" == 'XiDStGvwCWes6WOrHwfXQhB2as83hSvqk372GaYaYbTezH+X1Yr7TfSBJBh02MXKbGoLP8bFqhtP/868x52CGQ==' ]]
tar -xzf "$tmp/duckdb-wasm.tgz" -C "$tmp" package/dist/duckdb-base.wasm
wasm="$tmp/package/dist/duckdb-base.wasm"
printf '%s  %s\n' 76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119 "$wasm" | sha256sum -c -
cd "$root"
moon build --target native cmd/main
# The stack of the native code generator may exhaust the Linux default at
# DuckDB scale. This changes only this process and its children.
ulimit -s 65536
_build/native/debug/build/cmd/main/main.exe "$wasm" "$out" audit/duckdb --no-opt
[[ -s "$out/moon.mod" && -s "$out/boot/module.mbt" && -s "$out/w2m_meta.json" ]]
find "$out" -name '*.mbt' -type f | wc -l
