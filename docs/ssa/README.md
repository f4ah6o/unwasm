# Structured SSA 移行 ドキュメント（Phase 0）

wasm2moon の全対応演算を「構造化制御を保持した型付き SSA」へ移行するための Phase 0 成果物。
マスタープロンプト §6 Phase 0（棚卸し・設計契約・基準値・fixture 目録 + 独立レビュー）に対応する。
**本ディレクトリは文書のみ**であり、コードは別 PR（Phase 1 以降）で追加する。

| ファイル | 内容 |
|---|---|
| [design.md](design.md) | アーキテクチャ契約: パイプライン、SSI 型、構築規則、効果モデル、Verifier、MoonBit AST/Pretty Printer、モード/統計、Phase 1-4 範囲、Root 判断（§15） |
| [inventory.md](inventory.md) / [inventory.tsv](inventory.tsv) | 全 265 Wasm 命令の棚卸し（実装位置・最適化/復元規則への関与・既存テスト・エフェクト・Phase・未分類 0）と既知の制約/疑義 |
| [legacy-paths.md](legacy-paths.md) | 旧文字列出力経路の完全棚卸し（A=移行対象 39 / B=存置 23 / C=テキスト契約 5）と Phase 14 再導入防止策 |
| [memory-effects.md](memory-effects.md) | Phase 7/S3 のメモリ効果モデル（Load/Store、効果・順序・bounds） |
| [fixtures.md](fixtures.md) | 正常・負例 fixture 目録（165 件: A/B/C/P/D/E/S。Phase 1-5 を反映） |
| [baseline.md](baseline.md) | 開始 SHA のテスト基準値と性能基準値（実測） |
| [perf.md](perf.md) | 性能測定の規約（6 指標・比較対象・ノイズ対策・判定手順） |
| [audit/legacy_paths_audit.sh](audit/legacy_paths_audit.sh) | legacy-paths の定量値の再計算スクリプト（読み取り専用） |

## 基準

- 開始 SHA: `3f5622bd1a6480040058c26ae583ce73bea1102c`（origin/main、PR #25 merge）
- 開始時のテスト基準: 単体 54/54、評価順 144/144、roundtrip smoke 4140/4140、spec ratchet 7449/7449（[baseline.md](baseline.md)）
- 独立レビュー: P0 0 / P1 7 / P2 13 / P3 9 の指摘を受け、契約と文書を改訂（design §15 に決定一覧）。
  Phase 1 実装 PR は本契約に従う。
