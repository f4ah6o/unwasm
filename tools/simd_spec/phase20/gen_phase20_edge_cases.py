#!/usr/bin/env python3
"""Generate Phase 20 SIMD edge-case differential fixtures.

Every generated `.wast` is a self-contained module whose exported functions
return scalar bit patterns (i32/i64) or f32/f64 for NaN-result checks.  The
expected values are produced by executing the same module on Node/V8 (the
reference engine); traps are recorded from V8 as `assert_trap`.

Focus areas:
  * partial lane demand (each lane extracted separately) across typed F32/F64
    codegen, cross-representation chains, comparisons, shuffle, bitselect
  * NaN allowed-result sets (nan:arithmetic) vs bit-preserving ops
    (abs/neg/pmin/pmax/reinterpret) which are compared bit-exactly
  * signed zero, infinity, subnormal, rounding, saturating conversions
  * i64x2 / i8x16 / i16x8 / i32x4 edge values and comparison masks
  * memory semantics: 16-byte v128.load bounds check under single-lane demand,
    unused-lane OOB, select/if evaluation, trap ordering, memory.grow

Usage: python3 tools/simd_spec/phase20/gen_phase20_edge_cases.py
Requires: wat2wasm, node (with Wasm SIMD).
"""
from __future__ import annotations

import json
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent


def f32bits(x: float) -> int:
    return struct.unpack("<I", struct.pack("<f", x))[0]


def f64bits(x: float) -> int:
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def h32(v: int) -> str:
    return "0x%08x" % (v & 0xFFFFFFFF)


def h64(v: int) -> str:
    return "0x%016x" % (v & 0xFFFFFFFFFFFFFFFF)


def v128_i32(bits) -> str:
    return "(v128.const i32x4 " + " ".join(h32(b) for b in bits) + ")"


def v128_i64(bits) -> str:
    return "(v128.const i64x2 " + " ".join(h64(b) for b in bits) + ")"


def v128_i16(lanes) -> str:
    return "(v128.const i16x8 " + " ".join("0x%04x" % (v & 0xFFFF) for v in lanes) + ")"


def v128_i8(lanes) -> str:
    return "(v128.const i8x16 " + " ".join("0x%02x" % (v & 0xFF) for v in lanes) + ")"


class Suite:
    def __init__(self, name: str):
        self.name = name
        self.cases = []  # (funcname, retbits, expr, lane, nanmode)

    def add(self, funcname: str, retbits: str, expr: str, lane: int, nanmode: str | None = None):
        assert retbits in ("i32", "i64", "i32s", "i64s")
        assert nanmode in (None, "arith")
        self.cases.append((funcname, retbits, expr, lane, nanmode))


def base_type(retbits: str) -> str:
    return retbits[:-1] if retbits.endswith("s") else retbits


def extract_expr(retbits: str, expr: str, lane: int) -> str:
    if retbits.endswith("s"):
        return expr
    if retbits == "i32":
        return "(i32x4.extract_lane %d %s)" % (lane, expr)
    return "(i64x2.extract_lane %d %s)" % (lane, expr)


def float_extract(retbits: str, expr: str, lane: int) -> str:
    if retbits == "i32":
        return "(f32x4.extract_lane %d %s)" % (lane, expr)
    return "(f64x2.extract_lane %d %s)" % (lane, expr)


def module_text(funcs: list[str], extra: str = "") -> str:
    return "(module\n" + extra + "\n".join(funcs) + "\n)\n"


def oracle(wasm: Path, actions: list[dict]) -> list[dict]:
    script = r"""
const fs = require('fs');
const [wasmPath, actionsPath] = process.argv.slice(2);
const actions = JSON.parse(fs.readFileSync(actionsPath, 'utf8'));
const inst = new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(wasmPath)));
const out = [];
for (const a of actions) {
  try {
    const r = inst.exports[a.name](...a.args);
    out.push({ ok: true, v: typeof r === 'bigint' ? r.toString() : r });
  } catch (e) {
    out.push({ ok: false, e: String(e) });
  }
}
process.stdout.write(JSON.stringify(out));
"""
    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)
        (tdp / "oracle.js").write_text(script)
        (tdp / "actions.json").write_text(json.dumps(actions))
        r = subprocess.run(
            ["node", str(tdp / "oracle.js"), str(wasm), str(tdp / "actions.json")],
            capture_output=True, text=True, check=True,
        )
        return json.loads(r.stdout)


def build_wasm(wat: str, out_wasm: Path):
    with tempfile.TemporaryDirectory() as td:
        w = Path(td) / "m.wat"
        w.write_text(wat)
        r = subprocess.run(["wat2wasm", str(w), "-o", str(out_wasm)],
                           capture_output=True, text=True)
        if r.returncode != 0:
            lines = (r.stderr + r.stdout).splitlines()
            print("\n".join(lines[:12]), file=sys.stderr)
            raise RuntimeError("wat2wasm failed")


def emit_suite(suite: Suite) -> Path:
    # Probe module: every case returns its raw integer bit pattern.
    probe_funcs = []
    for (name, retbits, expr, lane, _nan) in suite.cases:
        probe_funcs.append(
            "(func (export \"%s\") (result %s) %s)"
            % (name, base_type(retbits), extract_expr(retbits, expr, lane))
        )
    probe_wat = module_text(probe_funcs)
    with tempfile.TemporaryDirectory() as td:
        probe_wasm = Path(td) / "probe.wasm"
        build_wasm(probe_wat, probe_wasm)
        results = oracle(probe_wasm, [{"name": c[0], "args": []} for c in suite.cases])

    final_funcs = []
    asserts = []
    n_nan = 0
    for (name, retbits, expr, lane, nanmode), res in zip(suite.cases, results):
        if not res["ok"]:
            final_funcs.append(
                "(func (export \"%s\") (result %s) %s)"
                % (name, base_type(retbits), extract_expr(retbits, expr, lane))
            )
            asserts.append('(assert_trap (invoke "%s") "trap")' % name)
            continue
        bits = int(res["v"]) & (0xFFFFFFFF if base_type(retbits) == "i32" else 0xFFFFFFFFFFFFFFFF)
        if base_type(retbits) == "i32":
            is_nan = (bits & 0x7F800000) == 0x7F800000 and (bits & 0x007FFFFF) != 0
        else:
            is_nan = (bits & 0x7FF0000000000000) == 0x7FF0000000000000 and (bits & 0x000FFFFFFFFFFFFF) != 0
        if nanmode == "arith" and is_nan:
            n_nan += 1
            rt = "f32" if base_type(retbits) == "i32" else "f64"
            final_funcs.append(
                "(func (export \"%s\") (result %s) %s)"
                % (name, rt, float_extract(retbits, expr, lane))
            )
            asserts.append('(assert_return (invoke "%s") (%s.const nan:arithmetic))' % (name, rt))
        else:
            final_funcs.append(
                "(func (export \"%s\") (result %s) %s)"
                % (name, base_type(retbits), extract_expr(retbits, expr, lane))
            )
            if base_type(retbits) == "i32":
                asserts.append('(assert_return (invoke "%s") (i32.const %s))' % (name, h32(bits)))
            else:
                asserts.append('(assert_return (invoke "%s") (i64.const %s))' % (name, h64(bits)))
    out = HERE / (suite.name + ".wast")
    out.write_text(module_text(final_funcs) + "\n" + "\n".join(asserts) + "\n")
    print("%s: %d cases (%d NaN as nan:arithmetic)" % (out.name, len(suite.cases), n_nan))
    return out


