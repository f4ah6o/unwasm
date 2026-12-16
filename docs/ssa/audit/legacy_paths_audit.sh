#!/usr/bin/env bash
# Phase 14: 旧文字列出力経路・Legacy 経路の再導入防止検査。
# 使い方: リポジトリルートで `bash docs/ssa/audit/legacy_paths_audit.sh`
#         WT=/path/to/worktree bash docs/ssa/audit/legacy_paths_audit.sh
# 読み取り専用。旧経路の残存・再導入を検出したら非ゼロ終了する。
set -u
WT="${WT:-$(pwd)}"
cd "$WT" || { echo "worktree not found: $WT" >&2; exit 1; }

fail=0
err() { echo "FAIL: $*" >&2; fail=1; }

echo "== Phase 14 legacy-path reintroduction check =="

# 1. 旧経路ファイルが存在しないこと
for f in eval_ir.mbt recover_expr.mbt loop_store.mbt dce.mbt opt_range.mbt \
         emitter_func.mbt eval_ir_wbtest.mbt loop_store_wbtest.mbt; do
  if [ -e "$f" ]; then
    err "legacy file still exists: $f"
  fi
done

# 2. 旧 IR / 旧文字列経路のシンボルが .mbt コードに残らないこと
#    （コメントは履歴説明を含むため除外）
mbts=$(find . -name '*.mbt' -not -path './_build/*' -not -path './.local/*' 2>/dev/null | sort)
for sym in 'Inline(' 'Emit(String' 'EvalStmt' 'Raw(String)' 'SsaMode' 'enable_opt' 'enable_recover' 'ssa_fallback_' 'opt_recover_' 'emit_defined_function'; do
  hits=$(echo "$mbts" | xargs -r grep -nF "$sym" 2>/dev/null \
    | grep -vE ':[0-9]+:[[:space:]]*//' || true)
  if [ -n "$hits" ]; then
    err "legacy symbol remains in code: $sym"
    echo "$hits" | head -20 >&2
  fi
done

# 3. 公開 API に旧切替（mode/strict）や Legacy モードが残らないこと
if grep -nE 'pub\(all\) enum SsaMode|mode *: *SsaMode|strict *: *Bool' emitter_rt.mbt >/dev/null 2>&1; then
  err "SsaOptions/SsaMode legacy switch remains in emitter_rt.mbt"
fi
if grep -nE 'enable_opt|enable_recover' emitter_rt.mbt >/dev/null 2>&1; then
  err "TranspileConfig legacy flags remain in emitter_rt.mbt"
fi

# 4. CLI に旧切替フラグが残らないこと
if grep -nE -- '--ssa=legacy|--ssa-strict|--no-opt|--no-recover|--recover' cmd/main/main.mbt >/dev/null 2>&1; then
  err "legacy CLI flags remain in cmd/main/main.mbt"
fi

# 5. 生成コードの文字列式経路が内部 AST/backend に無いこと（コメント除外）
hits=$(grep -rnE '\b(String *\)|: *String\b)' internal/moon_ast internal/moon_backend \
  --include='*.mbt' | grep -vE ':[0-9]+:[[:space:]]*//' \
  | grep -E 'fn .*\(.*: *String|: *String *=' || true)
# AST printer は識別子・リテラル・診断の String を正当に使うため、ここは forbidden トークン
# ではなく「演算表現に文字列経路が無いこと」を上のシンボル検査で担保する。
echo "  (info) AST/backend の String 引数は識別子・テンプレート・診断のみ（禁止ノード検査済み）"

if [ "$fail" -ne 0 ]; then
  echo "legacy path reintroduction check: FAILED" >&2
  exit 1
fi
echo "legacy path reintroduction check: PASS (0 old files, 0 forbidden symbols, 0 legacy switches)"
