// Usage: PLAYWRIGHT_MODULE=/path/to/playwright PLAYWRIGHT_BROWSERS_PATH=...
// node run-browser.mjs <base|threads> <upstream-dist> [generated] [split]
import { createServer } from 'node:http';
import { createReadStream, readFileSync, statSync } from 'node:fs';
import { resolve } from 'node:path';
import { createRequire } from 'node:module';
import { reflectPinnedBase } from './emscripten-host.mjs';

const [mode, upstreamArg, generatedArg, splitArg] = process.argv.slice(2);
if (!['base','threads'].includes(mode) || !upstreamArg ||
    (mode === 'base' && (!generatedArg || !splitArg))) throw new Error('invalid browser test arguments');
const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const upstream = resolve(upstreamArg);
const allowedUpstream = mode === 'base' ? ['duckdb-browser-blocking.mjs']
  : ['duckdb-browser.mjs','duckdb-threads.wasm','duckdb-browser-threads.worker.js'];
const harness = new Set(['browser-page.mjs','browser-worker.mjs','browser-sql.mjs',
  'emscripten-core.mjs','split-effects.mjs','thread-control.js']);
let descriptor;
if (mode === 'base') {
  const meta = JSON.parse(readFileSync(resolve(generatedArg, 'w2m_meta.json'), 'utf8'));
  const info = reflectPinnedBase(readFileSync(resolve(upstream, 'duckdb-base.wasm')), meta);
  descriptor = JSON.stringify({...info, signatures:[...info.signatures]});
}
const served = new Set();
const missing = new Set();
const server = createServer((req, res) => {
  res.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
  res.setHeader('Cross-Origin-Embedder-Policy', 'require-corp');
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
  const pathname = new URL(req.url, 'http://localhost').pathname;
  if (pathname === '/') {
    res.setHeader('Content-Type','text/html;charset=utf-8');
    res.end('<meta charset="utf-8"><body>running<script type="module" src="/harness/browser-page.mjs"></script>');
    return;
  }
  if (mode === 'base' && pathname === '/meta/descriptor.json') {
    res.setHeader('Content-Type','application/json');
    res.end(descriptor);
    return;
  }
  const [, group, name, ...rest] = pathname.split('/');
  let file;
  if (!rest.length) {
    if (group === 'harness' && harness.has(name)) file = new URL(name, import.meta.url);
    if (group === 'upstream' && allowedUpstream.includes(name)) file = resolve(upstream, name);
    if (mode === 'base') {
      if (group === 'meta' && ['data.bin','w2m_meta.json'].includes(name)) file = resolve(generatedArg, name);
      if (group === 'split' && /^[a-zA-Z0-9_.-]+\.mjs$/.test(name)) file = resolve(splitArg, name);
    }
  }
  try {
    if (!file || !statSync(file).isFile()) throw new Error('not found');
  } catch (error) {
    missing.add(pathname);
    console.error('404', pathname, String(error));
    res.writeHead(404).end();
    return;
  }
  served.add(pathname);

  const type = name.endsWith('.wasm') ? 'application/wasm'
    : name.endsWith('.json') ? 'application/json'
    : /\.m?js$/.test(name) ? 'text/javascript' : 'application/octet-stream';
  res.setHeader('Content-Type',type);
  createReadStream(file).on('error',()=>res.destroy()).pipe(res);
});
await new Promise((r,j)=>{server.once('error',j); server.listen(0,'127.0.0.1',r);});
let browser;
try {
  browser = await chromium.launch({headless:true, executablePath:process.env.CHROME_EXE, args:['--no-sandbox']});
  const page = await browser.newPage();
  page.on('console',m => { if (m.type() !== 'debug') console.log('browser:', m.type(), m.text()); });
  let rejectPage;
  const pageError = new Promise((_, reject) => {rejectPage = reject;});
  page.on('pageerror',rejectPage);
  page.on('requestfailed',r=>console.error('request failed:', r.url(), r.failure()?.errorText));
  const origin = 'http://127.0.0.1:' + server.address().port;
  await page.route('**/*',route => new URL(route.request().url()).origin === origin
    ? route.continue() : route.abort());
  await Promise.race([pageError, (async () => {
    await page.goto(origin + '/?mode='+mode, {waitUntil:'domcontentloaded'});
    await page.waitForFunction(() => globalThis.outcome !== undefined, null, {timeout:240000});
  })()]);
  const outcome = await page.evaluate(() => globalThis.outcome);
  const report = {
    browser:browser.version(), mode, outcome,
    chunks:[...served].filter(s=>s.startsWith('/split/')).length,
    wasmFiles:[...served].filter(s=>s.endsWith('.wasm')),
    missing:[...missing],
  };
  console.log(JSON.stringify(report));
  if (!outcome.ok ||
      (mode === 'base' && (report.wasmFiles.length || report.missing.length || !outcome.calls?.export)) ||
      (mode === 'threads' && (report.wasmFiles.length !== 1 || report.missing.length || !(outcome.pthreadWorkers > 0 && outcome.pthreadStarts > 0)))) process.exitCode = 1;
} finally {
  await browser?.close();
  server.close();
}