# ============================================================================
# f32x4 / f64x2 arithmetic, NaN, signed zero, subnormal, infinity, rounding
# ============================================================================

F32_NORMAL_A = [f32bits(1.5), f32bits(-2.25), f32bits(3.0), f32bits(0.1)]
F32_NORMAL_B = [f32bits(2.0), f32bits(4.5), f32bits(-1.0), f32bits(0.2)]
F32_ZEROS = [0x00000000, 0x80000000, 0x00000000, 0x80000000]
F32_ZEROS2 = [0x80000000, 0x00000000, 0x00000000, 0x80000000]
F32_INFS = [0x7F800000, 0xFF800000, 0x7F800000, f32bits(1.0)]
F32_INFS2 = [f32bits(1.0), f32bits(2.0), 0xFF800000, 0x7F800000]
F32_SUBN = [0x00000001, 0x00000001, 0x00800000, 0x007FFFFF]
F32_SUBN2 = [0x00800000, 0x00000001, f32bits(1.0), 0x00000002]
F32_MAXS = [0x7F7FFFFF, 0xFF7FFFFF, 0x00800000, 0x80800000]
F32_HALVES = [f32bits(0.5), f32bits(-0.5), f32bits(1.5), f32bits(2.5)]
F32_HALVES2 = [f32bits(-2.5), f32bits(3.5), f32bits(-1.5), f32bits(0.49999997)]
F32_TINY = [0x00000001, 0x80000001, 0x007FFFFF, 0x807FFFFF]
F32_NANS = [0x7FA00001, 0xFFA00001, 0x7FC00000, 0xFFC00005]
F32_NANS2 = [f32bits(1.0), f32bits(0.5), 0x7F800000, 0x80000000]
F32_SMALL = [0x00000001, 0x00000001, 0x00800000, 0x3F800000]
F32_HALF = [f32bits(0.5), f32bits(0.5), f32bits(0.5), f32bits(0.5)]

F32_BIN_PAIRS = [
    ("normal", F32_NORMAL_A, F32_NORMAL_B),
    ("zeros", F32_ZEROS, F32_ZEROS2),
    ("inf", F32_INFS, F32_INFS2),
    ("subn", F32_SUBN, F32_SUBN2),
    ("maxs", F32_MAXS, F32_MAXS),
    ("nan", F32_NANS, F32_NANS2),
    ("divzero", F32_NORMAL_A, F32_ZEROS),
    ("smallhalf", F32_SMALL, F32_HALF),
]
F32_UN_PAIRS = [
    ("normal", F32_NORMAL_A),
    ("zeros", F32_ZEROS),
    ("zeros2", F32_ZEROS2),
    ("inf", F32_INFS),
    ("subn", F32_SUBN),
    ("maxs", F32_MAXS),
    ("half", F32_HALVES),
    ("half2", F32_HALVES2),
    ("tiny", F32_TINY),
    ("nan", F32_NANS),
]
F32_BIN_NAN = {"add", "sub", "mul", "div", "min", "max"}
F32_UN_NAN = {"sqrt", "ceil", "floor", "trunc", "nearest"}


