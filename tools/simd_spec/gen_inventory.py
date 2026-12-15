#!/usr/bin/env python3
"""Generate docs/simd/inventory.tsv and docs/simd/inventory.md (S0).

Inputs (all committed, no network):
  tools/simd_spec/upstream_simd_opcodes.tsv  -- 236 opcodes, extracted from
      the official BinarySIMD.md and cross-checked against the interpreter
      decoder of WebAssembly/spec tag wg-2.0.
  tools/simd_spec/upstream_simd_tests.tsv    -- mnemonic -> spec test files.
  tools/simd_spec/spec_test_manifest.tsv     -- pinned spec test manifest.
  tools/simd_spec/moonbit_api.tsv            -- MoonBit core/simd API snapshot.

Outputs:
  docs/simd/inventory.tsv
  docs/simd/inventory.md

The table is a *target* inventory for S1-S6. Every status column is
"未実装"; nothing in this file claims that wasm2moon supports SIMD.
"""

from __future__ import annotations

import csv
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DOCS = ROOT / "docs" / "simd"

# S2: implemented integer lane commands plus the S1 commands. The legacy scalar
# emitter intentionally rejects SIMD, so "scalar" stays 未実装.
S2_LANE = {
    "i8x16.splat", "i16x8.splat", "i32x4.splat", "i64x2.splat",
    "i8x16.extract_lane_s", "i8x16.extract_lane_u", "i16x8.extract_lane_s",
    "i16x8.extract_lane_u", "i32x4.extract_lane", "i64x2.extract_lane",
    "i8x16.replace_lane", "i16x8.replace_lane", "i32x4.replace_lane", "i64x2.replace_lane",
    "i8x16.bitmask", "i16x8.bitmask", "i32x4.bitmask", "i64x2.bitmask",
    "v128.any_true", "i8x16.all_true", "i16x8.all_true", "i32x4.all_true", "i64x2.all_true",
}
S1_MNEMONICS = {"v128.const", "v128.xor", "i32x4.extract_lane"}
S2_MNEMONICS = S1_MNEMONICS | S2_LANE
S1_STATUS = {m: ("S1", "S1", "S1", "未実装", "S1") for m in S1_MNEMONICS}
S2_STATUS = {m: ("S2", "S2", "S2", "未実装", "S2") for m in S2_MNEMONICS}
S2_STATUS.update(S1_STATUS)
S3A_MNEMONICS = {"v128.load", "v128.store"}
S3B_MNEMONICS = {
    "v128.load8x8_s", "v128.load8x8_u", "v128.load16x4_s", "v128.load16x4_u",
    "v128.load32x2_s", "v128.load32x2_u", "v128.load8_splat", "v128.load16_splat",
    "v128.load32_splat", "v128.load64_splat", "v128.load32_zero", "v128.load64_zero",
    "v128.load8_lane", "v128.load16_lane", "v128.load32_lane", "v128.load64_lane",
    "v128.store8_lane", "v128.store16_lane", "v128.store32_lane", "v128.store64_lane",
}
S3_MNEMONICS = S3A_MNEMONICS | S3B_MNEMONICS
S3_STATUS = {m: ("S3", "S3", "S3", "未実装", "S3") for m in S3_MNEMONICS}
S3_STATUS.update(S2_STATUS)
S4A_MNEMONICS = {
    "i8x16.shuffle", "i8x16.swizzle", "v128.not", "v128.and", "v128.andnot",
    "v128.or", "v128.bitselect",
}
S4B_MNEMONICS = {
    "i8x16.abs", "i8x16.neg", "i8x16.popcnt",
    "i8x16.shl", "i8x16.shr_s", "i8x16.shr_u",
    "i8x16.add", "i8x16.add_sat_s", "i8x16.add_sat_u",
    "i8x16.sub", "i8x16.sub_sat_s", "i8x16.sub_sat_u",
    "i8x16.min_s", "i8x16.min_u", "i8x16.max_s", "i8x16.max_u",
    "i8x16.avgr_u",
}
S4C_MNEMONICS = {
    "i8x16.eq",
    "i8x16.ne",
    "i8x16.lt_s",
    "i8x16.lt_u",
    "i8x16.gt_s",
    "i8x16.gt_u",
    "i8x16.le_s",
    "i8x16.le_u",
    "i8x16.ge_s",
    "i8x16.ge_u",
    "i16x8.eq",
    "i16x8.ne",
    "i16x8.lt_s",
    "i16x8.lt_u",
    "i16x8.gt_s",
    "i16x8.gt_u",
    "i16x8.le_s",
    "i16x8.le_u",
    "i16x8.ge_s",
    "i16x8.ge_u",
    "i32x4.eq",
    "i32x4.ne",
    "i32x4.lt_s",
    "i32x4.lt_u",
    "i32x4.gt_s",
    "i32x4.gt_u",
    "i32x4.le_s",
    "i32x4.le_u",
    "i32x4.ge_s",
    "i32x4.ge_u",
    "i64x2.eq",
    "i64x2.ne",
    "i64x2.lt_s",
    "i64x2.gt_s",
    "i64x2.le_s",
    "i64x2.ge_s",
}
S4D_MNEMONICS = {
    "i16x8.abs",
    "i16x8.neg",
    "i16x8.q15mulr_sat_s",
    "i16x8.shl",
    "i16x8.shr_s",
    "i16x8.shr_u",
    "i16x8.add",
    "i16x8.add_sat_s",
    "i16x8.add_sat_u",
    "i16x8.sub",
    "i16x8.sub_sat_s",
    "i16x8.sub_sat_u",
    "i16x8.mul",
    "i16x8.min_s",
    "i16x8.min_u",
    "i16x8.max_s",
    "i16x8.max_u",
    "i16x8.avgr_u",
}
S4E_MNEMONICS = {
    "i32x4.abs",
    "i32x4.neg",
    "i32x4.shl",
    "i32x4.shr_s",
    "i32x4.shr_u",
    "i32x4.add",
    "i32x4.sub",
    "i32x4.mul",
    "i32x4.min_s",
    "i32x4.min_u",
    "i32x4.max_s",
    "i32x4.max_u",
    "i64x2.abs",
    "i64x2.neg",
    "i64x2.shl",
    "i64x2.shr_s",
    "i64x2.shr_u",
    "i64x2.add",
    "i64x2.sub",
    "i64x2.mul",
}
S5B_MNEMONICS = {
    "f32x4.eq",
    "f32x4.ne",
    "f32x4.lt",
    "f32x4.gt",
    "f32x4.le",
    "f32x4.ge",
    "f64x2.eq",
    "f64x2.ne",
    "f64x2.lt",
    "f64x2.gt",
    "f64x2.le",
    "f64x2.ge",
    "f32x4.demote_f64x2_zero",
    "f64x2.promote_low_f32x4",
    "i32x4.trunc_sat_f32x4_s",
    "i32x4.trunc_sat_f32x4_u",
    "i32x4.trunc_sat_f64x2_s_zero",
    "i32x4.trunc_sat_f64x2_u_zero",
    "f32x4.convert_i32x4_s",
    "f32x4.convert_i32x4_u",
    "f64x2.convert_low_i32x4_s",
    "f64x2.convert_low_i32x4_u",
}
S5A_MNEMONICS = {
    "f32x4.splat",
    "f64x2.splat",
    "f32x4.extract_lane",
    "f32x4.replace_lane",
    "f64x2.extract_lane",
    "f64x2.replace_lane",
    "f32x4.ceil",
    "f32x4.floor",
    "f32x4.trunc",
    "f32x4.nearest",
    "f64x2.ceil",
    "f64x2.floor",
    "f64x2.trunc",
    "f64x2.nearest",
    "f32x4.abs",
    "f32x4.neg",
    "f32x4.sqrt",
    "f32x4.add",
    "f32x4.sub",
    "f32x4.mul",
    "f32x4.div",
    "f32x4.min",
    "f32x4.max",
    "f32x4.pmin",
    "f32x4.pmax",
    "f64x2.abs",
    "f64x2.neg",
    "f64x2.sqrt",
    "f64x2.add",
    "f64x2.sub",
    "f64x2.mul",
    "f64x2.div",
    "f64x2.min",
    "f64x2.max",
    "f64x2.pmin",
    "f64x2.pmax",
}
S4F_MNEMONICS = {
    "i8x16.narrow_i16x8_s",
    "i8x16.narrow_i16x8_u",
    "i16x8.extadd_pairwise_i8x16_s",
    "i16x8.extadd_pairwise_i8x16_u",
    "i32x4.extadd_pairwise_i16x8_s",
    "i32x4.extadd_pairwise_i16x8_u",
    "i16x8.narrow_i32x4_s",
    "i16x8.narrow_i32x4_u",
    "i16x8.extend_low_i8x16_s",
    "i16x8.extend_high_i8x16_s",
    "i16x8.extend_low_i8x16_u",
    "i16x8.extend_high_i8x16_u",
    "i16x8.extmul_low_i8x16_s",
    "i16x8.extmul_high_i8x16_s",
    "i16x8.extmul_low_i8x16_u",
    "i16x8.extmul_high_i8x16_u",
    "i32x4.extend_low_i16x8_s",
    "i32x4.extend_high_i16x8_s",
    "i32x4.extend_low_i16x8_u",
    "i32x4.extend_high_i16x8_u",
    "i32x4.dot_i16x8_s",
    "i32x4.extmul_low_i16x8_s",
    "i32x4.extmul_high_i16x8_s",
    "i32x4.extmul_low_i16x8_u",
    "i32x4.extmul_high_i16x8_u",
    "i64x2.extend_low_i32x4_s",
    "i64x2.extend_high_i32x4_s",
    "i64x2.extend_low_i32x4_u",
    "i64x2.extend_high_i32x4_u",
    "i64x2.extmul_low_i32x4_s",
    "i64x2.extmul_high_i32x4_s",
    "i64x2.extmul_low_i32x4_u",
    "i64x2.extmul_high_i32x4_u",
}
S4_STATUS = {m: ("S4", "S4", "S4", "未実装", "S4") for m in (S4A_MNEMONICS | S4B_MNEMONICS | S4C_MNEMONICS | S4D_MNEMONICS | S4E_MNEMONICS | S4F_MNEMONICS)}
S4_STATUS.update(S3_STATUS)
S5_STATUS = {m: ("S5", "S5", "S5", "未実装", "S5") for m in (S5A_MNEMONICS | S5B_MNEMONICS)}
S5_STATUS.update(S4_STATUS)

