#!/usr/bin/env bash
# Phase 0 / moonbit-backend: 旧文字列出力経路の定量（再実行可能）
# 使い方: リポジトリルートで `bash docs/ssa/audit/legacy_paths_audit.sh`
#         WT=/path/to/worktree bash docs/ssa/audit/legacy_paths_audit.sh
# 読み取り専用（追跡ファイルを変更しない）。
set -u
WT="${WT:-$(pwd)}"
cd "$WT" || { echo "worktree not found: $WT" >&2; exit 1; }

hr() { printf '\n===== %s =====\n' "$1"; }

hr "0. 対象ファイル行数"
wc -l eval_ir.mbt emitter_func.mbt emitter_pkg.mbt emitter_rt.mbt ast.mbt recover_expr.mbt \
      wasm2moon_test.mbt tools/common/codegen.mbt tools/roundtrip/expr_gen.mbt | sed 's/^/  /'

hr "1. 文字列連結（String + String）の残存"
echo "  -- emitter_func.mbt: トークン単位で '+ \"' / '\" +' を含む行"
LC_ALL=C grep -nE '[)]|\"|_|\{|[A-Za-z0-9] *\+ *(\"|\{)' emitter_func.mbt \
  | grep -vE '^\s*[0-9]+:\s*//' | grep -cE '\+ *\"|\" *\+' | sed 's/^/    件数: /'
echo "  -- 同 (行番号一覧)"
LC_ALL=C grep -nE '\+ *\"|\" *\+' emitter_func.mbt | sed 's/^/    /'
echo "  -- eval_ir.mbt"
LC_ALL=C grep -nE '\+ *\"|\" *\+' eval_ir.mbt | sed 's/^/    /'
echo "  -- emitter_pkg.mbt"
LC_ALL=C grep -nE '\+ *\"|\" *\+' emitter_pkg.mbt | sed 's/^/    /'
echo "  -- emitter_rt.mbt"
LC_ALL=C grep -nE '\+ *\"|\" *\+' emitter_rt.mbt | sed 's/^/    /'
echo "  -- tools/common/codegen.mbt"
LC_ALL=C grep -nE '\+ *\"|\" *\+' tools/common/codegen.mbt | sed 's/^/    /'

hr "2. 文字列補間 \\{...} の数（式テキスト組み立ての密度）"
for f in eval_ir.mbt emitter_func.mbt emitter_pkg.mbt emitter_rt.mbt recover_expr.mbt \
         tools/common/codegen.mbt tools/roundtrip/expr_gen.mbt; do
  printf '  %-34s %s\n' "$f" "$(LC_ALL=C grep -o '\\{[^}]*}' "$f" | wc -l)"
done
echo "  -- emitter_func.mbt のうち emit_instr (1544..3334) 区間"
sed -n '1544,3334p' emitter_func.mbt | LC_ALL=C grep -o '\\{[^}]*}' | wc -l | sed 's/^/    /'

hr "3. Emit / line() / push_* の呼び出し点数"
echo "  EvalStmt::Emit 構築点 (eval_ir.mbt line() 定義 + 直接 push):"
grep -n 'Emit(' eval_ir.mbt emitter_func.mbt | sed 's/^/    /'
echo "  FuncEmitter::line 定義:"
grep -n 'fn FuncEmitter::line' emitter_func.mbt | sed 's/^/    /'
echo "  self.line( 呼び出し点数:"
grep -c 'self\.line(' emitter_func.mbt | sed 's/^/    /'
echo "  self.push_val* / push_mat* 呼び出し点数:"
grep -cE 'self\.push_val(_recover|_full|_bool)?\(|self\.push_mat(_fact)?\(' emitter_func.mbt | sed 's/^/    /'
echo "  bind_value( 呼び出し点数:"
grep -c 'bind_value(' emitter_func.mbt eval_ir.mbt | sed 's/^/    /'
echo "  self.region.push( 点数:"
grep -c 'self\.region\.push(' emitter_func.mbt eval_ir.mbt | sed 's/^/    /'

