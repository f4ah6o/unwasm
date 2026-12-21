#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")"/../.. && pwd)"
work="$(realpath -m "${1:?usage: run-sql.sh <new-work-dir>}")"
[[ ! -e "$work" ]] || { echo "Work directory must not exist: $work" >&2; exit 2; }
mkdir -p "$work"
version=1.33.1-dev128.0
curl -fsSL "https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-$version.tgz" -o "$work/duck.tgz"
actual="$(openssl dgst -sha512 -binary "$work/duck.tgz" | openssl base64 -A)"
[[ "$actual" == 'XiDStGvwCWes6WOrHwfXQhB2as83hSvqk372GaYaYbTezH+X1Yr7TfSBJBh02MXKbGoLP8bFqhtP/868x52CGQ==' ]]
cd "$work"
printf '%s\n' '{"private":true}' > package.json
npm install --prefix "$work" --cache "$work/npm-cache" --no-fund --no-audit --no-save --ignore-scripts ./duck.tgz apache-arrow@17.0.0
input="$work/node_modules/@duckdb/duckdb-wasm/dist/duckdb-base.wasm"
printf '%s  %s\n' '76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119' "$input" | sha256sum -c -
(
  cd "$root"
  moon build --target native --release cmd/main
  ulimit -s 262144 2>/dev/null || ulimit -s 65536
  if command -v stdbuf >/dev/null 2>&1; then
    stdbuf -oL -eL _build/native/release/build/cmd/main/main.exe "$input" "$work/generated" audit/duckdb
  else
    _build/native/release/build/cmd/main/main.exe "$input" "$work/generated" audit/duckdb
  fi
  moon run --target native --release tools/build_split_js -- "$work/generated" "$work/split"
)
timeout 180s node --max-old-space-size=4096 "$root/tools/duckdb_legacy_eh/sql-smoke.mjs" "$input" "$work/generated" "$work/split"