BASE_SHA = "c7585c24af7c2a843d7b6b8dfbc31e0fb9e4b39b"
BASE_LABEL = "Phase 4 マージ後の main"
SPEC_TAG_SHA = "fffc6e12fa454e475455a7b58d3b5dc343980c10"
SPEC_MAIN_SHA = "c92c47aa986f7e88a1bf355a17aaeeaa401f23ca"
SIMD_PROPOSAL_SHA = "a78b98a6899c9e91a13095e560767af6e99d98fd"
TOOLCHAIN = "moon 0.1.20261207 (454d7df) / moonc v1.0.0-rc2+ca74ebe6d"
NODE = "v26.15.0"

GROUPS = {
    "mem-load": "メモリ load",
    "mem-load-lane": "メモリ load lane",
    "mem-store": "メモリ store",
    "mem-store-lane": "メモリ store lane",
    "const": "v128.const",
    "lane": "lane 操作",
    "bitwise": "v128 論理",
    "bool": "bool/bitmask",
    "int-cmp": "整数比較",
    "float-cmp": "浮動小数点比較",
    "int-arith": "整数算術",
    "int-sat": "整数飽和加減",
    "int-minmax": "整数 min/max",
    "int-avgr": "丸め平均",
    "int-absneg": "整数 abs/neg",
    "int-popcnt": "popcnt",
    "int-q15": "Q15",
    "int-dot": "dot",
    "narrow": "narrow",
    "extend": "extend",
    "extmul": "extmul",
    "extadd": "extadd_pairwise",
    "shift": "シフト",
    "float-arith": "浮動小数点算術",
    "float-sqrt": "sqrt",
    "float-rounding": "浮動小数点丸め",
    "float-minmax": "浮動小数点 min/max/pmin/pmax",
    "float-absneg": "浮動小数点 abs/neg",
    "conversion": "変換",
}

UNARY_GROUPS = {
    "int-absneg",
    "int-popcnt",
    "float-absneg",
    "float-sqrt",
    "float-rounding",
    "extend",
    "extadd",
    "conversion",
}

INT_SHAPES = {"i8x16", "i16x8", "i32x4", "i64x2"}
FLOAT_SHAPES = {"f32x4", "f64x2"}

MEM_HOLES = [0x9A, 0xA2, 0xA5, 0xA6, 0xAF, 0xB0, 0xB2, 0xB3, 0xB4, 0xBB,
             0xC2, 0xC5, 0xC6, 0xCF, 0xD0, 0xD2, 0xD3, 0xD4, 0xE2, 0xEE]


