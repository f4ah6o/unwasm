#!/usr/bin/env bash
set -euo pipefail
upstream="$(realpath "${1:?usage: stage-browser.sh <run-sql-work-dir> <new-stage-dir>}")/node_modules/@duckdb/duckdb-wasm/dist"
stage="${2:?usage: stage-browser.sh <run-sql-work-dir> <new-stage-dir>}"
[[ ! -e "$stage" ]] || { echo "Stage already exists: $stage" >&2; exit 2; }
mkdir -p "$stage"
stage="$(realpath "$stage")"
(
  cd "$upstream"
  # Pin tool via npx or supply an equivalent, pinned local esbuild path.
  if [[ -n "${ESBUILD:-}" ]]; then builder=("$ESBUILD")
  else builder=(npx --yes esbuild@0.25.12)
  fi
  for module in duckdb-browser duckdb-browser-blocking; do
    "${builder[@]}" "$module.mjs" --bundle --platform=browser --format=esm --outfile="$stage/$module.mjs"
  done
  cp duckdb-base.wasm duckdb-threads.wasm duckdb-browser-threads.worker.js "$stage"
)
