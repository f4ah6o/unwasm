#!/usr/bin/env python3
"""S0 probe: build minimal Wasm modules used to re-check the current decoder.

The three modules isolate one fact each:

* ``v128_type.wasm``  -- a function type ``(v128) -> (v128)``. No 0xFD
  instruction is present, so the decoder must accept the module. This proves
  that the ``v128`` value type (0x7B) is already readable.
* ``simd_const.wasm`` -- a function whose body is ``v128.const`` (0xFD 0x0C
  followed by 16 literal bytes). The current decoder must reject it.
* ``control_i32.wasm`` -- the same module shape as ``simd_const.wasm`` but with
  ``i32.const 42; drop``. It must decode. This is the control that prevents a
  malformed-section false positive.
* ``node_simd_oracle.wasm`` -- an exported ``f() -> i32`` that returns the
  first lane of ``v128.const``. Node.js must execute it as WebAssembly SIMD;
  this is the S6 reference-runtime probe.

Usage: ``python3 tools/simd_spec/make_probe_wasm.py <out_dir>``.
"""

from __future__ import annotations

import sys
from pathlib import Path

MAGIC = b"\x00asm\x01\x00\x00\x00"


def uleb(n: int) -> bytes:
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def section(section_id: int, payload: bytes) -> bytes:
    return bytes([section_id]) + uleb(len(payload)) + payload


def vec(items: list[bytes]) -> bytes:
    return uleb(len(items)) + b"".join(items)


def module_with_body(
    body: bytes,
    params: bytes = b"\x00",
    results: bytes = b"\x00",
) -> bytes:
    """``params``/``results`` are already-encoded vectors (count + entries)."""
    func_type = b"\x60" + params + results
    type_sec = section(1, vec([func_type]))
    func_sec = section(3, vec([uleb(0)]))
    code_body = vec([]) + body  # empty local declaration vector, then instructions
    code_sec = section(10, vec([uleb(len(code_body)) + code_body]))
    return MAGIC + type_sec + func_sec + code_sec


def module_export_i32() -> bytes:
    """() -> i32, exported as "f", returning i32x4.extract_lane(v128.const, 0)."""
    func_type = b"\x60" + b"\x00" + b"\x01\x7f"
    type_sec = section(1, vec([func_type]))
    func_sec = section(3, vec([uleb(0)]))
    # export "f" = func 0
    name = b"f"
    export = vec([uleb(len(name)) + name + b"\x00" + uleb(0)])
    export_sec = section(7, export)
    literal = bytes([42, 0, 0, 0]) + b"\x00" * 12
    body = vec([]) + b"\xfd\x0c" + literal + b"\xfd\x1b\x00" + b"\x0b"
    code_sec = section(10, vec([uleb(len(body)) + body]))
    return MAGIC + type_sec + func_sec + export_sec + code_sec


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: make_probe_wasm.py <out_dir>", file=sys.stderr)
        return 2
    out_dir = Path(sys.argv[1])
    out_dir.mkdir(parents=True, exist_ok=True)

    # (v128) -> (v128): readable value type, no SIMD instruction.
    v128_type = module_with_body(b"\x0b", params=b"\x01\x7b", results=b"\x01\x7b")
    (out_dir / "v128_type.wasm").write_bytes(v128_type)

    # () -> (): v128.const with 16 zero bytes, then end.
    simd_const = module_with_body(b"\xfd\x0c" + b"\x00" * 16 + b"\x0b")
    (out_dir / "simd_const.wasm").write_bytes(simd_const)

    # () -> (): i32.const 42; drop; end.
    control = module_with_body(b"\x41\x2a\x1a\x0b")
    (out_dir / "control_i32.wasm").write_bytes(control)

    # () -> i32 exported as "f"; Node WebAssembly SIMD oracle.
    (out_dir / "node_simd_oracle.wasm").write_bytes(module_export_i32())

    for path in sorted(out_dir.glob("*.wasm")):
        print(f"{path.name}\t{path.stat().st_size} bytes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