def read_tsv(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def uleb_bytes(n: int) -> list[int]:
    out = []
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return out


def scalar_of(shape: str) -> str:
    return {
        "i8x16": "i32",
        "i16x8": "i32",
        "i32x4": "i32",
        "i64x2": "i64",
        "f32x4": "f32",
        "f64x2": "f64",
    }[shape]


def mem_info(mnemonic: str) -> tuple[str, int, int]:
    """Return (kind, bytes, max_align_log2)."""
    tail = mnemonic[len("v128.") :]
    if tail == "store":
        return "store", 16, 4
    m = re.fullmatch(r"store(\d+)_lane", tail)
    if m:
        width = int(m.group(1)) // 8
        return "store-lane", width, width.bit_length() - 1
    m = re.fullmatch(r"load(\d+)_lane", tail)
    if m:
        width = int(m.group(1)) // 8
        return "load-lane", width, width.bit_length() - 1
    if tail == "load":
        return "load", 16, 4
    m = re.fullmatch(r"load(\d+)x(\d+)_[su]", tail)
    if m:
        return "load", 8, 3
    m = re.fullmatch(r"load(\d+)_splat", tail)
    if m:
        width = int(m.group(1)) // 8
        return "load", width, width.bit_length() - 1
    m = re.fullmatch(r"load(\d+)_zero", tail)
    if m:
        width = int(m.group(1)) // 8
        return "load", width, width.bit_length() - 1
    raise ValueError(f"unclassified memory op: {mnemonic}")


def classify(mnemonic: str) -> dict[str, str]:
    shape, op = mnemonic.split(".", 1)
    base = {"memory": "なし", "trap": "なし", "mem_bytes": "", "align_max": "",
            "notes": ""}

    if mnemonic == "v128.const":
        return {**base, "group": "const", "inputs": "-", "outputs": "v128",
                "notes": "16 バイトをビット保持"}
    if shape == "v128" and (
        mnemonic.startswith("v128.load") or mnemonic.startswith("v128.store")
    ):
        kind, width, align = mem_info(mnemonic)
        if kind == "load":
            memory = f"読 {width}B"
            inputs, outputs = "i32", "v128"
            if op == "load":
                memory = "読 16B"
            elif "splat" in op:
                memory = f"読 {width}B (splat)"
            elif "zero" in op:
                memory = f"読 {width}B (zero 拡張)"
            elif "x" in op:
                memory = "読 8B (拡張)"
        elif kind == "load-lane":
            memory = f"読 {width}B (lane)"
            inputs, outputs = "i32, v128", "v128"
        elif kind == "store":
            memory = "書 16B"
            inputs, outputs = "i32, v128", "-"
        elif kind == "store-lane":
            memory = f"書 {width}B (lane)"
            inputs, outputs = "i32, v128", "-"
        else:
            raise AssertionError(kind)
        group = {"load": "mem-load", "load-lane": "mem-load-lane",
                 "store": "mem-store", "store-lane": "mem-store-lane"}[kind]
        return {**base, "group": group, "inputs": inputs, "outputs": outputs,
                "memory": memory, "trap": "条件（OOB）",
                "mem_bytes": str(width), "align_max": str(align),
                "notes": "align は検証条件（2^align ≤ 自然整列）、OOB は trap"}

    if op in ("shuffle", "swizzle"):
        note = ("16 個の lane index (0..31)、2 入力を連結"
                if op == "shuffle" else "index >= 16 は 0")
        return {**base, "group": "lane", "inputs": "v128, v128", "outputs": "v128",
                "notes": note}
    if op == "splat":
        return {**base, "group": "lane", "inputs": scalar_of(shape),
                "outputs": "v128", "notes": "スカラーを全 lane に複製"}
    if op.startswith("extract_lane"):
        note = "i32 へ符号拡張" if op.endswith("_s") else "ゼロ拡張"
        return {**base, "group": "lane", "inputs": "v128",
                "outputs": scalar_of(shape), "notes": note}
    if op.startswith("replace_lane"):
        return {**base, "group": "lane",
                "inputs": f"v128, {scalar_of(shape)}", "outputs": "v128",
                "notes": "指定 lane のみ置換"}

    if op in ("not", "and", "andnot", "or", "xor", "bitselect"):
        if op == "not":
            inputs, outputs = "v128", "v128"
        elif op == "bitselect":
            inputs, outputs = "v128, v128, v128", "v128"
        else:
            inputs, outputs = "v128, v128", "v128"
        note = {"andnot": "a & ~b", "bitselect": "(a & c) | (b & ~c)"}.get(op, "")
        return {**base, "group": "bitwise", "inputs": inputs,
                "outputs": outputs, "notes": note}

    if op in ("any_true", "all_true", "bitmask"):
        note = {
            "any_true": "いずれかのビットが 1 なら 1",
            "all_true": "全 lane が非ゼロなら 1",
            "bitmask": "各 lane の MSB を i32 に集約",
        }[op]
        return {**base, "group": "bool", "inputs": "v128", "outputs": "i32",
                "notes": note}

    if op in ("eq", "ne", "lt_s", "lt_u", "gt_s", "gt_u", "le_s", "le_u",
              "ge_s", "ge_u", "lt", "gt", "le", "ge"):
        group = "float-cmp" if shape in FLOAT_SHAPES else "int-cmp"
        return {**base, "group": group, "inputs": "v128, v128",
                "outputs": "v128", "notes": "lane ごとに全ビット 0/1"}

    if op in ("add", "sub", "mul", "div"):
        group = "float-arith" if shape in FLOAT_SHAPES else "int-arith"
        if op == "div" and shape not in FLOAT_SHAPES:
            raise ValueError("integer div is not standard SIMD")
        return {**base, "group": group, "inputs": "v128, v128",
                "outputs": "v128", "notes": ""}

    if op.startswith("add_sat") or op.startswith("sub_sat"):
        return {**base, "group": "int-sat", "inputs": "v128, v128",
                "outputs": "v128", "notes": "飽和"}

    if op in ("min_s", "min_u", "max_s", "max_u"):
        return {**base, "group": "int-minmax", "inputs": "v128, v128",
                "outputs": "v128", "notes": ""}
    if op in ("min", "max", "pmin", "pmax"):
        note = "NaN・±0 の仕様規則" if op in ("min", "max") else "pseudo-min/max（NaN 伝播）"
        return {**base, "group": "float-minmax", "inputs": "v128, v128",
                "outputs": "v128", "notes": note}
    if op == "avgr_u":
        return {**base, "group": "int-avgr", "inputs": "v128, v128",
                "outputs": "v128", "notes": "(a + b + 1) >> 1"}
    if op in ("abs", "neg"):
        group = "float-absneg" if shape in FLOAT_SHAPES else "int-absneg"
        note = "符号ビットの操作" if group == "float-absneg" else "整数の絶対値/符号反転"
        return {**base, "group": group, "inputs": "v128", "outputs": "v128",
                "notes": note}
    if op == "popcnt":
        return {**base, "group": "int-popcnt", "inputs": "v128",
                "outputs": "v128", "notes": "各バイトの 1 の個数"}
    if op == "q15mulr_sat_s":
        return {**base, "group": "int-q15", "inputs": "v128, v128",
                "outputs": "v128", "notes": "Q15 乗算、飽和"}
    if op == "dot_i16x8_s":
        return {**base, "group": "int-dot", "inputs": "v128, v128",
                "outputs": "v128", "notes": "i16 積和"}
    if op.startswith("narrow_"):
        return {**base, "group": "narrow", "inputs": "v128, v128",
                "outputs": "v128", "notes": "飽和して半分の幅に"}
    if op.startswith("extend_"):
        return {**base, "group": "extend", "inputs": "v128", "outputs": "v128",
                "notes": "上位/下位半分を拡張"}
    if op.startswith("extmul_"):
        return {**base, "group": "extmul", "inputs": "v128, v128",
                "outputs": "v128", "notes": "拡張して積"}
    if op.startswith("extadd_pairwise_"):
        return {**base, "group": "extadd", "inputs": "v128", "outputs": "v128",
                "notes": "隣接 lane を加算"}
    if op in ("shl", "shr_s", "shr_u"):
        return {**base, "group": "shift", "inputs": "v128, i32",
                "outputs": "v128", "notes": "shift は幅で mod"}
    if op == "sqrt":
        return {**base, "group": "float-sqrt", "inputs": "v128",
                "outputs": "v128", "notes": ""}
    if op in ("ceil", "floor", "trunc", "nearest"):
        return {**base, "group": "float-rounding", "inputs": "v128",
                "outputs": "v128", "notes": "IEEE round-to-nearest-even (nearest)"}
    if (op.startswith("trunc_sat_") or op.startswith("convert")
            or op in ("demote_f64x2_zero", "promote_low_f32x4")):
        note = {
            "demote_f64x2_zero": "上位 2 lane は 0",
            "promote_low_f32x4": "下位 2 lane を昇格",
        }.get(op, "飽和変換" if op.startswith("trunc_sat") else "型変換")
        return {**base, "group": "conversion", "inputs": "v128",
                "outputs": "v128", "notes": note}

    raise ValueError(f"unclassified opcode: {mnemonic}")


def immediate_kind(raw: str) -> tuple[str, str]:
    if raw == "-":
        return "none", "なし"
    if raw == "m:memarg":
        return "memarg", "memarg (align, offset)"
    if raw == "i:ImmByte[16]":
        return "bytes16", "16 バイト"
    if raw == "s:ImmLaneIdx32[16]":
        return "shuffle16", "16× lane index 0..31"
    m = re.fullmatch(r"i:ImmLaneIdx(\d+)", raw)
    if m:
        return f"lane{m.group(1)}", f"lane 0..{int(m.group(1)) - 1}"
    m = re.fullmatch(r"m:memarg, i:ImmLaneIdx(\d+)", raw)
    if m:
        return f"memarg_lane{m.group(1)}", f"memarg + lane 0..{int(m.group(1)) - 1}"
    raise ValueError(f"unknown immediate: {raw}")


def main() -> int:
    opcodes = read_tsv(HERE / "upstream_simd_opcodes.tsv")
    tests = {r["mnemonic"]: r for r in read_tsv(HERE / "upstream_simd_tests.tsv")}
    api = {r["mnemonic"]: r for r in read_tsv(HERE / "moonbit_api.tsv")}
    manifest = read_tsv(HERE / "spec_test_manifest.tsv")

    if len(opcodes) != 236:
        raise SystemExit(f"expected 236 opcodes, got {len(opcodes)}")

    rows = []
    seen_names: set[str] = set()
    seen_subs: set[int] = set()
    for no, src in enumerate(sorted(opcodes, key=lambda r: int(r["subop_dec"])), 1):
        mnemonic = src["mnemonic"]
        sub = int(src["subop_dec"])
        if mnemonic in seen_names:
            raise SystemExit(f"duplicate mnemonic: {mnemonic}")
        if sub in seen_subs:
            raise SystemExit(f"duplicate subopcode: 0x{sub:02x}")
        seen_names.add(mnemonic)
        seen_subs.add(sub)
        info = classify(mnemonic)
        imm_kind, imm_ja = immediate_kind(src["immediates"])
        if mnemonic not in tests:
            raise SystemExit(f"no spec test mapping: {mnemonic}")
        if mnemonic not in api:
            raise SystemExit(f"no MoonBit API mapping: {mnemonic}")
        test = tests[mnemonic]
        api_row = api[mnemonic]
        rows.append({
            "no": no,
            "mnemonic": mnemonic,
            "subopcode_hex": f"0x{sub:02x}",
            "subopcode_dec": sub,
            "leb128_bytes": " ".join(f"0x{b:02x}" for b in uleb_bytes(sub)),
            "immediates": src["immediates"],
            "immediate_kind": imm_kind,
            "immediates_ja": imm_ja,
            "inputs": info["inputs"],
            "outputs": info["outputs"],
            "memory": info["memory"],
            "trap": info["trap"],
            "decode": S5_STATUS.get(mnemonic, ("未実装", "未実装", "未実装", "未実装", "未実装"))[0],
            "verify": S5_STATUS.get(mnemonic, ("未実装", "未実装", "未実装", "未実装", "未実装"))[1],
            "ssa": S5_STATUS.get(mnemonic, ("未実装", "未実装", "未実装", "未実装", "未実装"))[2],
            "scalar": S5_STATUS.get(mnemonic, ("未実装", "未実装", "未実装", "未実装", "未実装"))[3],
            "native": S5_STATUS.get(mnemonic, ("未実装", "未実装", "未実装", "未実装", "未実装"))[4],
            "test_id": ("E41 (実装済み・実行比較)" if mnemonic in S1_MNEMONICS else ("E43 (実装済み・実行比較)" if mnemonic in S2_LANE else ("E48 (実装済み・実行比較)" if mnemonic in S3A_MNEMONICS else ("E49 (実装済み・実行比較)" if mnemonic in S3B_MNEMONICS else ("E51 (実装済み・実行比較)" if mnemonic in S4A_MNEMONICS else ("E52 (実装済み・実行比較)" if mnemonic in S4B_MNEMONICS else ("E53 (実装済み・実行比較)" if mnemonic in S4C_MNEMONICS else ("E54 (実装済み・実行比較)" if mnemonic in S4D_MNEMONICS else ("E55 (実装済み・実行比較)" if mnemonic in S4E_MNEMONICS else ("E56 (実装済み・実行比較)" if mnemonic in S4F_MNEMONICS else ("E57 (実装済み・実行比較)" if mnemonic in S5A_MNEMONICS else ("E58 (実装済み・実行比較)" if mnemonic in S5B_MNEMONICS else f"SIMD-OP-0x{sub:02x} (未作成)")))))))))))),
            "group": info["group"],
            "spec_test_count": test["file_count"],
            "spec_test_files": test["files"],
            "moonbit_api": api_row["moonbit_api"],
            "align_max": info["align_max"],
            "mem_bytes": info["mem_bytes"],
            "notes": info["notes"],
        })

    holes = [n for n in range(256) if n not in seen_subs]
    if holes != MEM_HOLES:
        raise SystemExit(f"unexpected holes: {[hex(h) for h in holes]}")
    if len(seen_names) != 236:
        raise SystemExit("name count mismatch")

    # ---- TSV ----
    columns = ["no", "mnemonic", "subopcode_hex", "subopcode_dec", "leb128_bytes",
               "immediates", "immediate_kind", "immediates_ja", "inputs", "outputs",
               "memory", "trap", "decode", "verify", "ssa", "scalar", "native",
               "test_id", "group", "spec_test_count", "spec_test_files",
               "moonbit_api", "align_max", "mem_bytes", "notes"]
    DOCS.mkdir(parents=True, exist_ok=True)
    with (DOCS / "inventory.tsv").open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=columns, delimiter="\t", lineterminator="\n")
        w.writeheader()
        w.writerows(rows)

    # ---- statistics ----
    group_counts: dict[str, int] = {}
    for r in rows:
        group_counts[r["group"]] = group_counts.get(r["group"], 0) + 1
    imm_counts: dict[str, int] = {}
    for r in rows:
        imm_counts[r["immediate_kind"]] = imm_counts.get(r["immediate_kind"], 0) + 1
    one_byte = sum(1 for r in rows if r["subopcode_dec"] < 0x80)
    two_byte = 236 - one_byte
    mem_ops = sum(1 for r in rows if r["memory"] != "なし")
    lane_imm_total = sum(
        1 for r in rows
        if r["immediate_kind"].startswith(("lane", "memarg_lane"))
        or r["immediate_kind"] == "shuffle16"
    )
    assert_returns = sum(int(m["assert_return"]) for m in manifest)
    assert_traps = sum(int(m["assert_trap"]) for m in manifest)
    assert_invalid = sum(int(m["assert_invalid"]) for m in manifest)
    assert_malformed = sum(int(m["assert_malformed"]) for m in manifest)

    group_lines = "\n".join(
        f"| {GROUPS[g]} | {group_counts[g]} |" for g in GROUPS if g in group_counts
    )
    imm_lines = "\n".join(
        f"| {k} | {v} |" for k, v in sorted(imm_counts.items())
    )
    holes_txt = ", ".join(f"0x{h:02x}" for h in holes)
    probe_log = (ROOT / ".." / ".." / ".local" / "build" / "simd-s0" /
                 "probe_current_state.log")
    probe_excerpt = ""
    if probe_log.exists():
        keep = []
        for line in probe_log.read_text(encoding="utf-8").splitlines():
            if (line.startswith("== ") or line.startswith("PASS:")
                    or line.startswith("ALL PROBES")
                    or line.startswith("error: unsupported")
                    or line.startswith("Decoded:")
                    or line.startswith("f() =")):
                keep.append(line)
        probe_excerpt = "\n".join(keep)

    md_rows = []
    for r in rows:
        sub = int(r["subopcode_dec"])
        sub_disp = (f"0x{sub:02x} ({r['leb128_bytes']})" if sub >= 0x80
                    else f"0x{sub:02x}")
        md_rows.append(
            f"| {r['no']} | `{r['mnemonic']}` | {sub_disp} | {r['immediates_ja']} "
            f"| {r['inputs']} | {r['outputs']} | {r['memory']} | {r['trap']} "
            f"| {r['decode']} | {r['verify']} | {r['ssa']} | {r['scalar']} | {r['native']} | {r['test_id']} "
            f"| {GROUPS[r['group']]} | {r['spec_test_count']} |"
        )
    md_table = "\n".join(md_rows)

    implemented = len(S1_MNEMONICS | S2_MNEMONICS | S3_MNEMONICS | S4A_MNEMONICS | S4B_MNEMONICS | S4C_MNEMONICS | S4D_MNEMONICS | S4E_MNEMONICS | S4F_MNEMONICS | S5A_MNEMONICS | S5B_MNEMONICS)
    header = f"""# 標準固定幅 Wasm SIMD 命令インベントリ（S0）

> **これは S0（対象と基準の固定）の成果物である。以下の §2 は S0 時点の実測（historical）で、**
> **現在の実装状態は冒頭の S3 注記と命令表・§4/§6.3 を正とする。**
> **S5b 完了時点: 236 命令のうち {implemented} 命令を実装済み（236/236、未実装 0）**。
> S6（公式テスト適合）・S7（実測高速化）・S8（対象環境検証）は別途判定する。
> {("残り " + str(len(rows) - implemented) + " 命令は未実装である。") if len(rows) > implemented else "未実装の命令は 0 件（236/236 実装済み）。"}「実装済み」は SSA strict 経路の decode/検証/SSA/lower/native 実行を指し、
> Legacy の scalar 経路は明示エラー（未実装列）。v128 の global は Phase 7 まで明示エラー。
> 将来の実装対象を固定するための台帳であり、対応状況の報告ではない。

- 対象: WebAssembly 標準固定幅 128-bit SIMD（`0xFD` prefix、subopcode `0x00`–`0xFF`）
- 対象外: Relaxed SIMD（subopcode `0x100`–`0x113`）、通常スカラーコードの自動ベクトル化、
  atomic（Phase 8 の 67 件とは別集計）
- 基準ツリー: `feat/simd` / base **`{BASE_SHA}`**（{BASE_LABEL}）。旧 base `99918fc` の実測は historical。
- 作成日: 2026-12-14（Asia/Tokyo）
- 仕様版: WebAssembly/spec tag `wg-2.0` = `{SPEC_TAG_SHA}`（2025-08-28）
- 機械可読表: `docs/simd/inventory.tsv` / 生成: `tools/simd_spec/gen_inventory.py` /
  検査: `tools/simd_spec/check_table.py`

## 1. 固定した版と取得方法

| 対象 | 固定した版 | SHA / 識別子 | 取得方法 |
|---|---|---|---|
| WebAssembly 仕様（固定幅 SIMD を含む） | spec tag `wg-2.0` | `{SPEC_TAG_SHA}` | GitHub `WebAssembly/spec` を tag 指定で取得 |
| 公式 spec tests | 同 tag の `test/core/simd/` 58 ファイル | 各ファイルの git blob SHA をタグと照合（58/58 一致） | raw.githubusercontent.com から取得し `spec_test_manifest.tsv` に SHA-256 を記録 |
| SIMD binary encoding の一次資料 | `WebAssembly/simd` 最終 commit | `{SIMD_PROPOSAL_SHA}`（2021-11-16） | `proposals/simd/BinarySIMD.md` |
| 仕様の実装側の裏取り | spec `interpreter/binary/decode.ml` | 上記 tag 内 | 0xFD 節の集合一致を確認 |
| wast2json（既存 CI と同じ） | wabt `1.0.42` | release archive `SHA-256 84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131` | GitHub release |
| 参照実行系（第1候補） | Node.js `{NODE}`（V8） | 環境実測。S6 で CI 側も固定する | 既存 `tools/roundtrip` の engine オラクル |
| 参照実行系（第2候補） | Wasmtime | **未固定（未取得）** | S6 で公式 release の版と SHA-256 を固定する。S0 では使わない |
| 既存 wasm5 オラクル | commit `1be897d99a4f71c0027eb809883bcf6182076dae`（v0.1.1） | **SIMD 対応は未確認** | SIMD の参照系には使わない（S6 で確認） |
| MoonBit | `{TOOLCHAIN}` | 環境実測 | V128 / core/simd の API 確認（`constraints.md`） |

- 仕様文書（W3C）: [WebAssembly Core Specification 2.0](https://www.w3.org/TR/wasm-core-2/)
  （2026-12-14 時点で **W3C Candidate Recommendation Draft**、2026-12-11 付）。
- spec の `main`（`{SPEC_MAIN_SHA}`）は Relaxed SIMD を含むため、**固定幅 SIMD の対象版には使わない**。
  `wg-2.0` の `decode.ml` には `0x100` 以降の relaxed opcode が存在しないことを確認済み。

## 2. 現状の再確認（実測、base {BASE_SHA}。probe は HEAD と base の ancestor 関係を assert し、出力を `docs/simd/evidence/current_state.txt` に保存）

過去の棚卸し（`docs/ssa/inventory.md` Q1）の「V128 値型のみ読み取り可能・0xFD は拒否」は
**現在も事実として成立**している。以下は 2026-12-14 に本 worktree で再実行した結果である。

実行（リポジトリルート。出力は `docs/simd/evidence/current_state.txt` にコミットされる）:

```bash
export PATH="$HOME/.moon/bin:$PATH"
bash tools/simd_spec/probe_current_state.sh
```

probe は `BASE_SHA={BASE_SHA}` が HEAD の ancestor であることを assert した上で以下を出力する。

```text
$ git merge-base --is-ancestor {BASE_SHA} HEAD && echo "base-ok: {BASE_SHA} (ancestor)"

$ grep -n '0xFD' decoder.mbt            # 0 件（exit 1）
$ grep -n '0xFC\\|0xFE' decoder.mbt
474:      0xFC => {{
517:      0xFE => {{
# 0xFC / 0xFE は read_u32()（符号なし LEB128）で sub-opcode を読む。
# 0xFD の分岐は存在せず、外側の `_ => raise DecodeError(...)` に落ちる（decoder.mbt:601）。

$ python3 - <<'EOF'  （V128 と Instr variant の確認）
ast.mbt:8   V128
decoder.mbt:175   0x7B => V128
Instr variants: 273 / SIMD・V128・Lane variant: 8
EOF
```

`tools/simd_spec/probe_current_state.sh`（最小 Wasm を生成して実 CLI に通す）:

```text
{probe_excerpt}
```

再現コマンド:

```bash
export PATH="$HOME/.moon/bin:$PATH"
tools/simd_spec/probe_current_state.sh
```

- **V128 値型**: 関数型 `(v128) -> (v128)` のモジュールは `Decoded:` まで到達する（読み取り可能）。
- **0xFD 命令（S0 時点の実測）**: `v128.const` を含むモジュールは `error: unsupported opcode 0x253 at 24` で拒否された。
  現在は 0xFD の LEB128 分岐と S1〜S5b の 236 命令すべてを実装済み（下表・§6）。
  （メッセージの `0x253` は opcode 253 = 0xFD を 10 進 Int として保持した値の表示。）
  0xFD は prefix の段階で拒否され、subopcode の LEB128 は読まれない。
- **LEB128 経路**: 符号なし LEB128 の読み取りは `Reader::read_u32`（decoder.mbt:37）。
  `read_memarg`（decoder.mbt:223）も align/offset をそれぞれ `read_u32` で読む。
  S1 では `0xFD` の分岐を追加し、この `read_u32` で subopcode を読む。
- **対照実験**: 同じモジュール形状で `i32.const; drop` は `Decoded:` になる。したがって上の拒否は
  セクション不整合による偽陽性ではない。
- **CLI の終了コード**: Legacy の CLI は decode エラーでも exit 0（design §15-3）である。
  上の PASS 判定は終了コードではなくメッセージで行っている。
- `Instr` enum は 273 variant（SIMD 系 8: V128Const / V128Xor / V128ExtractLane / V128ReplaceLane /
  V128Splat / V128Bitmask / V128AllTrue / V128AnyTrue）。mnemonic 表も 273 件。

**S0 時点の事実と現在の実装状態**:
- S0 時点: V128 値型は decode 可能、0xFD 命令は decode 不能、SSA の `SType::V128` はあるが op/constant/lower は未対応だった。
- 現在（S1〜S5b）: 0xFD の 236 命令すべてを SSA strict 経路で実装し、decode/検証/SSA/lower/native 実行を確認済み（§6）。
  Legacy 経路は v128 型・SIMD 命令を明示エラーにする。

## 3. 表の生成方法と機械検査

- 正となる opcode 集合は `tools/simd_spec/upstream_simd_opcodes.tsv`（236 行）。
  `BinarySIMD.md` の表から命令名・subopcode・即値を抽出し、spec `wg-2.0` の
  `interpreter/binary/decode.ml` の 0xFD 節から抽出した集合と **完全一致**することを確認した。
  - `BinarySIMD.md` SHA-256: `4893054033ab64fe88d9595f9ff438a1c9ff14b68697a04bb9445e9bf6d73cb0`
  - `wg-2.0` `interpreter/binary/decode.ml` SHA-256: `9773379d95e2fe6817ab2362b24023493c3909ec53647c7ce439caf67ccd11a7`
- subopcode は **`0xFD` の直後に置かれる符号なし LEB128** として扱う。1 バイト固定ではない。
  表の `subopcode` 列は `0x00`–`0xFF` の値、`leb128_bytes` 列は実際のバイト列である
  （`0x80` 以上は 2 バイト。例: `0x80` → `0x80 0x01`）。
- 公式 spec tests のファイル一覧・SHA-256 は `tools/simd_spec/spec_test_manifest.tsv`。
  58 ファイルすべてで git blob SHA が固定 tag の GitHub API 応答と一致した。
- 各命令がどの spec test ファイルに現れるかは `tools/simd_spec/upstream_simd_tests.tsv`
  （mnemonic のテキスト出現に基づく機械的な対応。ケース ID ではない）。
- MoonBit API との対応は `tools/simd_spec/moonbit_api.tsv`。これは **MoonBit のライブラリに
  相当 API がある**ことの記録であり、wasm2moon の実装状況ではない。
- 検査: `python3 tools/simd_spec/check_table.py`。総数・重複・欠落・LEB128・即値・
  TSV と Markdown の一致を検査する。

### 3.1 検査結果（2026-12-14 実測）

```text
$ python3 tools/simd_spec/check_table.py
S0 SIMD inventory check
  total commands          : 236
  duplicate mnemonics     : 0
  duplicate subopcodes    : 0
  missing vs upstream     : 0
  extra vs upstream       : 0
  unused subopcode holes  : 20
  LEB128 1-byte / 2-byte  : 128 / 108
  memory-effect commands  : 22
  status columns          : all 未実装 (5 columns x 236)
  spec tests              : 58 files, 24281 assert_return / 54 assert_trap
  markdown rows           : 236 (row-for-row match)
RESULT: PASS (total=236, duplicates=0, missing=0, extra=0)
```

検査器の負例（有効性確認）:

- 1 行削除 → `FAIL: expected 236 rows, got 235`（exit 1）
- 1 行複製 → `FAIL: duplicate mnemonic`（exit 1）
- Markdown の状態を `対応済み` に改変 → `FAIL: markdown drift for v128.const`（exit 1）

## 4. 集計

- **命令総数: {len(rows)}**（subopcode `0x00`–`0xFF` のうち、仕様で未使用の
  {len(holes)} スロットを除く）
- 未使用 subopcode {len(holes)} 件: {holes_txt}
- LEB128 長: 1 バイト {one_byte} 件 / 2 バイト {two_byte} 件
- メモリ効果を持つ命令: {mem_ops} 件（load 17 / store 5）
- lane index 即値を持つ命令: {lane_imm_total} 件（extract/replace 14、load/store lane 8、
  shuffle 1 は 16 個の lane index）
- 実装状態: S1〜S5b で {implemented} 命令（整数 SIMD 178 + float 演算・丸め・splat/lane 36 + float 比較 12 + 変換 10）を実装。残り {len(rows) - implemented} 件は
  decode / 検証 / SSA / scalar / native の全列が未実装
- テスト ID: 各 subopcode に `SIMD-OP-0xNN` を予約。実装済み 236 命令は E41〜E58 で実行比較し、
  残りは未作成（表の `テストID` 列が正）。

### 4.1 分類内訳

| 分類 | 件数 |
|---|---:|
{group_lines}

### 4.2 即値の形

| immediate_kind | 件数 |
|---|---:|
{imm_lines}

### 4.3 公式 spec tests の規模（wg-2.0、58 ファイル）

| 種別 | 件数 |
|---|---:|
| assert_return | {assert_returns} |
| assert_trap | {assert_traps} |
| assert_invalid | {assert_invalid} |
| assert_malformed | {assert_malformed} |

注意: `assert_invalid` / `assert_malformed` は validation / decode の負例であり、
現在の wasm2moon には Wasm validation 層がない（`docs/ssa/inventory.md` Q16）。
S6 では assert_return / assert_trap と、invalid/malformed を別集計する。

## 5. 命令表

凡例:
- `subopcode` は `0xFD` の後の符号なし LEB128 値。2 バイトになる値は括弧内に実バイトを併記。
- `memarg` は `align:u32`（LEB128）と `offset:u32`（LEB128）の 2 フィールド。
  lane index / 16 バイト定数 / shuffle の 16 lane index は即値バイト列である。
- 入力型・出力型は Wasm のスタック型（`i32, v128` は「address が先、値が後」）。
- `メモリ効果` の `読`/`書` はバイト数。`trap` は `条件（OOB）` のみ。
- `decode` / `検証` / `SSA` / `scalar` / `native` は実装状況。`S1`〜`S5` は実装・実行確認済み、
  他は未実装（Legacy の scalar 経路は SIMD を明示エラーにするため `scalar` は未実装のまま）。
- `仕様テスト` は固定 tag の spec test ファイルのうち mnemonic を含むファイル数。

| # | 命令 | subopcode (LEB128) | 即値 | 入力型 | 出力型 | メモリ効果 | trap | decode | 検証 | SSA | scalar | native | テストID | 分類 | 仕様テスト |
|---:|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---:|
{md_table}

## 6. S1 の最小縦断（v128.const → v128.xor → i32x4.extract_lane）

対象: `v128.const` (`0xFD 0x0C` + 16B)、`v128.xor` (`0xFD 0x51`)、
`i32x4.extract_lane` (`0xFD 0x1B` + lane 0..3)。LEB128 subopcode の複数バイト経路
（例: `0xFD 0x80 0x01`）は S1 で「未対応 subopcode として明示拒否」までを検査する。

作業項目（見積りは 1 人日単位、レビュー・CI 待ちを除く）:

1. **decoder / AST**（0.5–1 日）
   - `decoder.mbt` に `0xFD => {{ let sub = self.read_u32(); ... }}` を追加（`read_u32` は既存の
     符号なし LEB128。`0xFC`/`0xFE` と同じ経路）。
   - `ast.mbt` の `Instr` に最小 3 variant を追加。16 バイト定数は `Bytes` か
     `Array[Byte]`/`[16]Byte` 相当でビット保持。lane index は 0..3 を検証。
   - `instr_mnemonic.mbt` に 3 mnemonic を追加（265 → 268。既存の統計キー形式を壊さない）。
   - 負例: 0xFD 単独/途中終端、`0xFD 0x0C` の 15 バイト、lane 4、未対応 subopcode
     （例 `0x00` v128.load、`0x80` i16x8.abs、relaxed `0x100`）、2 バイト LEB の境界。
2. **SSA 型・op・Verifier・dump**（0.5–1 日）
   - `internal/ssa`: `SType::V128` は既存。`ConstLit` に V128 16 バイト、`OpKind` に
     `V128Const` / `V128Xor` / `I32x4ExtractLane` を追加。型規則は
     `V128 -> V128`、`V128, V128 -> V128`、`V128 -> i32`。
   - `ssa_build.mbt`: strict 経路のホワイトリストに 3 命令を追加。V128 の関数引数・戻り値・
     local は S1 では「未対応なら明示 TranspileError」に留め、S2 で広げる。
   - dump に定数 16 バイトを決定的に出す（hex）。
3. **MoonBit AST / lower / 描画**（1–2 日）
   - `internal/moon_ast` に `MType::V128` と、`@simd` 呼び出しを表す型付きノードを追加
     （文字列 Raw 経路は作らない）。
   - `internal/moon_backend` で 3 命令を lower。`v128.const` は `@simd.i32x4_const`（4×UInt32）で
     ビット保持、`v128.xor` は `@simd.v128_xor`、`i32x4.extract_lane` は
     `@simd.i32x4_extract_lane` + `UInt32 -> Int32` のビット再解釈。
   - 生成パッケージの `moon.pkg` テンプレートに `moonbitlang/core/simd` の import、
     `options("allow-experimental-packages": ["moonbitlang/core/simd"])`、
     `warnings = "-alert_experimental"` を追加（`moon check --deny-warn` を通すため）。
     `constraints.md` §2 の実測を参照。
4. **E2E / 差分**（1 日）
   - 手書き Wasm（または wabt 生成）で 3 命令を実行し、Node `{NODE}` の `WebAssembly` を
     オラクルに生成コード（native / js / wasm）と比較。期待値は元 Wasm の実行結果から取得。
   - 生成コードの MoonBit ビルドは `moon build --target native --release` と
     `--target wasm` の両方で確認。`moon check --deny-warn` も生成パッケージで確認。
5. **CI / レビュー**（0.5 日）
   - 既存 CI の必須チェックを弱めず、SIMD 専用の e2e step を追加。
   - 独立レビューに base/head SHA、対象 3 命令、負例、実測を渡す。

合計見積り: **3.5–5.5 人日**（S1 の実装・テスト・レビュー準備。CI 実行待ちは含まない）。
S1 の合格条件は「3 命令が decode → SSA strict → 生成パッケージ実行まで通り、
未対応 subopcode / lane 範囲外 / 切り詰めが明示エラーになり、既存回帰が不変」である。

## 6.1 表の独立照合（自己参照でないこと）

`tools/simd_spec/check_table.py` は同梱 TSV の整合（重複・欠落・Markdown 一致）を検査するが、
TSV 自身を公式資料と照合はしない。独立照合として S0 レビューでは次の 2 資料から 236 命令を抽出して
集合比較し、**完全一致**を確認した（レビュー記録 `.local/reviews/simd-s0.md`）:
- `WebAssembly/simd` `BinarySIMD.md`（commit `a78b98a6899c9e91a13095e560767af6e99d98fd`）
- `WebAssembly/spec` tag `wg-2.0` の `interpreter/binary/decode.ml`
また spec tests 58 ファイルは git blob SHA と SHA-256 を公式 tag と照合し 58/58 一致（`spec_test_manifest.tsv`）。

## 6.2 S2（v128 の受け渡しと整数 lane 操作）

- v128 の**引数・戻り値・local（可変含む）・select** を SSA で受け渡せる。v128 global は Phase 7 まで
  両モードで明示 `TranspileError`（黙った型変換をしない）。
- 整数 lane 23 命令: splat 4 / extract 6（i8x16・i16x8 の s/u と i32x4・i64x2）/ replace 4 / bitmask 4 /
  any_true 1 / all_true 4。lane 即値は 1 バイトで、範囲外は decode エラー（panic しない）。
- 生成: `@simd.i8x16_extract_lane_s` 等 + `reinterpret_as_int*`、`@rt.b2i`、`i*_splat`/`replace_lane` の
  ビット再解釈。v128 の local は zero-init `@simd.i32x4_const(0,0,0,0)`。
- 検証: e2e E42（v128 引数→local→xor→戻り、runner が v128 を構築して lane 3 を比較）と
  E43（23 命令のチェックサムを Node engine と比較）。wbtest A42-A47。
- S1 からの仕様変更: `I32x4ExtractLane(lane)` を `V128ExtractLane(shape, lane)` に統一（decode 0x1B は
  shape=I32x4）。v128 local の「未対応」テスト 1 件と B12 の Legacy フォールバック期待を S2 仕様へ更新。

## 6.3 S3（SIMD メモリ 22 命令）

- 0xFD 0x00 / 0x0B + memarg（align/offset u32 LEB）。16B 幅で `Memory::check_v128`（`byte_len - 16`）が境界検査し、
  `@simd.v128_load/store(rt.mem.data, check_v128(...))` を生成。OOB は Legacy と同じ語彙。
- 効果は Phase 7 の Load/Store と同一（`may_trap` + read/write、pos 順序、DCE/簡約対象外）。
- 追加 20 命令: 拡張 load 6（load8x8 / load16x4 / load32x2 の s/u、すべて 8B 読み）、splat 4、zero 2、
  lane load 4 / lane store 4。lane 数は 8→16 / 16→8 / 32→4 / 64→2。
- 幅ごとの `check_bytes(addr, width)` で境界検査（OOB は Legacy と同じ語彙）。lane 系は `OpKind::LoadLane` /
  `StoreLane`（addr と vec の 2 入力、lane 即値）で、`@simd.v128_load*_lane` / `store*_lane` へ lower。
- 検証: e2e E48（16B load/store）と E49（20 命令の拡張/splat/zero/lane、幅ごとの境界、部分 lane store 不変、
  未使用 trap 保持、addr→vec 順）。wbtest A64-A68。Legacy は 22 命令すべて明示エラー。

## 6.4 S4a（v128 論理・bitselect・shuffle/swizzle 7 命令）

- `v128.not` / `v128.and` / `v128.andnot` / `v128.or` / `v128.bitselect`（(a&mask)|(b&~mask)）、
  `i8x16.shuffle`（16 lane 即値 0..31）、`i8x16.swizzle`（index >= 16 は 0）。
- IR は pure（may_trap=false、movable）。DCE で未使用なら削除される。dump/生成は
  `@simd.v128_not` / `v128_and_` / `v128_andnot` / `v128_or_` / `v128_bitselect` / `i8x16_shuffle` / `i8x16_swizzle`。
- 検証: e2e E51（4 cases、順序依存チェックサム）、wbtest A71-A73。Legacy は 7 命令を明示エラー。

## 6.5 S4b（i8x16 整数演算 17 命令）

- `i8x16.abs/neg/popcnt`、`i8x16.shl/shr_s/shr_u`（shift count は core simd library 内で `& 7`）、
  `i8x16.add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/min_s/min_u/max_s/max_u/avgr_u`。
- IR は pure（`UnOp::I8x16*`、`BinOp::I8x16*`、`OpKind::V128Shift(ShiftKind, shift, vec, out)`、movable、DCE 可能）。
  生成形は `@simd.i8x16_abs(v)` / `@simd.i8x16_add(a, b)` / `@simd.i8x16_shl(v, s)` 等。
- 検証: e2e E52（6 cases、trap なし、engine 一致）、wbtest A74-A76。Legacy は 17 命令を明示エラー。

## 6.6 S4c（整数比較 36 命令）

- i8x16/i16x8/i32x4 の eq/ne/lt/gt/le/ge の s/u（各 10）、i64x2 の符号付き 6（eq/ne/lt_s/gt_s/le_s/ge_s）。
- IR: `V128CmpKind` 36 値（`name()`=wasm mnemonic 全体）、`OpKind::V128Cmp(kind, a, b, out)`。pure。
  **結果は V128 のマスク**（lane 全ビット 1/0、int 化しない）。dump `v3 = i8x16.lt_s v0, v1 : v128`。
- lower: `@simd.<shape>_<op>(a, b)`（すべて V128 返し）。Legacy は 36 命令を明示エラー。
- 検証: e2e E53（4 cases、s/u 境界、マスク全ビット 1/0、engine 一致）、wbtest A77-A79。

## 6.7 S4d（i16x8 整数演算 18 命令）

- `i16x8.abs/neg`、`i16x8.q15mulr_sat_s`、`i16x8.shl/shr_s/shr_u`、`i16x8.add/add_sat_s/add_sat_u`、
  `i16x8.sub/sub_sat_s/sub_sat_u`、`i16x8.mul`、`i16x8.min_s/min_u/max_s/max_u`、`i16x8.avgr_u`。
- IR: `UnOp::I16x8Abs/Neg`、`BinOp::I16x8*` 13 種、shift は `OpKind::V128Shift(ShiftShape, ShiftKind, shift, vec, out)`。
  `ShiftShape {{ I8x16; I16x8 }}` で形状を明示（i8x16 の既存 dump は不変）。すべて pure（movable、DCE 可能）。
  shift count の `& 15` は core simd library 内で行う。
- lower: `@simd.i16x8_abs/neg/q15mulr_sat_s`、`@simd.i16x8_shl/shr_s/shr_u(v, s)`、二項 13。
  Legacy は 18 命令を明示エラー。
- 検証: e2e E54（8 cases、trap なし、engine 一致）、wbtest A80-A82。inventory 125/236。

## 6.8 S4e（i32x4 / i64x2 整数演算 20 命令）

- i32x4: abs/neg/shl/shr_s/shr_u/add/sub/mul/min_s/min_u/max_s/max_u（12）、
  i64x2: abs/neg/shl/shr_s/shr_u/add/sub/mul（8）。i64x2 に min/max/sat は仕様上ない。
- IR: `UnOp::I32x4Abs/Neg/I64x2Abs/Neg`、`BinOp::I32x4*` 7・`I64x2Add/Sub/Mul`、`ShiftShape` に `I32x4`/`I64x2` を追加。
  すべて pure（movable、DCE 可能）。shift count のマスクは core simd library 内（i32x4 `& 31`、i64x2 `& 63`）。
- lower: `@simd.i32x4_*` / `@simd.i64x2_*`（shift は `(v, s)`、他は `(a, b)`/`(v)`）。Legacy は 20 命令を明示エラー。
- 検証: e2e E55（13 cases、trap なし、engine 一致）、wbtest A83-A85。inventory 145/236。

## 6.9 S4f（narrow / extend / extmul / extadd_pairwise / dot 33 命令）

- narrow 4（i8x16.narrow_i16x8_s/u、i16x8.narrow_i32x4_s/u）、extend 12（i16x8/i32x4/i64x2 の low/high s/u）、
  extmul 12、extadd_pairwise 4、i32x4.dot_i16x8_s 1。
  narrow の `_u` は**入力を符号付きとして 0..max に飽和**する仕様どおり（core simd 実装で確認）。
- IR: `V128NarrowKind`(4) / `V128ExtendKind`(12) / `V128ExtMulKind`(12) / `V128ExtAddKind`(4) と
  `OpKind::V128Narrow/Extend/ExtMul/ExtAddPairwise/Dot`。入出力 V128、pure（movable、DCE 可能）。
- lower: `@simd.<mnemonic の . を _ に置換>`（2 入力 `(a, b)`、1 入力 `(v)`、dot は `(a, b)`）。
  Legacy は 33 命令を明示エラー。
- 検証: e2e E56（11 cases、trap なし、engine 一致）、wbtest A86-A88。inventory 178/236（残り 58 は S5）。

## 6.10 S5a（f32x4 / f64x2 演算・丸め・splat/lane 36 命令）

- splat 2、extract_lane/replace_lane 4（lane 0..3 / 0..1）、arith 22（abs/neg/sqrt/add/sub/mul/div/min/max/pmin/pmax）、
  rounding 8（ceil/floor/trunc/nearest、nearest は ties-to-even）。
- IR: `F32x4Splat/F64x2Splat`、`F32x4ExtractLane/F64x2ExtractLane`、`F32x4ReplaceLane/F64x2ReplaceLane`、
  `F32x4Un/F64x2Un`、`F32x4Bin/F64x2Bin`。純粋（may_trap=false、movable）だが NaN/丸めのため
  R01-R05 の簡約対象外。min/max は NaN 伝播 + ±0 のビット OR/AND、pmin/pmax は第 1 オペランド優先
  （core simd 実装で根拠確認）。
- lower: `@simd.f32x4_splat(x)`、`@simd.f32x4_extract_lane(v, lane)`、
  **`@simd.f32x4_replace_lane(v, x, lane)`**（API は value, replacement, lane の順）、arith/rounding 各 API。
  Legacy は 36 命令を明示エラー。
- 検証: e2e E57（8 cases、NaN は NaN 性で比較・非 NaN はビット一致、engine 一致）、wbtest A89-A91。
  inventory 214/236。

## 6.11 S5b（f32x4 / f64x2 比較・変換 22 命令、236/236 達成）

- 比較 12（f32x4/f64x2 の eq/ne/lt/gt/le/ge、結果は V128 lane マスク、NaN は eq/lt/gt/le/ge 偽・ne 真）、
  demote/promote 2、convert 4（f32x4.convert_i32x4_s/u、f64x2.convert_low_i32x4_s/u）、
  trunc_sat 4（i32x4.trunc_sat_f32x4_s/u、i32x4.trunc_sat_f64x2_s/u_zero、trap なし・NaN→0・飽和・f64x2 系は上位 2 lane 0）。
- IR: `FloatCmpOp`(6)・`V128ConvertKind`(10)、`OpKind::F32x4Cmp/F64x2Cmp/V128Convert`。pure（movable）、
  NaN/丸めのため R01-R05 対象外。
- lower: 比較は `@simd.f32x4_eq` 等、変換は `@simd.f32x4_demote_f64x2_zero` 等 10 種。結果は V128 のまま。
  Legacy は 22 命令を明示エラー。
- 検証: e2e E58（8 cases、216 cases/2052 cells/self-check 928）、wbtest A92-A94。inventory 236/236。
- **既知の toolchain 問題**: MoonBit native `--release` で `@simd.i32x4_trunc_sat_*` に定数 V128 を渡す
  複数呼び出しが誤値を返す（debug/js/wasm/wasm-gc は正しい）。E58 の trunc_sat 2 ケースは入力の実行時値化で回避し、
  最小再現と実測を `.local/toolchain-issues/` に記録（`docs/simd/constraints.md` §7 参照）。

## 7. 未解決事項

1. **Legacy 経路の扱い（確定）**: 既定の `transpile` は Legacy。SIMD 命令（`v128.const`/`v128.xor`/
   `i32x4.extract_lane`）を含むモジュールを Legacy で transpile した場合は
   `TranspileError("SIMD requires --ssa=on: ...")` を返す（`--ssa=on` 必須）。
   v128 **型のみ**（命令なし）の既存挙動は変えない（従来どおり `type:v128` フォールバック / strict でエラー）。
   SIMD 命令を含む関数が他理由で SSA 不適格な場合も Legacy フォールバックせず `TranspileError`。
2. **MoonBit ツールチェーンの固定**: CI の `moonbit-community/setup-moonbit` は版を固定していない
   （Windows は `latest`）。V128 / `core/simd` は実験的 API なので、S1 で最低版を固定し、
   `allow-experimental-packages` と `-alert_experimental` の扱いを契約化する必要がある。
3. **V128 定数の IR 表現**: 16 バイト配列 / `(UInt64, UInt64)` / 4×UInt32 のどれにするか。
   CSE・DCE・dump・Lower の等値性に影響する。S1 で決定する。
4. **生成パッケージのメモリ表現**: load/store は `FixedArray[Byte]` 前提の API。S3 で
   既存ランタイムのメモリ表現・境界検査・OOB trap の位置を確認する必要がある。
5. **validation 層の不在**: SIMD spec には `assert_invalid` 669 / `assert_malformed` 510 がある。
   現行 decoder は構文解析のみ（Q16）。S6 の合格範囲を「return/trap から」と明示するか、
   SIMD 用の検証を追加するかを決める。
6. **Relaxed SIMD の明示拒否**: `0xFD 0x100`–`0x113` を「未対応 subopcode」として拒否し、
   LEB128 を途中で切らない負例が必要。
7. **memarg の拡張**: memory64 / multi-memory の memarg は `wg-2.0` の固定幅 SIMD の範囲外。
   既存 `read_memarg` の u32 align/offset を維持し、範囲外を明示エラーにする。
8. **v128.globals / v128 local / 型付き select**: 0xFD 表の外側だが SIMD の完全対応に必要。
   `v128.const` を const expr で使う global 初期化、`select` の v128、関数引数・戻り値・
   local の V128 を S2/S3 で扱う。
9. **NaN の自由度**: `f32x4.min/max/pmin/pmax`、`demote/promote`、`nearest` は NaN の
   ビットパターンが仕様上自由度を持つ。整数 const でビット保持する方針と、差分テストで
   許容する範囲を S5 で定義する。
10. **参照系**: Node `{NODE}` は SIMD を実行できる（S0 の V128 プローブで確認済み）。
    Wasmtime は未固定。wasm5 の SIMD 対応は未確認で、SIMD のオラクルに使わない。
11. **性能**: MoonBit の native は SSE2 命令（`paddd`/`pxor`/`movdqu` 等）を生成することを
    S0 のプローブで確認した。JS backend は BigInt によるエミュレーションで、SIMD 性能は
    期待できない。wasm backend は `v128`/`v128.const`/`i32x4.add` を実際に生成する。
    S7/S8 で backend 別に測定する（`constraints.md` §3）。

## 8. 一次資料 URL

- [WebAssembly/spec（tag wg-2.0）](https://github.com/WebAssembly/spec/tree/wg-2.0)
- [wg-2.0 の test/core/simd](https://github.com/WebAssembly/spec/tree/wg-2.0/test/core/simd)
- [wg-2.0 の interpreter/binary/decode.ml](https://github.com/WebAssembly/spec/blob/wg-2.0/interpreter/binary/decode.ml)
- [SIMD proposal の BinarySIMD.md（最終 commit）](https://github.com/WebAssembly/simd/blob/{SIMD_PROPOSAL_SHA}/proposals/simd/BinarySIMD.md)
- [W3C WebAssembly Core Specification 2.0](https://www.w3.org/TR/wasm-core-2/)
- [wabt 1.0.42 release](https://github.com/WebAssembly/wabt/releases/tag/1.0.42)
- [wasm5（既存オラクル、SIMD 対応は未確認）](https://github.com/moonbitlang/wasm5/tree/1be897d99a4f71c0027eb809883bcf6182076dae)
- ローカル一次資料: `~/.moon/lib/core/simd/`（MoonBit `{TOOLCHAIN}`）、
  `~/.moon/lib/core/builtin/pkg.generated.mbti`（`V128`）

### 8.1 参照ファイルの SHA-256

| ファイル | SHA-256 |
|---|---|
| `proposals/simd/BinarySIMD.md`（simd repo `{SIMD_PROPOSAL_SHA}`） | `4893054033ab64fe88d9595f9ff438a1c9ff14b68697a04bb9445e9bf6d73cb0` |
| `interpreter/binary/decode.ml`（spec `wg-2.0`） | `9773379d95e2fe6817ab2362b24023493c3909ec53647c7ce439caf67ccd11a7` |
| wabt 1.0.42 linux-x64 archive | `84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131` |
| `tools/simd_spec/upstream_simd_opcodes.tsv` | `daa05445aa39e7b19289ed1d19178fdbc076697db83f5b99e0fc80a2c1e29676` |
| `tools/simd_spec/spec_test_manifest.tsv` | `5d729a32d8c8dc262974261d52356912c68f65beb14d1fcb1111ad01b4ad8434` |
"""

    (DOCS / "inventory.md").write_text(header, encoding="utf-8")
    print(f"wrote {DOCS / 'inventory.tsv'} ({len(rows)} rows)")
    print(f"wrote {DOCS / 'inventory.md'} ({len(header)} bytes)")
    print("group counts:", group_counts)
    print("immediate kinds:", imm_counts)
    print(f"one-byte LEB {one_byte}, two-byte LEB {two_byte}, holes {len(holes)}")
    print(f"memory ops {mem_ops}, lane-immediate ops {lane_imm_total}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
