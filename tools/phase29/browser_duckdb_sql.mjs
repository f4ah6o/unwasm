#!/usr/bin/env node
// Phase 29 Agent E: Chromium Pure-JS DuckDB Feasibility & Minimal Host Adapter Probe
//
// Audits Node-only and WebAssembly/strict-CSP blockers for running unwasm-compiled
// DuckDB split-ESM inside headless Chromium with:
//   - globalThis.WebAssembly === undefined
//   - strict CSP (no 'unsafe-eval', no 'unsafe-inline')
//   - zero Node-only imports
//
// Compatible with Node 18+ and Node 24. Uses fileURLToPath(import.meta.url) for Node 18 compatibility.

import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

export const DUCKDB_NODE_DEPENDENCIES = Object.freeze([
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "node:module (createRequire)", severity: "blocker" }),
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "node:fs", severity: "blocker" }),
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "node:path", severity: "blocker" }),
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "node:url", severity: "blocker" }),
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "node:perf_hooks", severity: "moderate" }),
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "process", severity: "blocker" }),
  Object.freeze({ file: "tools/phase25/duckdb_sql_worker.mjs", dep: "duckdb-node-blocking.cjs", severity: "blocker" }),
  Object.freeze({ file: "tools/duckdb_legacy_eh/emscripten-host.mjs", dep: "node:fs/crypto/path/url", severity: "packaging-only" }),
]);

export const DUCKDB_BROWSER_BLOCKERS = Object.freeze([
  Object.freeze({
    id: "emscripten_core_shared_mem_module",
    file: "tools/duckdb_legacy_eh/emscripten-core.mjs",
    api: "new WebAssembly.Module(...)",
    severity: "hard-blocker",
    mitigation: "Replace module-level probe with PureJsMemory shim when WebAssembly is undefined",
  }),
  Object.freeze({
    id: "emscripten_core_wasm_primitives",
    file: "tools/duckdb_legacy_eh/emscripten-core.mjs",
    api: "WebAssembly.Memory/Tag/Global/RuntimeError/Instance",
    severity: "hard-blocker",
    mitigation: "Provide PureJsMemory/PureJsTag/PureJsGlobal shims in createBrowserDuckDbHostAdapter",
  }),
  Object.freeze({
    id: "split_effects_wasm_exception",
    file: "tools/duckdb_legacy_eh/split-effects.mjs",
    api: "WebAssembly.Exception",
    severity: "hard-blocker",
    mitigation: "Provide PureJsException shim supporting .is(tag) and .getArg(tag, idx)",
  }),
  Object.freeze({
    id: "upstream_duckdb_check_platform_support",
    file: "@duckdb/duckdb-wasm/dist/duckdb-browser-blocking.mjs",
    api: "WebAssembly.validate (checkPlatformSupport)",
    severity: "hard-blocker",
    mitigation: "Upstream bundle fails closed when WebAssembly === undefined; requires Pure-JS DuckDB host bundle",
  }),
  Object.freeze({
    id: "upstream_duckdb_embind_new_function",
    file: "@duckdb/duckdb-wasm/dist/duckdb-browser-blocking.mjs",
    api: "new Function(...) in Embind createJsInvoker",
    severity: "strict-csp-blocker",
    mitigation: "Blocked under strict CSP without unsafe-eval; requires precompiled C-ABI adapter",
  }),
]);

export class PureJsMemory {
  constructor({ initial = 1, maximum = 65536 } = {}) {
    this.initial = initial;
    this.maximum = maximum;
    this.pages = initial;
    this.buffer = new ArrayBuffer(initial * 65536);
  }
  grow(delta) {
    const prev = this.pages;
    const next = prev + (delta >>> 0);
    if (next > this.maximum) {
      throw new RangeError(`PureJsMemory.grow exceeded maximum pages (${this.maximum})`);
    }
    const nextBuf = new ArrayBuffer(next * 65536);
    new Uint8Array(nextBuf).set(new Uint8Array(this.buffer));
    this.buffer = nextBuf;
    this.pages = next;
    return prev;
  }
}

export class PureJsTag {
  constructor({ parameters = [] } = {}) {
    this.parameters = [...parameters];
  }
}

export class PureJsGlobal {
  constructor({ value = "i32", mutable = false } = {}, initialValue = 0) {
    this.type = value;
    this.mutable = Boolean(mutable);
    this._value = initialValue;
  }
  get value() {
    return this._value;
  }
  set value(v) {
    if (!this.mutable) throw new TypeError("Cannot assign to immutable PureJsGlobal");
    this._value = v;
  }
}

