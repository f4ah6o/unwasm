#!/usr/bin/env python3
"""Mechanical checks for docs/simd/inventory.tsv + inventory.md (S0).

Checks:
  * 236 rows, unique mnemonic/subopcode, exact set equality with the pinned
    upstream opcode table.
  * canonical unsigned LEB128 encoding of every subopcode, 20 known holes.
  * immediate kinds and lane-index widths.
  * memory effect / trap / alignment consistency.
  * implementation-status columns are "未実装" except the S1 commands, which must carry
    exactly their documented S1 status (decode/verify/SSA/native = S1, scalar = 未実装).
  * every row has a spec-test mapping and a MoonBit API mapping.
  * spec test file lists are a subset of the pinned manifest.
  * the Markdown table matches the TSV row-for-row (no drift).

Exit code 0 only if every check passes.
"""

from __future__ import annotations

import csv
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DOCS = ROOT / "docs" / "simd"
INV_TSV = Path(os.environ.get("W2M_INVENTORY_TSV", str(DOCS / "inventory.tsv")))
INV_MD = Path(os.environ.get("W2M_INVENTORY_MD", str(DOCS / "inventory.md")))

HOLES = {0x9A, 0xA2, 0xA5, 0xA6, 0xAF, 0xB0, 0xB2, 0xB3, 0xB4, 0xBB,
         0xC2, 0xC5, 0xC6, 0xCF, 0xD0, 0xD2, 0xD3, 0xD4, 0xE2, 0xEE}
LANE_WIDTH = {"i8x16": 16, "i16x8": 8, "i32x4": 4, "i64x2": 2,
              "f32x4": 4, "f64x2": 2}
GROUP_LABELS = {
    "mem-load", "mem-load-lane", "mem-store", "mem-store-lane", "const", "lane",
    "bitwise", "bool", "int-cmp", "float-cmp", "int-arith", "int-sat",
    "int-minmax", "int-avgr", "int-absneg", "int-popcnt", "int-q15", "int-dot",
    "narrow", "extend", "extmul", "extadd", "shift", "float-arith",
    "float-sqrt", "float-rounding", "float-minmax", "float-absneg", "conversion",
}
EXPECTED_TOTAL = 236
STATUS_COLUMNS = ["decode", "verify", "ssa", "scalar", "native"]


