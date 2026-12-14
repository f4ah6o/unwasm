#!/usr/bin/env python3
"""S0: map the 236 standard SIMD opcodes to MoonBit core/simd functions.

The mapping is checked against the *installed* MoonBit core library. It is a
snapshot tool: the committed ``moonbit_api.tsv`` records the toolchain version
used, and ``check_table.py`` verifies the snapshot covers every mnemonic.

Usage:
    python3 tools/simd_spec/scan_moonbit_simd.py [core_simd_dir] > moonbit_api.tsv
Default ``core_simd_dir`` is ``$HOME/.moon/lib/core/simd``.
"""

from __future__ import annotations

import csv
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SHAPE_RE = r"(?:i8x16|i16x8|i32x4|i64x2|f32x4|f64x2|v128)"
ALIASES = {"v128.and": "v128_and_", "v128.or": "v128_or_"}


def read_tsv(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def read_signatures(core_dir: Path) -> dict[str, str]:
    sig: dict[str, str] = {}
    for path in sorted(core_dir.glob("*.mbt")):
        text = path.read_text(encoding="utf-8")
        for m in re.finditer(r"^pub fn ([A-Za-z0-9_]+)\(", text, re.M):
            name = m.group(1)
            start = text.rfind("\n", 0, m.start()) + 1
            # Join the declaration up to the opening brace.
            end = text.find("{", m.start())
            decl = text[m.start() : end if end != -1 else len(text)]
            decl = " ".join(decl.split())
            sig[name] = decl
    return sig


def scalar_of(shape: str) -> str:
    return {
        "i8x16": "i32",
        "i16x8": "i32",
        "i32x4": "i32",
        "i64x2": "i64",
        "f32x4": "f32",
        "f64x2": "f64",
    }[shape]


def adaptation(mnemonic: str) -> str:
    shape, op = mnemonic.split(".", 1)
    if mnemonic == "v128.const":
        return "16B は i32x4_const(LE 4 語) 等でビット保持"
    if op in ("all_true", "any_true"):
        return "Bool を i32 0/1 へ変換"
    if op == "bitmask":
        return "Int32 をそのまま i32 へ"
    if op.startswith("extract_lane"):
        return {
            ("i8x16", "s"): "UInt32 に符号拡張後に i32 へ",
        }.get((shape, "s" if op.endswith("_s") else "u"), f"{scalar_of(shape)} へ")
    if op.startswith("replace_lane"):
        return f"{scalar_of(shape)} を lane 型へ"
    if op == "splat":
        return f"{scalar_of(shape)} を lane 型へ"
    if op in ("shl", "shr_s", "shr_u"):
        return "shift は Int32（ライブラリ側で幅 mod）"
    if op == "shuffle":
        return "16 個の Int32 lane index (0..31) 引数"
    if shape == "v128" and (mnemonic.startswith("v128.load") or mnemonic.startswith("v128.store")):
        return "FixedArray[Byte] + Int32 offset。境界検査は呼び出し側"
    return ""


def main() -> int:
    core_dir = Path(
        sys.argv[1]
        if len(sys.argv) > 1
        else os.environ.get(
            "W2M_MOON_CORE_SIMD", str(Path.home() / ".moon/lib/core/simd")
        )
    )
    if not core_dir.is_dir():
        print(f"error: core/simd dir not found: {core_dir}", file=sys.stderr)
        return 2
    sigs = read_signatures(core_dir)
    rows = read_tsv(HERE / "upstream_simd_opcodes.tsv")
    out = []
    missing = []
    for row in rows:
        mnemonic = row["mnemonic"]
        if mnemonic == "v128.const":
            api = "i8x16_const|i16x8_const|i32x4_const|i64x2_const|f32x4_const|f64x2_const"
            signature = "typed const constructors -> V128"
        else:
            api = ALIASES.get(mnemonic, mnemonic.replace(".", "_", 1))
            signature = sigs.get(api, "")
            if not signature:
                missing.append(mnemonic)
        out.append((mnemonic, api, signature, adaptation(mnemonic)))
    with open(HERE / "moonbit_api.tsv", "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, delimiter="\t", lineterminator="\n")
        w.writerow(["mnemonic", "moonbit_api", "signature", "adaptation"])
        w.writerows(out)
    print(f"mapped {len(out)} opcodes; missing {len(missing)}: {missing}", file=sys.stderr)
    return 0 if not missing else 1


if __name__ == "__main__":
    raise SystemExit(main())