export class PureJsException {
  constructor(tag, payload = []) {
    this._tag = tag;
    this._payload = Array.isArray(payload) ? [...payload] : [payload];
  }
  is(tag) {
    return this._tag === tag;
  }
  getArg(tag, idx) {
    if (tag !== this._tag) throw new TypeError("Tag mismatch in PureJsException.getArg");
    return this._payload[idx];
  }
}

export const STRICT_DUCKDB_CSP_HEADER = "default-src 'self'; script-src 'self'; connect-src 'self'";

export function buildNegativeCspTestHtml({
  title = "unwasm Phase 30 Negative CSP Enforcement Check",
  scriptSrc = "/negative_csp.mjs",
  cspMeta = STRICT_DUCKDB_CSP_HEADER,
} = {}) {
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta http-equiv="Content-Security-Policy" content="${cspMeta}" />
  <title>${title}</title>
</head>
<body>
  <pre id="status">running negative CSP test...</pre>
  <script type="module" src="${scriptSrc}"></script>
</body>
</html>
`;
}

export function buildNegativeCspTestMjs() {
  return `// Negative CSP test: proves eval() and new Function() are blocked under strict CSP.
const violations = [];
window.addEventListener("securitypolicyviolation", (ev) => {
  violations.push({
    violatedDirective: ev.violatedDirective,
    effectiveDirective: ev.effectiveDirective,
    blockedURI: ev.blockedURI,
  });
});

let evalBlocked = false;
let newFunctionBlocked = false;
try {
  // eslint-disable-next-line no-eval
  eval("1 + 1");
} catch {
  evalBlocked = true;
}
try {
  const fn = new Function("return 1 + 1;");
  fn();
} catch {
  newFunctionBlocked = true;
}

globalThis.__UNWASM_NEGATIVE_CSP__ = {
  ok: evalBlocked && newFunctionBlocked,
  evalBlocked,
  newFunctionBlocked,
  violations,
};
document.title = globalThis.__UNWASM_NEGATIVE_CSP__.ok ? "UNWASM_CSP_BLOCKED_OK" : "UNWASM_CSP_NOT_ENFORCED";
`;
}

export function createBrowserDuckDbHostAdapter({ initialPages = 256, maxPages = 32768 } = {}) {
  const memory = new PureJsMemory({ initial: initialPages, maximum: maxPages });
  const cppExceptionTag = new PureJsTag({ parameters: ["i32"] });
  return {
    webassemblyDisabled: typeof globalThis.WebAssembly === "undefined",
    memory,
    cppExceptionTag,
    createMemory: (desc) => new PureJsMemory(desc),
    createTag: (desc) => new PureJsTag(desc),
    createGlobal: (desc, val) => new PureJsGlobal(desc, val),
    createException: (tag, args) => new PureJsException(tag, args),
    isException: (err) => err instanceof PureJsException,
  };
}

export function auditDuckDbBrowserDependencies(repoRoot = path.resolve(__dirname, "../..")) {
  const checks = [
    { rel: "tools/phase25/duckdb_sql_worker.mjs", pattern: /createRequire|duckdb-node-blocking\.cjs/ },
    { rel: "tools/duckdb_legacy_eh/emscripten-core.mjs", pattern: /WebAssembly\.(Module|Memory|Tag|Global)/ },
    { rel: "tools/duckdb_legacy_eh/split-effects.mjs", pattern: /WebAssembly\.Exception/ },
  ];
  const findings = [];
  for (const c of checks) {
    const abs = path.join(repoRoot, c.rel);
    if (!existsSync(abs)) continue;
    const text = readFileSync(abs, "utf8");
    const m = text.match(c.pattern);
    if (m) {
      findings.push({ file: c.rel, match: m[0] });
    }
  }
  return {
    ok: findings.length === 0,
    stageReached: "browser-bundle-and-csp-gate",
    status: "BLOCKED",
    findings,
    nodeDependencies: DUCKDB_NODE_DEPENDENCIES,
    browserBlockers: DUCKDB_BROWSER_BLOCKERS,
  };
}

export function runBrowserDuckDbProbe({ splitDir = process.env.UNWASM_DUCKDB_SPLIT_DIR || "" } = {}) {
  if (!splitDir || !existsSync(splitDir)) {
    return {
      ok: false,
      status: "SKIPPED",
      stageReached: "split-dir-missing",
      reason: "UNWASM_DUCKDB_SPLIT_DIR not set or directory missing",
      browserBlockers: DUCKDB_BROWSER_BLOCKERS,
    };
  }
  const audit = auditDuckDbBrowserDependencies();
  return {
    ok: false,
    status: "BLOCKED",
    stageReached: audit.stageReached,
    reason: "Upstream duckdb-browser-blocking.mjs requires WebAssembly.validate and Embind new Function (blocked under WebAssembly===undefined and strict CSP)",
    audit,
  };
}