hr "4. 式ビルダ closure（String -> String）の数と emit_* 呼び出し"
echo "  fn(a) { / fn(a, b) { の closure 数 (emitter_func.mbt):"
grep -cE 'fn\(a\) \{|fn\(a, b\) \{' emitter_func.mbt | sed 's/^/    /'
echo "  self.emit_un*/emit_bin*/emit_i32_cmp/emit_i64_cmp 呼び出し数:"
grep -cE 'self\.emit_(un|un_trapping|un_fact|bin|bin_fact|i32_cmp|i64_cmp)\(' emitter_func.mbt | sed 's/^/    /'

hr "5. 式テキストを String で受け渡す関数（引数型 String）"
echo "  -- 'fn' 定義のうち String 引数を持つもの（core 4 ファイル）"
for f in eval_ir.mbt emitter_func.mbt emitter_pkg.mbt emitter_rt.mbt recover_expr.mbt; do
  echo "  [$f]"
  # 1行で完結するシグネチャ
  awk '/^fn |^priv fn |^pub fn /{sig=$0; while (sig !~ /(->|\))/ && getline > 0) sig = sig " " $0; if (sig ~ /String/) print "    " sig}' "$f" \
    | sed 's/  */ /g' | head -60
done

hr "6. emit_instr の網羅性（Instr variant 数 vs 出現）"
VARIANTS=$(awk '/^pub\(all\) enum Instr \{/,/^\}/' ast.mbt \
  | grep -E '^  [A-Z][A-Za-z0-9]*' | sed -E 's/^  ([A-Za-z0-9]+).*/\1/')
echo "  Instr variant 総数: $(echo "$VARIANTS" | wc -l)"
missing=0
for v in $VARIANTS; do
  if ! grep -qE "(^|[^A-Za-z0-9_])$v(\(|[^A-Za-z0-9_])" emitter_func.mbt; then
    echo "    emit_instr に出現しない variant: $v"
    missing=$((missing+1))
  fi
done
echo "  emit_instr 区間に出現しない variant 数: $missing"
echo "  emit_instr 行数: $(sed -n '1544,3334p' emitter_func.mbt | wc -l)"