S1_EXPECTED_MNEMONICS = {"v128.const", "v128.xor", "i32x4.extract_lane"}
S2_EXPECTED_MNEMONICS = S1_EXPECTED_MNEMONICS | {
    "i8x16.splat", "i16x8.splat", "i32x4.splat", "i64x2.splat",
    "i8x16.extract_lane_s", "i8x16.extract_lane_u", "i16x8.extract_lane_s", "i16x8.extract_lane_u",
    "i32x4.extract_lane", "i64x2.extract_lane",
    "i8x16.replace_lane", "i16x8.replace_lane", "i32x4.replace_lane", "i64x2.replace_lane",
    "i8x16.bitmask", "i16x8.bitmask", "i32x4.bitmask", "i64x2.bitmask",
    "v128.any_true", "i8x16.all_true", "i16x8.all_true", "i32x4.all_true", "i64x2.all_true",
}
S3A_EXPECTED_MNEMONICS = {"v128.load", "v128.store"}
S3B_EXPECTED_MNEMONICS = {
    "v128.load8x8_s", "v128.load8x8_u", "v128.load16x4_s", "v128.load16x4_u",
    "v128.load32x2_s", "v128.load32x2_u", "v128.load8_splat", "v128.load16_splat",
    "v128.load32_splat", "v128.load64_splat", "v128.load32_zero", "v128.load64_zero",
    "v128.load8_lane", "v128.load16_lane", "v128.load32_lane", "v128.load64_lane",
    "v128.store8_lane", "v128.store16_lane", "v128.store32_lane", "v128.store64_lane",
}
S3_EXPECTED_MNEMONICS = S2_EXPECTED_MNEMONICS | S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS
S4A_EXPECTED_MNEMONICS = {
    "i8x16.shuffle", "i8x16.swizzle", "v128.not", "v128.and", "v128.andnot",
    "v128.or", "v128.bitselect",
}
S4B_EXPECTED_MNEMONICS = {
    "i8x16.abs", "i8x16.neg", "i8x16.popcnt",
    "i8x16.shl", "i8x16.shr_s", "i8x16.shr_u",
    "i8x16.add", "i8x16.add_sat_s", "i8x16.add_sat_u",
    "i8x16.sub", "i8x16.sub_sat_s", "i8x16.sub_sat_u",
    "i8x16.min_s", "i8x16.min_u", "i8x16.max_s", "i8x16.max_u",
    "i8x16.avgr_u",
}
S4C_EXPECTED_MNEMONICS = {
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
S4D_EXPECTED_MNEMONICS = {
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
S4E_EXPECTED_MNEMONICS = {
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
S5B_EXPECTED_MNEMONICS = {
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
S5A_EXPECTED_MNEMONICS = {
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
S4F_EXPECTED_MNEMONICS = {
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
S4_EXPECTED_MNEMONICS = S3_EXPECTED_MNEMONICS | S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS
S5_EXPECTED = {m: {"decode": ("S5" if m in (S5A_EXPECTED_MNEMONICS | S5B_EXPECTED_MNEMONICS) else ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")))), "verify": ("S5" if m in (S5A_EXPECTED_MNEMONICS | S5B_EXPECTED_MNEMONICS) else ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")))), "ssa": ("S5" if m in (S5A_EXPECTED_MNEMONICS | S5B_EXPECTED_MNEMONICS) else ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")))), "scalar": "未実装", "native": ("S5" if m in (S5A_EXPECTED_MNEMONICS | S5B_EXPECTED_MNEMONICS) else ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"))))} for m in (S5A_EXPECTED_MNEMONICS | S5B_EXPECTED_MNEMONICS | S4_EXPECTED_MNEMONICS)}
S4_EXPECTED = {m: {"decode": ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"))), "verify": ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"))), "ssa": ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"))), "scalar": "未実装", "native": ("S4" if m in (S4A_EXPECTED_MNEMONICS | S4B_EXPECTED_MNEMONICS | S4C_EXPECTED_MNEMONICS | S4D_EXPECTED_MNEMONICS | S4E_EXPECTED_MNEMONICS | S4F_EXPECTED_MNEMONICS) else ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")))} for m in S4_EXPECTED_MNEMONICS}
S3_EXPECTED = {m: {"decode": ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")), "verify": ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")), "ssa": ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")), "scalar": "未実装", "native": ("S3" if m in (S3A_EXPECTED_MNEMONICS | S3B_EXPECTED_MNEMONICS) else ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"))} for m in S3_EXPECTED_MNEMONICS}
S2_EXPECTED = {m: {"decode": ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"), "verify": ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"), "ssa": ("S1" if m in S1_EXPECTED_MNEMONICS else "S2"), "scalar": "未実装", "native": ("S1" if m in S1_EXPECTED_MNEMONICS else "S2")} for m in S2_EXPECTED_MNEMONICS}
S1_EXPECTED = {m: {"decode": "S1", "verify": "S1", "ssa": "S1", "scalar": "未実装", "native": "S1"} for m in S1_EXPECTED_MNEMONICS}

def fail(msg: str) -> None:
    print(f"FAIL: {msg}")
    raise SystemExit(1)


def read_tsv(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f, delimiter="\t"))


def leb128(n: int) -> list[int]:
    out = []
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return out


