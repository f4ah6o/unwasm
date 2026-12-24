#!/usr/bin/env node
// Phase 23 static HTML report generator (zero external CDN / network dependencies).
// Renders measured JSON metrics into self-contained HTML + inline SVG bar charts.
// Strictly renders `null` as "N/A (reason)", never as 0.

import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";

function esc(s) {
  return String(s ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function fmtNum(v, decimals = 1) {
  if (v === null || v === undefined || Number.isNaN(v)) return null;
  return Number(v).toLocaleString("en-US", {
    minimumFractionDigits: decimals,
    maximumFractionDigits: decimals,
  });
}

function fmtPct(base, cand) {
  if (typeof base !== "number" || typeof cand !== "number" || base === 0) return "N/A";
  const pct = ((cand - base) / base) * 100;
  return `${pct >= 0 ? "+" : ""}${pct.toFixed(1)}%`;
}

function renderGroupedBarSvg(title, items, unit) {
  const width = 760;
  const rowH = 54;
  const topPad = 36;
  const leftPad = 150;
  const rightPad = 140;
  const chartW = width - leftPad - rightPad;
  const height = topPad + items.length * rowH + 24;
  const maxVal = Math.max(
    1,
    ...items.flatMap((it) => [it.base || 0, it.cand || 0]),
  );

  let rows = "";
  items.forEach((it, idx) => {
    const y = topPad + idx * rowH;
    const bw = typeof it.base === "number" ? Math.max(2, (it.base / maxVal) * chartW) : 0;
    const cw = typeof it.cand === "number" ? Math.max(2, (it.cand / maxVal) * chartW) : 0;
    const delta = fmtPct(it.base, it.cand);
    const baseLbl = it.base === null ? "N/A" : `${fmtNum(it.base, it.decimals ?? 1)} ${unit}`;
    const candLbl = it.cand === null ? "N/A" : `${fmtNum(it.cand, it.decimals ?? 1)} ${unit} (${delta})`;
    rows += `
      <text x="${leftPad - 10}" y="${y + 22}" text-anchor="end" font-size="13" font-weight="600" fill="#1e293b">${esc(it.label)}</text>
      ${it.base !== null ? `<rect x="${leftPad}" y="${y + 4}" width="${bw.toFixed(1)}" height="16" rx="3" fill="#94a3b8" />` : ""}
      <text x="${leftPad + bw + 6}" y="${y + 16}" font-size="11" fill="#475569">${esc(baseLbl)}</text>
      ${it.cand !== null ? `<rect x="${leftPad}" y="${y + 24}" width="${cw.toFixed(1)}" height="16" rx="3" fill="#0f766e" />` : ""}
      <text x="${leftPad + cw + 6}" y="${y + 36}" font-size="11" font-weight="600" fill="#0f766e">${esc(candLbl)}</text>
    `;
  });

  return `<svg viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${esc(title)}" style="max-width:${width}px;display:block;margin:12px 0;">
    <text x="0" y="18" font-size="14" font-weight="700" fill="#0f172a">${esc(title)}</text>
    <rect x="${width - 210}" y="6" width="12" height="12" rx="2" fill="#94a3b8" />
    <text x="${width - 193}" y="16" font-size="11" fill="#475569">Baseline</text>
    <rect x="${width - 125}" y="6" width="12" height="12" rx="2" fill="#0f766e" />
    <text x="${width - 108}" y="16" font-size="11" fill="#0f766e">Phase 23</text>
    ${rows}
  </svg>`;
}

export function generateReportHtml(data) {
  const { meta, compiler, phases_duckdb, runtime_kernels, unkernel_probe, attribution } = data;

  const wallSvg = renderGroupedBarSvg(
    "Transpile Wall Time (ms, lower is better)",
    compiler.map((w) => ({ label: w.name, base: w.base_wall_ms, cand: w.cand_wall_ms, decimals: 1 })),
    "ms",
  );
  const rssSvg = renderGroupedBarSvg(
    "Transpile Peak RSS (MB, lower is better)",
    compiler.map((w) => ({ label: w.name, base: w.base_rss_mb, cand: w.cand_rss_mb, decimals: 1 })),
    "MB",
  );
  const sizeSvg = renderGroupedBarSvg(
    "Generated MoonBit Package Size (MB, lower is better)",
    compiler.map((w) => ({
      label: w.name,
      base: w.base_bytes !== null ? w.base_bytes / 1e6 : null,
      cand: w.cand_bytes !== null ? w.cand_bytes / 1e6 : null,
      decimals: 1,
    })),
    "MB",
  );

  const phaseRows = (phases_duckdb || [])
    .map(
      (p) => `<tr>
        <td><code>${esc(p.phase)}</code></td>
        <td class="num">${esc(fmtNum(p.base_ms, 1) ?? "N/A")}</td>
        <td class="num">${esc(fmtNum(p.cand_ms, 1) ?? "N/A")}</td>
        <td class="num">${esc(fmtPct(p.base_ms, p.cand_ms))}</td>
      </tr>`,
    )
    .join("");

  const attrRows = (attribution || [])
    .map(
      (a) => `<tr>
        <td><strong>${esc(a.id)}</strong></td>
        <td>${esc(a.summary)}</td>
        <td><code>${esc(a.files)}</code></td>
        <td>${esc(a.measured_effect)}</td>
      </tr>`,
    )
    .join("");

  const kernelRows = (runtime_kernels || [])
    .map(
      (k) => `<tr>
        <td><code>${esc(k.name)}</code></td>
        <td class="num">${k.base_ms === null ? `N/A (${esc(k.reason || "unmeasured")})` : esc(fmtNum(k.base_ms, 3))}</td>
        <td class="num">${k.cand_ms === null ? `N/A (${esc(k.reason || "unmeasured")})` : esc(fmtNum(k.cand_ms, 3))}</td>
        <td class="num">${esc(fmtPct(k.base_ms, k.cand_ms))}</td>
      </tr>`,
    )
    .join("");

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>unwasm Phase 23 — Real-world Performance Engineering Report</title>
  <style>
    :root { --bg: #f8fafc; --card: #ffffff; --fg: #0f172a; --muted: #475569; --accent: #0f766e; --border: #e2e8f0; }
    * { box-sizing: border-box; }
    body { margin: 0; font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; background: var(--bg); color: var(--fg); line-height: 1.55; }
    main { max-width: 960px; margin: 0 auto; padding: 32px 20px 64px; }
    header { border-bottom: 2px solid var(--border); padding-bottom: 18px; margin-bottom: 28px; }
    h1 { margin: 0 0 6px; font-size: 26px; }
    h2 { margin: 28px 0 12px; font-size: 19px; color: var(--accent); border-bottom: 1px solid var(--border); padding-bottom: 6px; }
    .meta { color: var(--muted); font-size: 13px; }
    .card { background: var(--card); border: 1px solid var(--border); border-radius: 10px; padding: 18px 20px; margin: 16px 0; }
    table { width: 100%; border-collapse: collapse; font-size: 13.5px; margin: 10px 0; }
    th, td { padding: 8px 10px; border-bottom: 1px solid var(--border); text-align: left; }
    th { background: #f1f5f9; font-weight: 600; }
    td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; }
    code { background: #f1f5f9; padding: 1px 5px; border-radius: 4px; font-size: 12.5px; }
    .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 12px; font-weight: 600; background: #ccfbf1; color: #115e59; }
    .note { font-size: 13px; color: var(--muted); }
  </style>
</head>
<body>
  <main>
    <header>
      <h1>unwasm Phase 23 — Performance Engineering Report</h1>
      <div class="meta">
        Baseline: <code>${esc(meta.baseline_commit)}</code> &middot;
        Candidate: <code>${esc(meta.candidate_commit)}</code> &middot;
        Host: ${esc(meta.host)} &middot;
        MoonBit: <code>${esc(meta.moon_version)}</code> &middot;
        Node.js: <code>${esc(meta.node_version)}</code>
      </div>
    </header>

    <section class="card">
      <h2>1. Compiler Transpile Performance (DuckDB-Wasm, unkernel, SQLite)</h2>
      ${wallSvg}
      ${rssSvg}
      ${sizeSvg}
      <p class="note">Note: unkernel and SQLite use <code>--max-control-depth 1024</code> (default remains 256 per Phase 15/PR #105). Local DuckDB <code>moon build --target js --release</code> is marked N/A on this 4 GB tmpfs host (requires &gt;4.5 GB disk) and is validated in GitHub Actions <code>phase18-integration</code>.</p>
    </section>

    <section class="card">
      <h2>2. DuckDB-Wasm Compiler Phase Breakdown</h2>
      <table>
        <thead><tr><th>Phase</th><th class="num">Baseline (ms)</th><th class="num">Phase 23 (ms)</th><th class="num">Delta</th></tr></thead>
        <tbody>${phaseRows}</tbody>
      </table>
    </section>

    <section class="card">
      <h2>3. Individual Optimization Attribution</h2>
      <table>
        <thead><tr><th>ID</th><th>Optimization</th><th>Files</th><th>Measured Impact</th></tr></thead>
        <tbody>${attrRows}</tbody>
      </table>
    </section>

    <section class="card">
      <h2>4. Pure-JS Runtime &amp; Microkernel Results</h2>
      <table>
        <thead><tr><th>Workload / Kernel</th><th class="num">Baseline (ms)</th><th class="num">Phase 23 (ms)</th><th class="num">Delta</th></tr></thead>
        <tbody>${kernelRows}</tbody>
      </table>
      ${unkernel_probe ? `<p class="note">unkernel Pure-JS verification: <code>WebAssembly</code> disabled = <strong>${esc(unkernel_probe.webassembly_disabled)}</strong>, <code>WebAssembly.*</code> refs = <strong>${esc(unkernel_probe.webassembly_refs)}</strong>, <code>.wasm</code> refs = <strong>${esc(unkernel_probe.dot_wasm_refs)}</strong>, U5+ = <em>N/A (${esc(unkernel_probe.u5_reason)})</em>.</p>` : ""}
    </section>
  </main>
</body>
</html>
`;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  const getArg = (flag) => {
    const i = args.indexOf(flag);
    return i >= 0 ? args[i + 1] : null;
  };
  const inPath = getArg("--in");
  const outPath = getArg("--out") || "docs/phase23/report.html";
  if (!inPath) {
    console.error("Usage: node tools/phase23/report.mjs --in <report-data.json> --out <docs/phase23/report.html>");
    process.exit(2);
  }
  const data = JSON.parse(readFileSync(inPath, "utf8"));
  const html = generateReportHtml(data);
  mkdirSync(path.dirname(path.resolve(outPath)), { recursive: true });
  writeFileSync(outPath, html, "utf8");
  console.log(`Generated static report: ${outPath} (${Buffer.byteLength(html, "utf8")} bytes)`);
}
