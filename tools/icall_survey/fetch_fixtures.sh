#!/usr/bin/env bash
# Fetch the pinned real-world Wasm fixtures used by docs/ssa/phase19/icall_survey.md.
# Binaries are cached under $1 (default: /tmp/icall-survey-fixtures), never in the repo.
# Usage: bash tools/icall_survey/fetch_fixtures.sh [cache-dir]
set -euo pipefail

dest="${1:-/tmp/icall-survey-fixtures}"
mkdir -p "$dest"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

check() {
  local file="$1" want="$2" got
  got="$(sha256 "$file")"
  if [[ "$got" != "$want" ]]; then
    echo "hash mismatch: $file (got $got, want $want)" >&2
    exit 1
  fi
  echo "ok $(basename "$file") $got"
}

# 1. SQLite Wasm (official @sqlite.org/sqlite-wasm, pinned version used by tools/build_example).
if [[ ! -f "$dest/sqlite3.wasm" ]]; then
  curl -fsSL "https://unpkg.com/@sqlite.org/sqlite-wasm@3.55.0-build1/dist/sqlite3.wasm" -o "$dest/sqlite3.wasm"
fi
check "$dest/sqlite3.wasm" "179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5"

# 2. DuckDB-Wasm 1.33.1-dev128.0 (the version pinned by tools/duckdb_legacy_eh/run-sql.sh).
#    The npm tarball is ~21 MB; only the two engine .wasm files are extracted.
if [[ ! -f "$dest/duckdb-base.wasm" || ! -f "$dest/duckdb-threads.wasm" ]]; then
  tgz="$dest/duckdb-wasm-1.33.1-dev128.0.tgz"
  if [[ ! -f "$tgz" ]]; then
    curl -fsSL "https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-1.33.1-dev128.0.tgz" -o "$tgz"
  fi
  tar -xzf "$tgz" -C "$dest" package/dist/duckdb-base.wasm package/dist/duckdb-threads.wasm
  mv "$dest/package/dist/duckdb-base.wasm" "$dest/package/dist/duckdb-threads.wasm" "$dest/"
  rmdir "$dest/package/dist" "$dest/package"
fi
check "$dest/duckdb-base.wasm" "76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119"
check "$dest/duckdb-threads.wasm" "a5d97cd38500219dcd2b446d29c37988193103c93944441a2714d8c663facee3"

# 3. Supplementary locally-installed MoonBit toolchain Wasm binaries (not downloaded).
if [[ -d "${MOON_BIN:-$HOME/.moon/bin}" ]]; then
  mkdir -p "$dest/moon"
  for f in moon_cove moon_new mooncram; do
    if [[ -f "${MOON_BIN:-$HOME/.moon/bin}/$f.wasm" ]]; then
      cp "${MOON_BIN:-$HOME/.moon/bin}/$f.wasm" "$dest/moon/"
    fi
  done
  for pair in \
    "moon_cove.wasm 0e1dc2f9c8f6067a69afa1e54d2c2438279e2e7e8c278436ade96c199fa5023b" \
    "moon_new.wasm 88c93b970d61cf85631f4d4564ad847704ce9ef93d2eef1923e8119d563f6989" \
    "mooncram.wasm 3beb1bc3b5815fc1398711787aac0e66b66ff680ee71ac7daaec522f2d51de82"; do
    set -- $pair
    if [[ -f "$dest/moon/$1" ]]; then check "$dest/moon/$1" "$2"; fi
  done
fi