def gen_f32() -> Suite:
    s = Suite("phase20_f32")
    for op in ["add", "sub", "mul", "div", "min", "max", "pmin", "pmax"]:
        nan = "arith" if op in F32_BIN_NAN else None
        for tag, a, b in F32_BIN_PAIRS:
            expr = "(f32x4.%s %s %s)" % (op, v128_i32(a), v128_i32(b))
            for lane in range(4):
                s.add("f32_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane, nan)
    for op in ["sqrt", "abs", "neg", "ceil", "floor", "trunc", "nearest"]:
        nan = "arith" if op in F32_UN_NAN else None
        for tag, a in F32_UN_PAIRS:
            expr = "(f32x4.%s %s)" % (op, v128_i32(a))
            for lane in range(4):
                s.add("f32_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane, nan)
    # scalar splat / replace_lane under single-lane demand
    for tag, bits in [("snan", 0x7FA00001), ("negzero", 0x80000000), ("subn", 0x00000001)]:
        expr = "(f32x4.splat (f32.reinterpret_i32 (i32.const %s)))" % h32(bits)
        for lane in range(4):
            s.add("f32_splat_%s_l%d" % (tag, lane), "i32", expr, lane)
    base = v128_i32(F32_NORMAL_A)
    for lane_imm in range(4):
        for repl, tag in [(0x7FA00001, "snan"), (0x80000000, "negzero")]:
            expr = "(f32x4.replace_lane %d %s (f32.reinterpret_i32 (i32.const %s)))" % (lane_imm, base, h32(repl))
            for lane in range(4):
                s.add("f32_replace_%d_%s_l%d" % (lane_imm, tag, lane), "i32", expr, lane)
    # comparisons: extract as 32-bit words and as 64-bit lane pairs (packed mask)
    for op in ["eq", "ne", "lt", "gt", "le", "ge"]:
        for tag, a, b in [("normal", F32_NORMAL_A, F32_NORMAL_B), ("zeros", F32_ZEROS, F32_ZEROS2),
                          ("inf", F32_INFS, F32_INFS2), ("nan", F32_NANS, F32_NANS2),
                          ("subn", F32_SUBN, F32_SUBN2)]:
            expr = "(f32x4.%s %s %s)" % (op, v128_i32(a), v128_i32(b))
            for lane in range(4):
                s.add("f32_cmp_%s_%s_w%d" % (op, tag, lane), "i32", expr, lane)
            for lane in range(2):
                s.add("f32_cmp_%s_%s_q%d" % (op, tag, lane), "i64", expr, lane)
    return s


F64_NORMAL_A = [f64bits(1.5), f64bits(-2.25)]
F64_NORMAL_B = [f64bits(2.0), f64bits(4.5)]
F64_ZEROS = [0x0000000000000000, 0x8000000000000000]
F64_ZEROS2 = [0x8000000000000000, 0x0000000000000000]
F64_INFS = [0x7FF0000000000000, 0xFFF0000000000000]
F64_INFS2 = [f64bits(1.0), 0x7FF0000000000000]
F64_SUBN = [0x0000000000000001, 0x000FFFFFFFFFFFFF]
F64_SUBN2 = [0x0010000000000000, 0x0000000000000001]
F64_MAXS = [0x7FEFFFFFFFFFFFFF, 0xFFEFFFFFFFFFFFFF]
F64_NANS = [0x7FF4000000000001, 0xFFF8000000000005]
F64_NANS2 = [f64bits(1.0), 0x7FF0000000000000]
F64_HALVES = [f64bits(0.5), f64bits(-0.5)]
F64_HALVES2 = [f64bits(1.5), f64bits(-2.5)]
F64_HALVES3 = [f64bits(2.5), f64bits(3.5)]
F64_TINY = [0x0000000000000001, 0x8000000000000001]
F64_SMALL = [0x0000000000000001, 0x0010000000000000]
F64_HALF = [f64bits(0.5), f64bits(0.5)]

F64_BIN_PAIRS = [
    ("normal", F64_NORMAL_A, F64_NORMAL_B),
    ("zeros", F64_ZEROS, F64_ZEROS2),
    ("inf", F64_INFS, F64_INFS2),
    ("subn", F64_SUBN, F64_SUBN2),
    ("maxs", F64_MAXS, F64_MAXS),
    ("nan", F64_NANS, F64_NANS2),
    ("divzero", F64_NORMAL_A, F64_ZEROS),
    ("smallhalf", F64_SMALL, F64_HALF),
]
F64_UN_PAIRS = [
    ("normal", F64_NORMAL_A),
    ("zeros", F64_ZEROS),
    ("zeros2", F64_ZEROS2),
    ("inf", F64_INFS),
    ("subn", F64_SUBN),
    ("maxs", F64_MAXS),
    ("half", F64_HALVES),
    ("half2", F64_HALVES2),
    ("half3", F64_HALVES3),
    ("tiny", F64_TINY),
    ("nan", F64_NANS),
]
F64_BIN_NAN = {"add", "sub", "mul", "div", "min", "max"}
F64_UN_NAN = {"sqrt", "ceil", "floor", "trunc", "nearest"}


def gen_f64() -> Suite:
    s = Suite("phase20_f64")
    for op in ["add", "sub", "mul", "div", "min", "max", "pmin", "pmax"]:
        nan = "arith" if op in F64_BIN_NAN else None
        for tag, a, b in F64_BIN_PAIRS:
            expr = "(f64x2.%s %s %s)" % (op, v128_i64(a), v128_i64(b))
            for lane in range(2):
                s.add("f64_%s_%s_l%d" % (op, tag, lane), "i64", expr, lane, nan)
    for op in ["sqrt", "abs", "neg", "ceil", "floor", "trunc", "nearest"]:
        nan = "arith" if op in F64_UN_NAN else None
        for tag, a in F64_UN_PAIRS:
            expr = "(f64x2.%s %s)" % (op, v128_i64(a))
            for lane in range(2):
                s.add("f64_%s_%s_l%d" % (op, tag, lane), "i64", expr, lane, nan)
    for tag, bits in [("snan", 0x7FF4000000000001), ("negzero", 0x8000000000000000), ("subn", 1)]:
        expr = "(f64x2.splat (f64.reinterpret_i64 (i64.const %s)))" % h64(bits)
        for lane in range(2):
            s.add("f64_splat_%s_l%d" % (tag, lane), "i64", expr, lane)
    base = v128_i64(F64_NORMAL_A)
    for lane_imm in range(2):
        for repl, tag in [(0x7FF4000000000001, "snan"), (0x8000000000000000, "negzero")]:
            expr = "(f64x2.replace_lane %d %s (f64.reinterpret_i64 (i64.const %s)))" % (lane_imm, base, h64(repl))
            for lane in range(2):
                s.add("f64_replace_%d_%s_l%d" % (lane_imm, tag, lane), "i64", expr, lane)
    for op in ["eq", "ne", "lt", "gt", "le", "ge"]:
        for tag, a, b in [("normal", F64_NORMAL_A, F64_NORMAL_B), ("zeros", F64_ZEROS, F64_ZEROS2),
                          ("inf", F64_INFS, F64_INFS2), ("nan", F64_NANS, F64_NANS2),
                          ("subn", F64_SUBN, F64_SUBN2)]:
            expr = "(f64x2.%s %s %s)" % (op, v128_i64(a), v128_i64(b))
            for lane in range(2):
                s.add("f64_cmp_%s_%s_q%d" % (op, tag, lane), "i64", expr, lane)
            for lane in range(4):
                s.add("f64_cmp_%s_%s_w%d" % (op, tag, lane), "i32", expr, lane)
    return s


# ============================================================================
# conversions
# ============================================================================

def gen_conv() -> Suite:
    s = Suite("phase20_conv")
    f32_sets = [
        ("nan", F32_NANS),
        ("inf", [0x7F800000, 0xFF800000, f32bits(2147483648.0), f32bits(-2147483648.0)]),
        ("edge", [f32bits(2147483520.0), f32bits(-2147483904.0), f32bits(4294967040.0), f32bits(4294967296.0)]),
        ("frac", [f32bits(0.5), f32bits(-0.5), f32bits(-0.99999994), f32bits(0.99999994)]),
        ("small", [0x00000001, 0x80000001, f32bits(1.0), f32bits(-1.0)]),
        ("big", [f32bits(4294967296.0), f32bits(-1.0), f32bits(2147483647.0), f32bits(-2147483648.0)]),
    ]
    for op in ["trunc_sat_f32x4_s", "trunc_sat_f32x4_u"]:
        for tag, a in f32_sets:
            expr = "(i32x4.%s %s)" % (op, v128_i32(a))
            for lane in range(4):
                s.add("conv_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane)
    f64_sets = [
        ("nan", F64_NANS),
        ("inf", [0x7FF0000000000000, 0xFFF0000000000000]),
        ("edge", [f64bits(2147483648.0), f64bits(-2147483649.0)]),
        ("edge2", [f64bits(2147483647.9), f64bits(-2147483648.9)]),
        ("big", [f64bits(4294967296.0), f64bits(-1.0)]),
        ("big2", [f64bits(4294967295.0), f64bits(-0.9)]),
        ("small", [0x0000000000000001, 0x8000000000000001]),
    ]
    for op in ["trunc_sat_f64x2_s_zero", "trunc_sat_f64x2_u_zero"]:
        for tag, a in f64_sets:
            expr = "(i32x4.%s %s)" % (op, v128_i64(a))
            for lane in range(4):
                s.add("conv_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane)
    int_sets = [
        ("edge", [0, 1, 0xFFFFFFFF, 0x7FFFFFFF]),
        ("edge2", [0x80000000, 0x80000001, 0xFFFFFFFE, 0x7FFFFFFE]),
    ]
    for op in ["convert_i32x4_s", "convert_i32x4_u"]:
        for tag, a in int_sets:
            expr = "(f32x4.%s %s)" % (op, v128_i32(a))
            for lane in range(4):
                s.add("conv_f32_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane)
    for op in ["convert_low_i32x4_s", "convert_low_i32x4_u"]:
        for tag, a in int_sets:
            expr = "(f64x2.%s %s)" % (op, v128_i32(a))
            for lane in range(2):
                s.add("conv_f64_%s_%s_l%d" % (op, tag, lane), "i64", expr, lane)
    for tag, a in [("normal", F32_NORMAL_A), ("zeros", F32_ZEROS), ("subn", F32_SUBN),
                   ("inf", F32_INFS), ("nan", F32_NANS), ("maxs", F32_MAXS)]:
        expr = "(f64x2.promote_low_f32x4 %s)" % v128_i32(a)
        for lane in range(2):
            s.add("conv_promote_%s_l%d" % (tag, lane), "i64", expr, lane, "arith")
    for tag, a in [("normal", F64_NORMAL_A), ("zeros", F64_ZEROS), ("subn", F64_SUBN),
                   ("inf", F64_INFS), ("nan", F64_NANS), ("maxs", F64_MAXS)]:
        expr = "(f32x4.demote_f64x2_zero %s)" % v128_i64(a)
        for lane in range(4):
            s.add("conv_demote_%s_l%d" % (tag, lane), "i32", expr, lane, "arith")
    return s


# ============================================================================
# i32x4 / i64x2 / i16x8 / i8x16 integer ops and bitwise/boolean
# ============================================================================

def gen_i32() -> Suite:
    s = Suite("phase20_i32")
    A = [0x7FFFFFFF, 0xFFFFFFFF, 0, 0x80000000]
    B = [1, 0x7FFFFFFF, 0xFFFFFFFF, 0x80000000]
    C = [0x80000000, 0x0000FFFF, 0xFFFF0000, 0x40000000]
    for op in ["add", "sub", "mul", "min_s", "min_u", "max_s", "max_u"]:
        for tag, a, b in [("ab", A, B), ("ac", A, C), ("bc", B, C)]:
            expr = "(i32x4.%s %s %s)" % (op, v128_i32(a), v128_i32(b))
            for lane in range(4):
                s.add("i32_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane)
    for op in ["abs", "neg"]:
        for tag, a in [("a", A), ("c", C)]:
            expr = "(i32x4.%s %s)" % (op, v128_i32(a))
            for lane in range(4):
                s.add("i32_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane)
    for op in ["shl", "shr_s", "shr_u"]:
        for sh in [0, 1, 31, 32, 33, 255]:
            expr = "(i32x4.%s %s (i32.const %d))" % (op, v128_i32(A), sh)
            for lane in range(4):
                s.add("i32_%s_%d_l%d" % (op, sh, lane), "i32", expr, lane)
    for op in ["eq", "ne", "lt_s", "lt_u", "gt_s", "gt_u", "le_s", "le_u", "ge_s", "ge_u"]:
        for tag, a, b in [("ab", A, B), ("ac", A, C), ("bc", B, C)]:
            expr = "(i32x4.%s %s %s)" % (op, v128_i32(a), v128_i32(b))
            for lane in range(4):
                s.add("i32_cmp_%s_%s_l%d" % (op, tag, lane), "i32", expr, lane)
    # bitmask / all_true / any_true
    for tag, a in [("a", A), ("zero", [0, 0, 0, 0]), ("hi", [0x80000000, 0x80000000, 0x80000000, 0x80000000]),
                   ("mixed", [0, 0x80000000, 0x7FFFFFFF, 0xFFFFFFFF])]:
        s.add("i32_bitmask_%s" % tag, "i32s", "(i32x4.bitmask %s)" % v128_i32(a), 0)
        s.add("i32_all_true_%s" % tag, "i32s", "(i32x4.all_true %s)" % v128_i32(a), 0)
        s.add("i32_any_true_%s" % tag, "i32s", "(v128.any_true %s)" % v128_i32(a), 0)
    # dot_i16x8_s
    for tag, a, b in [
        ("minmin", [0x8000, 0x8000, 0x8000, 0x7FFF, 0x7FFF, 0x7FFF, 0xFFFF, 0x0001],
         [0x8000, 0x7FFF, 0x0001, 0x8000, 0x7FFF, 0xFFFF, 0xFFFF, 0x0001]),
        ("misc", [1, 2, 3, 4, -1, -2, -3, -4], [5, 6, 7, 8, 9, 10, 11, 12]),
    ]:
        expr = "(i32x4.dot_i16x8_s %s %s)" % (v128_i16(a), v128_i16(b))
        for lane in range(4):
            s.add("i32_dot_%s_l%d" % (tag, lane), "i32", expr, lane)
    # pairwise extadd + extend/extmul
    for op in ["extadd_pairwise_i16x8_s", "extadd_pairwise_i16x8_u"]:
        a = [0x8000, 0x8000, 0x7FFF, 0xFFFF, 0x0001, 0xFFFE, 0x8000, 0x7FFF]
        expr = "(i32x4.%s %s)" % (op, v128_i16(a))
        for lane in range(4):
            s.add("i32_%s_l%d" % (op, lane), "i32", expr, lane)
    i16a = [0x8000, 0x7FFF, 0xFFFF, 0x0001, 0x8000, 0x7FFF, 0xFFFF, 0x0001]
    i16b = [0x8000, 0x8000, 0x0002, 0xFFFF, 0x7FFF, 0x0001, 0x8000, 0x0003]
    for op in ["extend_low_i16x8_s", "extend_low_i16x8_u", "extend_high_i16x8_s", "extend_high_i16x8_u",
               "extmul_low_i16x8_s", "extmul_low_i16x8_u", "extmul_high_i16x8_s", "extmul_high_i16x8_u"]:
        if "extend" in op:
            expr = "(i32x4.%s %s)" % (op, v128_i16(i16a))
        else:
            expr = "(i32x4.%s %s %s)" % (op, v128_i16(i16a), v128_i16(i16b))
        for lane in range(4):
            s.add("i32_%s_l%d" % (op, lane), "i32", expr, lane)
    # narrow i32x4 -> i16x8
    for op in ["narrow_i32x4_s", "narrow_i32x4_u"]:
        expr = "(i16x8.%s %s %s)" % (op, v128_i32([0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0x00010000]),
                                     v128_i32([0x80000000, 0x7FFFFFFF, 0x0000FFFF, 0xFFFF0000]))
        for lane in range(4):
            s.add("i16_%s_w%d" % (op, lane), "i32", expr, lane)
    return s


def gen_i64() -> Suite:
    s = Suite("phase20_i64")
    A = [0x7FFFFFFFFFFFFFFF, 0x8000000000000000]
    B = [1, 0xFFFFFFFFFFFFFFFF]
    C = [0x8000000000000000, 0x00000000FFFFFFFF]
    for op in ["add", "sub", "mul"]:
        for tag, a, b in [("ab", A, B), ("ac", A, C), ("bc", B, C), ("aa", A, A)]:
            expr = "(i64x2.%s %s %s)" % (op, v128_i64(a), v128_i64(b))
            for lane in range(2):
                s.add("i64_%s_%s_l%d" % (op, tag, lane), "i64", expr, lane)
    for op in ["neg", "abs"]:
        for tag, a in [("a", A), ("c", C)]:
            expr = "(i64x2.%s %s)" % (op, v128_i64(a))
            for lane in range(2):
                s.add("i64_%s_%s_l%d" % (op, tag, lane), "i64", expr, lane)
    for op in ["shl", "shr_s", "shr_u"]:
        for sh in [0, 1, 31, 63, 64, 65, 127, 255]:
            expr = "(i64x2.%s %s (i32.const %d))" % (op, v128_i64([0x8000000000000001, 0xFFFFFFFFFFFFFFFF]), sh)
            for lane in range(2):
                s.add("i64_%s_%d_l%d" % (op, sh, lane), "i64", expr, lane)
    for op in ["eq", "ne", "lt_s", "gt_s", "le_s", "ge_s"]:
        for tag, a, b in [("ab", A, B), ("ac", A, C), ("bc", B, C), ("aa", A, A)]:
            expr = "(i64x2.%s %s %s)" % (op, v128_i64(a), v128_i64(b))
            for lane in range(2):
                s.add("i64_cmp_%s_%s_l%d" % (op, tag, lane), "i64", expr, lane)
            for w in range(4):
                s.add("i64_cmp_%s_%s_w%d" % (op, tag, w), "i32", expr, w)
    for tag, a in [("a", A), ("zero", [0, 0]), ("mixed", [0x8000000000000000, 0x7FFFFFFFFFFFFFFF]),
                   ("ones", [0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF])]:
        s.add("i64_bitmask_%s" % tag, "i32s", "(i64x2.bitmask %s)" % v128_i64(a), 0)
        s.add("i64_all_true_%s" % tag, "i32s", "(i64x2.all_true %s)" % v128_i64(a), 0)
        s.add("i64_any_true_%s" % tag, "i32s", "(v128.any_true %s)" % v128_i64(a), 0)
    for op in ["extend_low_i32x4_s", "extend_low_i32x4_u", "extend_high_i32x4_s", "extend_high_i32x4_u",
               "extmul_low_i32x4_s", "extmul_low_i32x4_u", "extmul_high_i32x4_s", "extmul_high_i32x4_u"]:
        a = [0x80000000, 0x7FFFFFFF, 0xFFFFFFFF, 0x00000001]
        b = [0xFFFFFFFF, 0x80000000, 0x00000002, 0x7FFFFFFF]
        if "extend" in op:
            expr = "(i64x2.%s %s)" % (op, v128_i32(a))
        else:
            expr = "(i64x2.%s %s %s)" % (op, v128_i32(a), v128_i32(b))
        for lane in range(2):
            s.add("i64_%s_l%d" % (op, lane), "i64", expr, lane)
    # splat / replace_lane / extract under single-lane demand
    for lane_imm in range(2):
        expr = "(i64x2.replace_lane %d %s (i64.const %s))" % (
            lane_imm, v128_i64([0x0123456789ABCDEF, 0xFEDCBA9876543210]), h64(0x8000000000000001))
        for lane in range(2):
            s.add("i64_replace_%d_l%d" % (lane_imm, lane), "i64", expr, lane)
    return s


def gen_i16_i8() -> Suite:
    s = Suite("phase20_small_int")
    A16 = [0x8000, 0x7FFF, 0xFFFF, 0x0001, 0x8000, 0x7FFF, 0xFFFF, 0x0000]
    B16 = [0x8000, 0x8000, 0x0002, 0xFFFF, 0x7FFF, 0x0001, 0x8000, 0x0001]
    for op in ["add", "sub", "mul", "add_sat_s", "add_sat_u", "sub_sat_s", "sub_sat_u",
               "min_s", "min_u", "max_s", "max_u", "avgr_u"]:
        expr = "(i16x8.%s %s %s)" % (op, v128_i16(A16), v128_i16(B16))
        for lane in range(4):
            s.add("i16_%s_w%d" % (op, lane), "i32", expr, lane)
    expr = "(i16x8.q15mulr_sat_s %s %s)" % (v128_i16([0x8000, 0x7FFF, 0x4000, 0xC000, 0xFFFF, 0x0001, 0x8000, 0x7FFF]),
                                            v128_i16([0x8000, 0x8000, 0x4000, 0xC000, 0xFFFF, 0xFFFF, 0x7FFF, 0x7FFF]))
    for lane in range(4):
        s.add("i16_q15mulr_w%d" % lane, "i32", expr, lane)
    for op in ["abs", "neg"]:
        expr = "(i16x8.%s %s)" % (op, v128_i16(A16))
        for lane in range(4):
            s.add("i16_%s_w%d" % (op, lane), "i32", expr, lane)
    for op in ["shl", "shr_s", "shr_u"]:
        for sh in [0, 1, 7, 8, 15, 16, 255]:
            expr = "(i16x8.%s %s (i32.const %d))" % (op, v128_i16(A16), sh)
            for lane in range(4):
                s.add("i16_%s_%d_w%d" % (op, sh, lane), "i32", expr, lane)
    for op in ["eq", "ne", "lt_s", "lt_u", "gt_s", "gt_u", "le_s", "le_u", "ge_s", "ge_u"]:
        expr = "(i16x8.%s %s %s)" % (op, v128_i16(A16), v128_i16(B16))
        for lane in range(4):
            s.add("i16_cmp_%s_w%d" % (op, lane), "i32", expr, lane)
    for lane in range(8):
        s.add("i16_extract_s_%d" % lane, "i32s", "(i16x8.extract_lane_s %d %s)" % (lane, v128_i16(A16)), 0)
        s.add("i16_extract_u_%d" % lane, "i32s", "(i16x8.extract_lane_u %d %s)" % (lane, v128_i16(A16)), 0)
    for lane_imm in range(8):
        expr = "(i16x8.replace_lane %d %s (i32.const 0x1234))" % (lane_imm, v128_i16(A16))
        for lane in range(4):
            s.add("i16_replace_%d_w%d" % (lane_imm, lane), "i32", expr, lane)
    s.add("i16_bitmask", "i32s", "(i16x8.bitmask %s)" % v128_i16(A16), 0)
    s.add("i16_all_true", "i32s", "(i16x8.all_true %s)" % v128_i16(A16), 0)
    s.add("i16_all_true_zero", "i32s", "(i16x8.all_true %s)" % v128_i16([0] * 8), 0)
    # i8x16
    A8 = [0x80, 0x7F, 0xFF, 0x01, 0x80, 0x7F, 0xFF, 0x00, 0x01, 0xFE, 0x40, 0xC0, 0xAA, 0x55, 0x80, 0x7F]
    B8 = [0x80, 0x80, 0x02, 0xFF, 0x7F, 0x01, 0x80, 0x01, 0xFF, 0x02, 0x40, 0xC0, 0x55, 0xAA, 0x7F, 0x80]
    for op in ["add", "sub", "add_sat_s", "add_sat_u", "sub_sat_s", "sub_sat_u",
               "min_s", "min_u", "max_s", "max_u", "avgr_u"]:
        expr = "(i8x16.%s %s %s)" % (op, v128_i8(A8), v128_i8(B8))
        for lane in range(4):
            s.add("i8_%s_w%d" % (op, lane), "i32", expr, lane)
    for op in ["abs", "neg", "popcnt"]:
        expr = "(i8x16.%s %s)" % (op, v128_i8(A8))
        for lane in range(4):
            s.add("i8_%s_w%d" % (op, lane), "i32", expr, lane)
    for op in ["shl", "shr_s", "shr_u"]:
        for sh in [0, 1, 7, 8, 255]:
            expr = "(i8x16.%s %s (i32.const %d))" % (op, v128_i8(A8), sh)
            for lane in range(4):
                s.add("i8_%s_%d_w%d" % (op, sh, lane), "i32", expr, lane)
    for op in ["eq", "ne", "lt_s", "lt_u", "gt_s", "gt_u", "le_s", "le_u", "ge_s", "ge_u"]:
        expr = "(i8x16.%s %s %s)" % (op, v128_i8(A8), v128_i8(B8))
        for lane in range(4):
            s.add("i8_cmp_%s_w%d" % (op, lane), "i32", expr, lane)
    for lane in range(16):
        s.add("i8_extract_s_%d" % lane, "i32s", "(i8x16.extract_lane_s %d %s)" % (lane, v128_i8(A8)), 0)
        s.add("i8_extract_u_%d" % lane, "i32s", "(i8x16.extract_lane_u %d %s)" % (lane, v128_i8(A8)), 0)
    for lane_imm in [0, 1, 7, 15]:
        expr = "(i8x16.replace_lane %d %s (i32.const 0x80))" % (lane_imm, v128_i8(A8))
        for lane in range(4):
            s.add("i8_replace_%d_w%d" % (lane_imm, lane), "i32", expr, lane)
    s.add("i8_bitmask", "i32s", "(i8x16.bitmask %s)" % v128_i8(A8), 0)
    s.add("i8_all_true", "i32s", "(i8x16.all_true %s)" % v128_i8(A8), 0)
    s.add("i8_all_true_zero", "i32s", "(i8x16.all_true %s)" % v128_i8([0] * 16), 0)
    # narrow i16x8 -> i8x16
    for op in ["narrow_i16x8_s", "narrow_i16x8_u"]:
        expr = "(i8x16.%s %s %s)" % (op, v128_i16(A16), v128_i16(B16))
        for lane in range(4):
            s.add("i8_%s_w%d" % (op, lane), "i32", expr, lane)
    # shuffle under partial demand (only one output word at a time)
    SA = v128_i32([0x03020100, 0x07060504, 0x0B0A0908, 0x0F0E0D0C])
    SB = v128_i32([0x13121110, 0x17161514, 0x1B1A1918, 0x1F1E1D1C])
    shuffles = [
        ("cross", [0, 17, 2, 19, 4, 21, 6, 23, 8, 25, 10, 27, 12, 29, 14, 31]),
        ("rev", [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]),
        ("dup", [0, 0, 0, 0, 31, 31, 31, 31, 16, 16, 16, 16, 15, 15, 15, 15]),
    ]
    for tag, lanes in shuffles:
        expr = "(i8x16.shuffle %s %s %s)" % (" ".join(str(x) for x in lanes), SA, SB)
        for lane in range(4):
            s.add("i8_shuffle_%s_w%d" % (tag, lane), "i32", expr, lane)
        for lane in range(2):
            s.add("i8_shuffle_%s_q%d" % (tag, lane), "i64", expr, lane)
    # swizzle including out-of-range indices (must yield zero)
    idx = v128_i8([0, 1, 2, 15, 16, 17, 127, 128, 255, 3, 4, 5, 6, 7, 8, 9])
    for tag, src in [("a", v128_i8(A8)), ("b", v128_i8(B8))]:
        expr = "(i8x16.swizzle %s %s)" % (src, idx)
        for lane in range(4):
            s.add("i8_swizzle_%s_w%d" % (tag, lane), "i32", expr, lane)
    # bitwise / bitselect / boolean on partial demand
    M = v128_i32([0xF0F0F0F0, 0x0F0F0F0F, 0xAAAAAAAA, 0x55555555])
    N = v128_i32([0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210])
    for op in ["and", "or", "xor", "andnot"]:
        expr = "(v128.%s %s %s)" % (op, M, N)
        for lane in range(4):
            s.add("bits_%s_w%d" % (op, lane), "i32", expr, lane)
    expr = "(v128.not %s)" % M
    for lane in range(4):
        s.add("bits_not_w%d" % lane, "i32", expr, lane)
    expr = "(v128.bitselect %s %s %s)" % (M, N, v128_i32([0xFFFF0000, 0x0000FFFF, 0x00FF00FF, 0xFF00FF00]))
    for lane in range(4):
        s.add("bits_bitselect_w%d" % lane, "i32", expr, lane)
    for lane in range(2):
        s.add("bits_bitselect_q%d" % lane, "i64", expr, lane)
    for tag, a in [("m", M), ("zero", v128_i32([0, 0, 0, 0])), ("negzero", v128_i32([0x80000000, 0, 0, 0x80000000]))]:
        s.add("bits_any_true_%s" % tag, "i32s", "(v128.any_true %s)" % a, 0)
    return s


def gen_cross() -> Suite:
    """Cross-representation chains that force mixed typed lanes and packed fallbacks."""
    s = Suite("phase20_cross")
    fa = v128_i32(F32_NORMAL_A)
    fb = v128_i32(F32_NORMAL_B)
    da = v128_i64(F64_NORMAL_A)
    db = v128_i64(F64_NORMAL_B)
    # f32x4 result consumed as f64x2 operand (tie -> F32 rep, cross-rep read)
    expr = "(f64x2.add (f32x4.add %s %s) %s)" % (fa, fb, da)
    for lane in range(2):
        s.add("cross_f32produced_f64add_l%d" % lane, "i64", expr, lane, "arith")
    # f64x2 result consumed by f32x4 operand: force F64 rep with two f64 uses
    v = "(f64x2.add %s %s)" % (da, db)
    r = "(f64x2.mul %s %s)" % (v, v)
    expr = "(f32x4.add %s %s)" % (r, fa)
    for lane in range(4):
        s.add("cross_f64produced_f32add_l%d" % lane, "i32", expr, lane, "arith")
    # f32x4 result extracted as i64x2 lane (both words of two f32 lanes)
    expr = "(f32x4.add %s %s)" % (fa, fb)
    for lane in range(2):
        s.add("cross_f32_to_i64_l%d" % lane, "i64", expr, lane)
    # f64x2 result extracted as each i32x4 word
    expr = "(f64x2.add %s %s)" % (da, db)
    for lane in range(4):
        s.add("cross_f64_to_i32_w%d" % lane, "i32", expr, lane)
    # f32x4 op result fed into i32x4 integer ops and extracted
    v = "(f32x4.add %s %s)" % (fa, fb)
    for op in ["add", "sub", "mul", "xor", "and", "or"]:
        if op in ("xor", "and", "or"):
            expr = "(v128.%s %s %s)" % (op, v, v128_i32([0x0F0F0F0F, 0x00FF00FF, 0x55555555, 0x12345678]))
        else:
            expr = "(i32x4.%s %s %s)" % (op, v, v128_i32([1, 0x01020304, 0xFFFFFFFF, 0x7FFFFFFF]))
        for lane in range(4):
            s.add("cross_f32_to_i32_%s_l%d" % (op, lane), "i32", expr, lane)
    # f32x4 add result used by i32x4.add then by f32x4.mul then extracted
    v = "(f32x4.add %s %s)" % (fa, fb)
    w = "(i32x4.add %s %s)" % (v, v128_i32([0x00000001, 0x00000001, 0x00000001, 0x00000001]))
    expr = "(f32x4.mul %s %s)" % (w, fb)
    for lane in range(4):
        s.add("cross_f32_i32_f32_l%d" % lane, "i32", expr, lane, "arith")
    # i32x4 result consumed by f32x4 op and extracted as bits
    iv = "(i32x4.add %s %s)" % (v128_i32([0x3F800000, 0x40000000, 0x40400000, 0x40800000]), v128_i32([0, 0, 0, 0]))
    expr = "(f32x4.add %s %s)" % (iv, fa)
    for lane in range(4):
        s.add("cross_i32produced_f32add_l%d" % lane, "i32", expr, lane, "arith")
    # i64x2 result consumed by f32x4 op
    jv = "(i64x2.add %s %s)" % (v128_i64([0x3FF0000000000000, 0x4000000000000000]), v128_i64([0, 0]))
    expr = "(f32x4.add %s %s)" % (jv, fa)
    for lane in range(4):
        s.add("cross_i64produced_f32add_l%d" % lane, "i32", expr, lane, "arith")
    # bitselect with f32-rep inputs, partial demand
    m = v128_i32([0xFFFF0000, 0x0000FFFF, 0x00FF00FF, 0xFF00FF00])
    expr = "(v128.bitselect (f32x4.add %s %s) (f32x4.mul %s %s) %s)" % (fa, fb, fa, fb, m)
    for lane in range(4):
        s.add("cross_bitselect_f32_w%d" % lane, "i32", expr, lane)
    for lane in range(2):
        s.add("cross_bitselect_f32_q%d" % lane, "i64", expr, lane)
    # bitselect with f64-rep inputs (force F64 by two f64 uses)
    r1 = "(f64x2.mul (f64x2.add %s %s) %s)" % (da, db, da)
    r2 = "(f64x2.div (f64x2.sub %s %s) %s)" % (da, db, db)
    expr = "(v128.bitselect %s %s %s)" % (r1, r2, v128_i64([0xFFFF000000000000, 0x0000FFFF0000FFFF]))
    for lane in range(2):
        s.add("cross_bitselect_f64_q%d" % lane, "i64", expr, lane, "arith")
    # shuffle over f32-rep inputs, single word demand
    expr = "(i8x16.shuffle 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 (f32x4.add %s %s) (f32x4.mul %s %s))" % (fa, fb, fa, fb)
    for lane in range(4):
        s.add("cross_shuffle_f32_w%d" % lane, "i32", expr, lane)
    # select (MExpr If) over f32-rep values, single lane demand
    expr = "(select (f32x4.add %s %s) (f32x4.mul %s %s) (i32.const 1))" % (fa, fb, fa, fb)
    for lane in range(4):
        s.add("cross_select_f32_l%d" % lane, "i32", expr, lane, "arith")
    expr = "(select (f32x4.add %s %s) (f32x4.mul %s %s) (i32.const 0))" % (fa, fb, fa, fb)
    for lane in range(4):
        s.add("cross_select_f32_else_l%d" % lane, "i32", expr, lane, "arith")
    # select over f64-rep values
    expr = "(select (f64x2.add %s %s) (f64x2.mul %s %s) (i32.const 1))" % (da, db, da, db)
    for lane in range(2):
        s.add("cross_select_f64_l%d" % lane, "i64", expr, lane, "arith")
    # select of integer values with cross-rep arms (f32-rep arm vs packed const)
    expr = "(select (f32x4.add %s %s) %s (i32.const 1))" % (fa, fb, fb)
    for lane in range(4):
        s.add("cross_select_mixed_l%d" % lane, "i32", expr, lane, "arith")
    # splat + add chain partial demand
    expr = "(f32x4.add (f32x4.splat (f32.reinterpret_i32 (i32.const 0x3f800000))) (f32x4.mul %s %s))" % (fa, fb)
    for lane in range(4):
        s.add("cross_splat_chain_l%d" % lane, "i32", expr, lane, "arith")
    return s


def gen_memory() -> None:
    """Memory semantics module: actions are executed in order against V8."""
    module = r"""
(module
  (memory (export "mem") 1)
  (func (export "load_l0_at_65521") (result i32)
    (i32x4.extract_lane 0 (v128.load (i32.const 65521))))
  (func (export "load_l0_at_65520") (result i32)
    (i32x4.extract_lane 0 (v128.load (i32.const 65520))))
  (func (export "load_l3_at_65520") (result i32)
    (i32x4.extract_lane 3 (v128.load (i32.const 65520))))
  (func (export "load_l3_at_65521") (result i32)
    (i32x4.extract_lane 3 (v128.load (i32.const 65521))))
  (func (export "load_drop_at_65521") (result i32)
    (drop (v128.load (i32.const 65521)))
    (i32.const 1))
  (func (export "load_add_at_65521") (result i32)
    (i32x4.extract_lane 0
      (i32x4.add (v128.load (i32.const 65521))
                 (v128.const i32x4 1 1 1 1))))
  (func (export "load_add_at_65520_l0") (result i32)
    (i32x4.extract_lane 0
      (i32x4.add (v128.load (i32.const 65520))
                 (v128.const i32x4 1 1 1 1))))
  (func (export "fload_l0_at_65521") (result i32)
    (i32.reinterpret_f32
      (f32x4.extract_lane 0 (v128.load (i32.const 65521)))))
  (func (export "fload_l0_at_65520") (result i32)
    (i32.reinterpret_f32
      (f32x4.extract_lane 0 (v128.load (i32.const 65520)))))
  (func (export "fload_l3_at_65520") (result i32)
    (i32.reinterpret_f32
      (f32x4.extract_lane 3 (v128.load (i32.const 65520)))))
  (func (export "dload_l0_at_65521") (result i64)
    (i64.reinterpret_f64
      (f64x2.extract_lane 0 (v128.load (i32.const 65521)))))
  (func (export "dload_l1_at_65520") (result i64)
    (i64.reinterpret_f64
      (f64x2.extract_lane 1 (v128.load (i32.const 65520)))))
  (func (export "dload_l1_at_65521") (result i64)
    (i64.reinterpret_f64
      (f64x2.extract_lane 1 (v128.load (i32.const 65521)))))
  (func (export "fload_add_at_65521") (result i32)
    (i32.reinterpret_f32
      (f32x4.extract_lane 1
        (f32x4.add (v128.load (i32.const 65521))
                   (v128.const f32x4 0 0 0 0)))))
  (func (export "store_v128_at_65521")
    (v128.store (i32.const 65521) (v128.const i32x4 1 2 3 4)))
  (func (export "store_v128_at_65520")
    (v128.store (i32.const 65520) (v128.const i32x4 0x11223344 0 0 0)))
  (func (export "read0") (result i32)
    (i32.load (i32.const 0)))
  (func (export "write0") (param i32)
    (i32.store (i32.const 0) (local.get 0)))
  (func (export "read_at") (param i32) (result i32)
    (i32.load (local.get 0)))
  (func (export "load_abs_l0") (result i32)
    (i32x4.extract_lane 0 (f32x4.abs (v128.load (i32.const 0)))))
  (func (export "write_at") (param i32 i32)
    (i32.store (local.get 0) (local.get 1)))
  (func (export "write_v128_at") (param i32)
    (v128.store (local.get 0) (v128.const i32x4 0x01020304 0x05060708 0x090a0b0c 0x0d0e0f10)))
  (func (export "store_then_trap") (result i32)
    (i32.store (i32.const 0) (i32.const 42))
    (i32x4.extract_lane 0 (v128.load (i32.const 65521))))
  (func (export "store_then_trap_f32") (result i32)
    (i32.store (i32.const 0) (i32.const 43))
    (i32.reinterpret_f32 (f32x4.extract_lane 0 (v128.load (i32.const 65521)))))
  (func (export "sel_oob_cond0") (param i32) (result i32)
    (i32x4.extract_lane 0
      (select (v128.load (i32.const 0)) (v128.load (i32.const 65521)) (local.get 0))))
  (func (export "sel_oob_cond1") (param i32) (result i32)
    (i32x4.extract_lane 0
      (select (v128.load (i32.const 0)) (v128.load (i32.const 65521)) (local.get 0))))
  (func (export "sel_oob_f32_cond1") (param i32) (result i32)
    (i32.reinterpret_f32
      (f32x4.extract_lane 0
        (select (v128.load (i32.const 0)) (v128.load (i32.const 65521)) (local.get 0)))))
  (func (export "sel_oob_f32_cond0") (param i32) (result i32)
    (i32.reinterpret_f32
      (f32x4.extract_lane 0
        (select (v128.load (i32.const 0)) (v128.load (i32.const 65521)) (local.get 0)))))
  (func (export "sel_oob_f64_cond0") (param i32) (result i64)
    (i64.reinterpret_f64
      (f64x2.extract_lane 0
        (select (v128.load (i32.const 0)) (v128.load (i32.const 65521)) (local.get 0)))))
  (func (export "if_load_cond") (param i32) (result i32)
    (if (result i32) (local.get 0)
      (then (i32x4.extract_lane 0 (v128.load (i32.const 65521))))
      (else (i32.const 7))))
  (func (export "if_load_else") (param i32) (result i32)
    (if (result i32) (local.get 0)
      (then (i32.const 7))
      (else (i32x4.extract_lane 0 (v128.load (i32.const 65521))))))
  (func (export "if_load_both") (param i32) (result i32)
    (if (result i32) (local.get 0)
      (then (i32x4.extract_lane 0 (v128.load (i32.const 65520))))
      (else (i32x4.extract_lane 0 (v128.load (i32.const 65521))))))
  (func (export "loop_oob") (param i32) (result i32)
    (local $i i32)
    (local $acc i32)
    (block $done
      (loop $l
        (br_if $done (i32.ge_s (local.get $i) (local.get 0)))
        (local.set $acc
          (i32.add (local.get $acc)
            (i32x4.extract_lane 0 (v128.load (i32.add (i32.const 65520) (local.get $i))))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $l)))
    (local.get $acc))
  (func (export "grow_one_then_load") (result i32)
    (drop (memory.grow (i32.const 1)))
    (i32x4.extract_lane 0 (v128.load (i32.const 65536))))
  (func (export "grow_one_then_store_load") (result i32)
    (drop (memory.grow (i32.const 1)))
    (v128.store (i32.const 65536) (v128.const i32x4 0x01020304 0x05060708 0x090a0b0c 0x0d0e0f10))
    (i32x4.extract_lane 3 (v128.load (i32.const 65536))))
  (func (export "store_grow_load") (result i32)
    (i32.store (i32.const 100) (i32.const 99))
    (drop (memory.grow (i32.const 1)))
    (i32.add (i32.load (i32.const 100))
             (i32x4.extract_lane 0 (v128.load (i32.const 65536)))))
  (func (export "grow_then_oob") (result i32)
    (drop (memory.grow (i32.const 1)))
    (i32x4.extract_lane 0 (v128.load (i32.const 131057))))
  (func (export "grow_one_page_then_load_at_65521") (result i32)
    (drop (memory.grow (i32.const 1)))
    (i32x4.extract_lane 0 (v128.load (i32.const 65521))))
)
"""
    module = module.replace("i32x4 0x01020304 0x05060708 0x090a0b0c 0x0d0e0f10", "i32x4 0x01020304 0x05060708 0x090a0b0c 0x0d0e0f10")
    # fix a typo-prone constant form
    module = module.replace("(v128.const i32x4 0x01020304", "(v128.const i32x4 0x01020304")
    actions = [
        {"name": "load_l0_at_65521", "args": []},
        {"name": "load_l0_at_65520", "args": []},
        {"name": "load_l3_at_65520", "args": []},
        {"name": "load_l3_at_65521", "args": []},
        {"name": "load_drop_at_65521", "args": []},
        {"name": "load_add_at_65521", "args": []},
        {"name": "load_add_at_65520_l0", "args": []},
        {"name": "fload_l0_at_65521", "args": []},
        {"name": "fload_l0_at_65520", "args": []},
        {"name": "fload_l3_at_65520", "args": []},
        {"name": "dload_l0_at_65521", "args": []},
        {"name": "dload_l1_at_65520", "args": []},
        {"name": "dload_l1_at_65521", "args": []},
        {"name": "fload_add_at_65521", "args": []},
        {"name": "store_v128_at_65521", "args": []},
        {"name": "store_v128_at_65520", "args": []},
        {"name": "read0", "args": []},
        {"name": "write0", "args": [7]},
        {"name": "read0", "args": []},
        {"name": "store_then_trap", "args": []},
        {"name": "store_then_trap_f32", "args": []},
        {"name": "sel_oob_cond0", "args": [0]},
        {"name": "sel_oob_cond1", "args": [1]},
        {"name": "sel_oob_f32_cond1", "args": [1]},
        {"name": "sel_oob_f32_cond0", "args": [0]},
        {"name": "sel_oob_f64_cond0", "args": [0]},
        {"name": "if_load_cond", "args": [0]},
        {"name": "if_load_cond", "args": [1]},
        {"name": "if_load_else", "args": [1]},
        {"name": "if_load_else", "args": [0]},
        {"name": "if_load_both", "args": [1]},
        {"name": "if_load_both", "args": [0]},
        {"name": "loop_oob", "args": [0]},
        {"name": "loop_oob", "args": [1]},
        {"name": "loop_oob", "args": [4]},
        {"name": "loop_oob", "args": [5]},
        {"name": "grow_one_then_load", "args": []},
        {"name": "grow_one_then_store_load", "args": []},
        {"name": "store_grow_load", "args": []},
        {"name": "grow_then_oob", "args": []},
        {"name": "grow_one_page_then_load_at_65521", "args": []},
        {"name": "write_at", "args": [0, 0x7FA00001]},
        {"name": "load_abs_l0", "args": []},
    ]
    with tempfile.TemporaryDirectory() as td:
        probe_wasm = Path(td) / "mem.wasm"
        build_wasm(module, probe_wasm)
        results = oracle(probe_wasm, actions)
    asserts = []
    for a, res in zip(actions, results):
        inv = '(invoke "%s")' % a["name"]
        if a["args"]:
            inv = '(invoke "%s" %s)' % (a["name"], " ".join("(i32.const %d)" % v for v in a["args"]))
        if not res["ok"]:
            asserts.append('(assert_trap %s "trap")' % inv)
        elif "v" not in res:
            asserts.append(inv)
        else:
            # read0 etc. return i32; i64 results are BigInt strings
            v = res["v"]
            if isinstance(v, str):
                asserts.append('(assert_return %s (i64.const %s))' % (inv, h64(int(v))))
            else:
                asserts.append('(assert_return %s (i32.const %s))' % (inv, h32(int(v))))
    out = HERE / "phase20_memory.wast"
    out.write_text(module + "\n" + "\n".join(asserts) + "\n")
    ntraps = sum(1 for r in results if not r["ok"])
    print("phase20_memory.wast: %d actions (%d traps)" % (len(actions), ntraps))
    trap_state = [
        {"name": "write_at", "args": [0, 42]},
        {"name": "read_at", "args": [0]},
        {"name": "store_then_trap", "args": []},
        {"name": "read_at", "args": [0]},
        {"name": "store_then_trap_f32", "args": []},
        {"name": "read_at", "args": [0]},
        {"name": "write_at", "args": [65520, 0x11223344]},
        {"name": "store_v128_at_65521", "args": []},
        {"name": "read_at", "args": [65520]},
        {"name": "read_at", "args": [65532]},
        {"name": "write_v128_at", "args": [65520]},
        {"name": "read_at", "args": [65520]},
        {"name": "read_at", "args": [65524]},
        {"name": "read_at", "args": [65532]},
        {"name": "sel_oob_f32_cond1", "args": [1]},
        {"name": "read_at", "args": [65520]},
        {"name": "if_load_cond", "args": [1]},
        {"name": "read_at", "args": [65520]},
        {"name": "loop_oob", "args": [4]},
        {"name": "read_at", "args": [65520]},
        {"name": "grow_one_then_store_load", "args": []},
        {"name": "read_at", "args": [65536]},
        {"name": "read_at", "args": [65548]},
        {"name": "grow_then_oob", "args": []},
        {"name": "read_at", "args": [65536]},
    ]
    (HERE / "trap_state_actions.json").write_text(json.dumps(trap_state, indent=1) + "\n")
    print("trap_state_actions.json: %d actions" % len(trap_state))


def main() -> int:
    HERE.mkdir(parents=True, exist_ok=True)
    for s in [gen_f32(), gen_f64(), gen_conv(), gen_i32(), gen_i64(), gen_i16_i8(), gen_cross()]:
        emit_suite(s)
    gen_memory()
    return 0


if __name__ == "__main__":
    sys.exit(main())
