#!/usr/bin/env python3
"""Emit a minimal valid Wasm binary with N nested `block (result i32)`.

    python3 tools/phase20_conformance/make_deep_wasm.py N out.wasm

The module is `(func (export "f") (param i32) (result i32) <N nested blocks
around local.get 0>)`.  It is used to show that V8/Node accepts the input
while the unwasm decoder returns an explicit nesting-limit error instead of
overflowing the native stack.
"""
import sys


def uleb(v: int) -> bytes:
    out = bytearray()
    while True:
        b = v & 0x7F
        v >>= 7
        if v:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def section(sid: int, payload: bytes) -> bytes:
    return bytes([sid]) + uleb(len(payload)) + payload


def make(n: int) -> bytes:
    out = bytearray(b"\x00asm\x01\x00\x00\x00")
    out += section(1, b"\x01\x60\x01\x7f\x01\x7f")  # (i32) -> i32
    out += section(3, b"\x01\x00")
    out += section(7, b"\x01\x01f\x00\x00")  # export "f" func 0
    body = bytearray(b"\x00")  # zero local declarations
    body += b"\x02\x7f" * n  # block (result i32)
    body += b"\x20\x00"  # local.get 0
    body += b"\x0b" * n  # end of each block
    body += b"\x0b"  # end of function
    code = b"\x01" + uleb(len(body)) + bytes(body)
    out += section(10, code)
    return bytes(out)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: make_deep_wasm.py N out.wasm")
    n = int(sys.argv[1])
    if n < 0 or n > 1_000_000:
        sys.exit("N out of range")
    with open(sys.argv[2], "wb") as f:
        f.write(make(n))