hr "7. 生成 MoonBit 構文の定型的出現（ソース上の生成箇所）"
printf '  %-46s %s\n' 'label 付きブロック  "\{lbl}~: {"' "$(grep -c '\~: {' emitter_func.mbt)"
printf '  %-46s %s\n' 'while true ループ' "$(grep -c 'while true {' emitter_func.mbt)"
printf '  %-46s %s\n' 'if / else 文' "$(grep -cE '\"if \\|\"\} else \{' emitter_func.mbt)"
printf '  %-46s %s\n' 'match 式 (br_table)' "$(grep -c '"match \\{idx} {' emitter_func.mbt)"
printf '  %-46s %s\n' 'continue / break' "$(grep -cE '"continue |"break ' emitter_func.mbt)"
printf '  %-46s %s\n' 'return (多値含む)' "$(grep -cE '\"return' emitter_func.mbt)"
printf '  %-46s %s\n' 'let (多値束縛)' "$(grep -c 'write_string("let (' emitter_func.mbt)"
printf '  %-46s %s\n' 'abort(' "$(grep -c 'abort(' emitter_func.mbt)"
printf '  %-46s %s\n' 'ignore(' "$(grep -c 'ignore(' emitter_func.mbt)"
printf '  %-46s %s\n' '代入 (slot/local/global)' "$(grep -cE '\{slot} = |= \{expr\}|l_\\\{idx\} = ' emitter_func.mbt)"

hr "8. テスト側の生成文字列期待値"
echo "  wasm2moon_test.mbt の test 数:      $(grep -c '^test ' wasm2moon_test.mbt)"
echo "  contains(\"...\") 期待値アサート数: $(grep -c 'contains(' wasm2moon_test.mbt)"
echo "  assert_true 総数:                  $(grep -c 'assert_true(' wasm2moon_test.mbt)"
echo "  assert_eq 総数:                    $(grep -c 'assert_eq(' wasm2moon_test.mbt)"

hr "9. runtime テンプレートの規模（class B の根拠）"
for fn in emit_rt_memory emit_rt_ops; do
  s=$(grep -n "fn $fn() -> String {" emitter_rt.mbt | cut -d: -f1)
  echo "  $fn 開始行: $s"
done
echo "  emit_rt_memory span: 238..$(($(grep -n 'fn emit_rt_ops() -> String {' emitter_rt.mbt | cut -d: -f1) - 1))"
echo "  #| 行数 (emitter_rt.mbt): $(grep -c '^    #|' emitter_rt.mbt)"
echo "  #| 内の補間 \\{ 数:       $(sed -n '238,1461p' emitter_rt.mbt | grep -o '\\{[^}]*}' | wc -l)"
echo "  テンプレート内 pub fn 数: $(sed -n '238,1461p' emitter_rt.mbt | grep -c '#|pub fn')"
echo "  emitter_pkg.mbt の #| 行数: $(grep -c '^      #|' emitter_pkg.mbt)"

hr "10. tools/common/codegen.mbt のテキスト結合（生成物を読む側）"
grep -nE 'has_prefix\("pub fn|split_lines|parse_|rewrite_register|gen_register_js' tools/common/codegen.mbt | sed 's/^/  /'

hr "8. emit_instr の arm 分類（closure 委譲 / 直書き / 1 行委譲）"
python3 - <<'PY2'
import re
src = open("emitter_func.mbt", encoding="utf-8").read().splitlines()
start = next(i for i, l in enumerate(src) if l.startswith("fn FuncEmitter::emit_instr("))
end = next(i for i in range(start + 1, len(src)) if src[i] == "}")
lines = src[start:end]
arms = []
cur = None
for line in lines:
    m = re.match(r"^ {4}(\S.*?)\s*=>", line)
    if m:
        if cur:
            arms.append(cur)
        cur = {"pat": m.group(1), "text": line.split("=>", 1)[1]}
    elif cur is not None:
        cur["text"] += "\n" + line
if cur:
    arms.append(cur)

variant_arm = {}
for a in arms:
    names = re.findall(r"\b([A-Z][A-Za-z0-9]*)\b", a["pat"])
    names = [n for n in names if n not in (
        "Empty", "Val", "TypeIdx", "Some", "None", "Int32", "Int64", "F32", "F64",
        "MemArg", "Array", "Instr", "ValType", "FuncType", "Limits")]
    for n in names:
        variant_arm.setdefault(n, "")
        variant_arm[n] += a["text"]

ast = open("ast.mbt", encoding="utf-8").read()
instr_block = re.search(r"pub\(all\) enum Instr \{(.*?)\n\}", ast, re.S).group(1)
all_variants = re.findall(r"^  ([A-Z][A-Za-z0-9]*)", instr_block, re.M)
closure = [v for v in all_variants if re.search(r"emit_(un|bin|i32_cmp|i64_cmp)", variant_arm.get(v, ""))]
direct = [v for v in all_variants if v not in closure]
one_line = [a for a in arms if len([x for x in a["text"].splitlines() if x.strip()]) == 1
            and re.match(r"\s*self\.", a["text"].splitlines()[0])]
print(f"  arms(fn body): {len(arms)} / Instr variants: {len(all_variants)}")
print(f"  closure family (emit_un/bin/i32_cmp/i64_cmp) へ委譲する variant: {len(closure)}")
print(f"  直書き variant: {len(direct)}")
print(f"  1 行で self.* へ委譲する arm: {len(one_line)}")
PY2
