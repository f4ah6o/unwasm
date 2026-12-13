"""Generate a scalar JS-callable export for both result halves of each SIMD op."""
import pathlib
import re
import sys

here = pathlib.Path(__file__).parent
out = pathlib.Path(sys.argv[1])
out.mkdir(exist_ok=True)
ops = (here / 'opcodes.txt').read_text().splitlines()
a = 'v128.const i64x2 0x3fc00000bf800000 0xc01f000040000000'
b = 'v128.const i64x2 0xbfc000003f000000 0x4001000040400000'
c = 'v128.const i64x2 0xdeadbeef80808080 0x01234567fcffffff'
v = 'v128.const i64x2 0x807f00ffcafebabe 0xff807f0100018042'
w = 'v128.const i64x2 0x1122ff7f80007fff 0x804201ff0102abff'
value = {'f32':'f32.const -31.25', 'f64':'f64.const -15.75',
         'i64':'i64.const 0x8fed1234aa00ffbb', 'i32':'i32.const 0xdead8001'}
wat = ['(module', '  (memory 1)', r'  (data (i32.const 0) "\0a\2c\f1\a4\00\00\af\fe\a2\16\17\9a\8b\c0\2d\40")']
mbt = ['fn main {', '  let db = @boot.Module::new()']
names = []
for i,full in enumerate(ops):
    op = full.split('.')[1]
    x,y = (a,b) if full.startswith('f') else (v,w)
    bits = 64 if '64x2' in full else 32 if '32x4' in full else 16 if '16x8' in full else 8
    lane = (128 // bits) - 1
    if full.startswith('v128.load'):
        m = re.search('(8|16|32|64)_lane',full)
        expr = f'i32.const 3 {v} {full} {128//int(m[1])-1}' if m else f'i32.const 3 {full}'
    elif full.startswith('v128.store'):
        m = re.search('(8|16|32|64)_lane',full)
        mem = f'{full} {128//int(m[1])-1}' if m else full
        expr = f'i32.const 128 {w} v128.store i32.const 129 {v} {mem} i32.const 128 v128.load'
    elif op=='const':
        expr=x
    elif op=='shuffle':
        expr=f'{x} {y} {full} 0 31 2 29 4 27 6 25 8 23 10 21 12 19 14 17'
    elif op=='bitselect':
        expr=f'{x} {y} {c} {full}'
    elif op=='splat':
        ty = full[:3] if full.startswith(('i32','i64','f32','f64')) else 'i32'
        expr=f'{value[ty]} {full}'
    elif 'replace_lane' in op:
        ty = full[:3] if full.startswith(('i32','i64','f32','f64')) else 'i32'
        expr=f'{x} {value[ty]} {full} {lane}'
    elif 'extract_lane' in op:
        expr=f'{x} {full} {lane}'
    elif op.startswith(('shl','shr_')):
        expr=f'{x} i32.const -3 {full}'
    elif re.match(r'^(eq|ne|lt|le|gt|ge|min|max|add|sub|mul|div|and|andnot|or|xor|pmin|pmax|narrow|extmul)($|_)',op):
        expr=f'{x} {y} {full}'
    else:
        expr=f'{x} {full}'
    scalar = op in ('all_true','any_true','bitmask') or 'extract_lane' in op
    if scalar:
        if 'extract_lane' in op and full.startswith('f64'): suffix=['i64.reinterpret_f64']
        elif 'extract_lane' in op and full.startswith('f32'): suffix=['i32.reinterpret_f32 i64.extend_i32_u']
        elif 'extract_lane' in op and full.startswith('i64'): suffix=['']
        else: suffix=['i64.extend_i32_s']
    else:
        suffix=['i64x2.extract_lane 0','i64x2.extract_lane 1']
    for n,tail in enumerate(suffix):
        name=f'probe_{i:03}_{n}'
        names.append(f'{name} {full}')
        wat.append(f'  (func (export "{name}") (result i64) {expr} {tail})')
        mbt.append(f'  println(db.{name}())')
wat.append(')')
mbt.append('}')
(out/'suite.wat').write_text('\n'.join(wat)+'\n')
(out/'main.mbt').write_text('\n'.join(mbt)+'\n')
(out/'cases.txt').write_text('\n'.join(names)+'\n')