def main() -> int:
    errors: list[str] = []
    rows = read_tsv(INV_TSV)
    upstream = read_tsv(HERE / "upstream_simd_opcodes.tsv")
    tests = {r["mnemonic"]: r for r in read_tsv(HERE / "upstream_simd_tests.tsv")}
    api = {r["mnemonic"]: r for r in read_tsv(HERE / "moonbit_api.tsv")}
    manifest = read_tsv(HERE / "spec_test_manifest.tsv")
    manifest_files = {r["file"] for r in manifest}

    if len(rows) != EXPECTED_TOTAL:
        fail(f"expected {EXPECTED_TOTAL} rows, got {len(rows)}")
    names = [r["mnemonic"] for r in rows]
    subs = [int(r["subopcode_dec"]) for r in rows]
    if len(set(names)) != len(names):
        fail("duplicate mnemonic")
    if len(set(subs)) != len(subs):
        fail("duplicate subopcode")
    if sorted(subs) != [n for n in range(256) if n not in HOLES]:
        fail("subopcode set does not match 0x00..0xFF minus the 20 holes")
    if {n for n in range(256) if n not in subs} != HOLES:
        fail("hole set mismatch")

    upstream_set = {(int(r["subop_dec"]), r["mnemonic"], r["immediates"])
                    for r in upstream}
    row_set = {(int(r["subopcode_dec"]), r["mnemonic"], r["immediates"])
               for r in rows}
    missing = upstream_set - row_set
    extra = row_set - upstream_set
    if missing:
        fail(f"missing from inventory: {sorted(missing)[:5]}")
    if extra:
        fail(f"extra in inventory: {sorted(extra)[:5]}")

    group_counts: dict[str, int] = {}
    memory_ops = 0
    one_byte = two_byte = 0
    for r in rows:
        sub = int(r["subopcode_dec"])
        if r["subopcode_hex"] != f"0x{sub:02x}":
            fail(f"{r['mnemonic']}: bad hex")
        want_leb = " ".join(f"0x{b:02x}" for b in leb128(sub))
        if r["leb128_bytes"] != want_leb:
            fail(f"{r['mnemonic']}: bad LEB128 {r['leb128_bytes']} != {want_leb}")
        if sub < 0x80:
            one_byte += 1
        else:
            two_byte += 1

        for col in STATUS_COLUMNS:
            s5 = S5_EXPECTED.get(r['mnemonic'])
            expected = s5[col] if s5 else "未実装"
            if r[col] != expected:
                fail(f"{r['mnemonic']}: {col} must be {expected}, got {r[col]}")
        if r["mnemonic"] in S1_EXPECTED_MNEMONICS:
            if "E41" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S1 test_id must reference E41, got {r['test_id']}")
        elif r["mnemonic"] in S2_EXPECTED_MNEMONICS:
            if "E43" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S2 test_id must reference E43, got {r['test_id']}")
        elif r["mnemonic"] in S3A_EXPECTED_MNEMONICS:
            if "E48" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S3a test_id must reference E48, got {r['test_id']}")
        elif r["mnemonic"] in S3B_EXPECTED_MNEMONICS:
            if "E49" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S3b test_id must reference E49, got {r['test_id']}")
        elif r["mnemonic"] in S4A_EXPECTED_MNEMONICS:
            if "E51" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S4a test_id must reference E51, got {r['test_id']}")
        elif r["mnemonic"] in S4B_EXPECTED_MNEMONICS:
            if "E52" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S4b test_id must reference E52, got {r['test_id']}")
        elif r["mnemonic"] in S4C_EXPECTED_MNEMONICS:
            if "E53" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S4c test_id must reference E53, got {r['test_id']}")
        elif r["mnemonic"] in S4D_EXPECTED_MNEMONICS:
            if "E54" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S4d test_id must reference E54, got {r['test_id']}")
        elif r["mnemonic"] in S4E_EXPECTED_MNEMONICS:
            if "E55" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S4e test_id must reference E55, got {r['test_id']}")
        elif r["mnemonic"] in S4F_EXPECTED_MNEMONICS:
            if "E56" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S4f test_id must reference E56, got {r['test_id']}")
        elif r["mnemonic"] in S5A_EXPECTED_MNEMONICS:
            if "E57" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S5a test_id must reference E57, got {r['test_id']}")
        elif r["mnemonic"] in S5B_EXPECTED_MNEMONICS:
            if "E58" not in r["test_id"]:
                fail(f"{r['mnemonic']}: S5b test_id must reference E58, got {r['test_id']}")
        elif "(未作成)" not in r["test_id"]:
            fail(f"{r['mnemonic']}: test_id must be marked 未作成")
        if not r["moonbit_api"]:
            fail(f"{r['mnemonic']}: empty moonbit_api")
        if r["group"] not in GROUP_LABELS:
            fail(f"{r['mnemonic']}: unknown group {r['group']}")
        group_counts[r["group"]] = group_counts.get(r["group"], 0) + 1

        if (r["memory"] != "なし") != (r["trap"] != "なし"):
            fail(f"{r['mnemonic']}: memory/trap inconsistency")
        if r["memory"] != "なし":
            memory_ops += 1
            if not r["mem_bytes"] or not r["align_max"]:
                fail(f"{r['mnemonic']}: missing mem_bytes/align_max")
            mb, am = int(r["mem_bytes"]), int(r["align_max"])
            if mb < 1 or mb & (mb - 1):
                fail(f"{r['mnemonic']}: mem_bytes must be a power of two")
            if am != mb.bit_length() - 1:
                fail(f"{r['mnemonic']}: align_max != log2(mem_bytes)")

        kind = r["immediate_kind"]
        if kind == "none":
            pass
        elif kind == "memarg":
            if r["immediates"] != "m:memarg":
                fail(f"{r['mnemonic']}: memarg immediate mismatch")
        elif kind == "bytes16":
            if r["immediates"] != "i:ImmByte[16]":
                fail(f"{r['mnemonic']}: v128.const immediate mismatch")
        elif kind == "shuffle16":
            if r["immediates"] != "s:ImmLaneIdx32[16]":
                fail(f"{r['mnemonic']}: shuffle immediate mismatch")
        elif kind.startswith("lane") or kind.startswith("memarg_lane"):
            m = re.fullmatch(r"(?:memarg_)?lane(\d+)", kind)
            if not m:
                fail(f"{r['mnemonic']}: bad immediate_kind {kind}")
            width = int(m.group(1))
            if kind.startswith("memarg_lane") and r["memory"] == "なし":
                fail(f"{r['mnemonic']}: lane memarg without memory effect")
            if kind.startswith("memarg_lane"):
                # The immediate is a v128 lane index: 128 / (mem_bytes*8) lanes.
                if width != 128 // (int(r["mem_bytes"]) * 8):
                    fail(f"{r['mnemonic']}: lane count {width} != 128/(mem_bytes*8)")
            else:
                shape = r["mnemonic"].split(".")[0]
                if width != LANE_WIDTH[shape]:
                    fail(f"{r['mnemonic']}: lane width {width} != {LANE_WIDTH[shape]}")
        else:
            fail(f"{r['mnemonic']}: unknown immediate_kind {kind}")

        if r["mnemonic"] not in tests:
            fail(f"{r['mnemonic']}: missing spec test mapping")
        if r["mnemonic"] not in api:
            fail(f"{r['mnemonic']}: missing MoonBit API mapping")
        t = tests[r["mnemonic"]]
        files = t["files"].split(";") if t["files"] else []
        if int(r["spec_test_count"]) != int(t["file_count"]) or len(files) != int(t["file_count"]):
            fail(f"{r['mnemonic']}: spec test count mismatch")
        unknown = set(files) - manifest_files
        if unknown:
            fail(f"{r['mnemonic']}: unknown spec test files {sorted(unknown)[:3]}")

    if sum(group_counts.values()) != EXPECTED_TOTAL:
        fail("group counts do not sum to 236")

    # ---- Markdown vs TSV ----
    md = INV_MD.read_text(encoding="utf-8")
    md_rows = []
    for line in md.splitlines():
        if re.match(r"^\| \d+ \| `", line):
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) != 16:
                fail(f"markdown row has {len(cells)} cells: {line[:60]}")
            md_rows.append(cells)
    if len(md_rows) != EXPECTED_TOTAL:
        fail(f"markdown has {len(md_rows)} instruction rows, expected {EXPECTED_TOTAL}")
    for r, cells in zip(rows, md_rows):
        sub = int(r["subopcode_dec"])
        want_sub = (f"0x{sub:02x} ({r['leb128_bytes']})" if sub >= 0x80
                    else f"0x{sub:02x}")
        checks = [
            (cells[0], r["no"]),
            (cells[1].strip("`"), r["mnemonic"]),
            (cells[2], want_sub),
            (cells[3], r["immediates_ja"]),
            (cells[4], r["inputs"]),
            (cells[5], r["outputs"]),
            (cells[6], r["memory"]),
            (cells[7], r["trap"]),
            (cells[8], r["decode"]),
            (cells[9], r["verify"]),
            (cells[10], r["ssa"]),
            (cells[11], r["scalar"]),
            (cells[12], r["native"]),
            (cells[13], r["test_id"]),
            (cells[15], r["spec_test_count"]),
        ]
        for got, want in checks:
            if got != want:
                fail(f"markdown drift for {r['mnemonic']}: {got!r} != {want!r}")

    # ---- summary ----
    print("S0 SIMD inventory check")
    print(f"  total commands          : {len(rows)}")
    print(f"  duplicate mnemonics     : 0")
    print(f"  duplicate subopcodes    : 0")
    print(f"  missing vs upstream     : 0")
    print(f"  extra vs upstream       : 0")
    print(f"  unused subopcode holes  : {len(HOLES)}")
    print(f"  LEB128 1-byte / 2-byte  : {one_byte} / {two_byte}")
    print(f"  memory-effect commands  : {memory_ops}")
    impl = sum(1 for r in rows if r["mnemonic"] in S5_EXPECTED)
    print(f"  status columns          : {impl} implemented (S1-S5) / {len(rows) - impl} 未実装")
    print(f"  spec tests              : {len(manifest)} files, "
          f"{sum(int(m['assert_return']) for m in manifest)} assert_return / "
          f"{sum(int(m['assert_trap']) for m in manifest)} assert_trap")
    print(f"  markdown rows           : {len(md_rows)} (row-for-row match)")
    print("  groups                  : " + ", ".join(
        f"{k}={group_counts[k]}" for k in sorted(group_counts)))
    print("RESULT: PASS (total=236, duplicates=0, missing=0, extra=0)")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except SystemExit:
        raise
    except Exception as exc:  # noqa: BLE001
        print(f"FAIL: unexpected error: {exc}")
        raise SystemExit(1)
