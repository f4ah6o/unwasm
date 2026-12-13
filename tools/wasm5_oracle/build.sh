#!/usr/bin/env bash
set -euo pipefail

# Builds the isolated moonbitlang/wasm5 reference oracle binary at a pinned commit.
# Product f4ah6o/wasm2moon never depends on wasm5.
WASM5_REPO="https://github.com/moonbitlang/wasm5.git"
WASM5_SHA="1be897d99a4f71c0027eb809883bcf6182076dae" # v0.1.1

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_BIN="${1:-/tmp/w2m_wasm5_oracle/wasm5_oracle.exe}"
BUILD_ROOT="${W2M_WASM5_BUILD_DIR:-/tmp/w2m_wasm5_src_${WASM5_SHA}}"

mkdir -p "$(dirname "$OUT_BIN")"

if [ ! -d "$BUILD_ROOT/.git" ]; then
  git clone --depth 1 "$WASM5_REPO" "$BUILD_ROOT"
  git -C "$BUILD_ROOT" fetch --depth 1 origin "$WASM5_SHA"
  git -C "$BUILD_ROOT" checkout "$WASM5_SHA"
fi

rm -rf "$BUILD_ROOT/w2m_oracle"
mkdir -p "$BUILD_ROOT/w2m_oracle"
cp "$SCRIPT_DIR/oracle_src/moon.pkg.tmpl" "$BUILD_ROOT/w2m_oracle/moon.pkg"
cp "$SCRIPT_DIR/oracle_src/main.mbt.tmpl" "$BUILD_ROOT/w2m_oracle/main.mbt"

(
  cd "$BUILD_ROOT"
  moon update
  moon test --target native w2m_oracle
  moon build --target native --release w2m_oracle
)

cp "$BUILD_ROOT/_build/native/release/build/w2m_oracle/w2m_oracle.exe" "$OUT_BIN"
chmod +x "$OUT_BIN"
echo "$OUT_BIN"
