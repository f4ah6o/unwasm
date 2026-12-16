// Usage: PLAYWRIGHT_MODULE=/path/to/playwright PLAYWRIGHT_BROWSERS_PATH=...
// node run-browser.mjs <base|threads> <upstream-dist> [generated] [split]
import { createServer } from 'node:http';
import { createReadStream, readFileSync, statSync } from 'node:fs';
import { brotliCompressSync, gzipSync, constants } from 'node:zlib';
import { resolve } from 'node:path';
import { createRequire } from 'node:module';
import { customsOnlyBytes } from './emscripten-core.mjs';
import { reflectPinnedBase, reflectPinnedThreads } from './emscripten-host.mjs';

const [mode, upstreamArg, generatedArg, splitArg] = process.argv.slice(2);
const generated = mode === 'base' || mode === 'threads-converted';
if (!['base','threads','threads-converted'].includes(mode) || !upstreamArg ||
    (generated && (!generatedArg || !splitArg))) throw new Error('invalid browser test arguments');
const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const upstream = resolve(upstreamArg);
const allowedUpstream = mode === 'base' ? ['duckdb-browser-blocking.mjs']
  : mode === 'threads-converted'
    ? ['duckdb-browser.mjs','duckdb-browser-threads-converted-host.worker.js']
    : ['duckdb-browser.mjs','duckdb-threads.wasm','duckdb-browser-threads.worker.js'];
const harness = new Set(['browser-page.mjs','browser-worker.mjs','browser-sql.mjs',
  'emscripten-core.mjs','split-effects.mjs','thread-control.js','browser-threads-converted.js']);
let descriptor, descriptorBr, descriptorGz, carrier;
const pack = process.env.W2M_COMPRESSED === '1';
const bootOnly = process.env.W2M_BOOT_ONLY === '1';
if (bootOnly && mode !== 'threads-converted') throw new Error('boot-only checks require threads-converted');
if (generated) {
  const meta = JSON.parse(readFileSync(resolve(generatedArg, 'w2m_meta.json'), 'utf8'));
  const info = mode === 'base' ? reflectPinnedBase(readFileSync(resolve(upstream, 'duckdb-base.wasm')), meta)
    : reflectPinnedThreads(readFileSync(resolve(upstream, 'duckdb-threads.wasm')), meta);
  if (mode === 'threads-converted') carrier = customsOnlyBytes(Uint8Array.from(info.dylink));
  descriptor = Buffer.from(JSON.stringify({...info, signatures:[...info.signatures]}));
  if (pack) {
    descriptorBr = brotliCompressSync(descriptor,{params:{[constants.BROTLI_PARAM_QUALITY]:6}});
    descriptorGz = gzipSync(descriptor,{level:9});
  }
}
const served = new Set();
const missing = new Set();
const transfers = {identity:0, br:0, gzip:0};
const requestCounts = {identity:0, br:0, gzip:0};
const uniqueEncoded = new Map();
const uniqueExpanded = new Map();
function formatChoices(req) {
  if (!pack) return [];
  const preferences = new Map((req.headers['accept-encoding'] || '').split(',').map(x => {
    const [name,...params] = x.trim().split(';');
    const weight = params.map(p=>p.trim()).find(p=>p.startsWith('q='));
    return [name, weight === undefined ? 1 : Number(weight.slice(2))];
  }));
  return ['br','gzip'].filter(e=> (preferences.get(e) || 0) > 0)
    .sort((a,b)=>preferences.get(b)-preferences.get(a));
}
function encodedResponse(res, pathname, size, encoding, cacheable, expanded = size) {
  if (pack) res.setHeader('Vary','Accept-Encoding');
  if (encoding !== 'identity') res.setHeader('Content-Encoding',encoding);
  res.setHeader('Content-Length',size);
  if (cacheable) res.setHeader('Cache-Control','public, max-age=3600, immutable');
  res.on('finish',()=>{
    transfers[encoding] += size;
    requestCounts[encoding]++;
    uniqueEncoded.set(pathname,size);
    uniqueExpanded.set(pathname,expanded);
  });
}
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
  if (carrier && pathname === '/meta/converted-engine') {
    res.setHeader('Content-Type','application/wasm');
    res.setHeader('X-W2M-Carrier','duckdb-dev128-threads');
    encodedResponse(res, pathname, carrier.length, 'identity', true);
    res.end(carrier);
    return;
  }
  if (generated && pathname === '/meta/descriptor.json') {
    res.setHeader('Content-Type','application/json');
    const encoding = formatChoices(req)[0] || 'identity';
    const payload = encoding === 'br' ? descriptorBr : encoding === 'gzip' ? descriptorGz : descriptor;
    served.add(pathname);
    encodedResponse(res, pathname, payload.length, encoding, true, descriptor.length);
    res.end(payload);
    return;
  }
  const [, group, name, ...rest] = pathname.split('/');
  let file;
  if (!rest.length) {
    if (group === 'harness' && harness.has(name)) file = new URL(name, import.meta.url);
    if (group === 'upstream' && allowedUpstream.includes(name)) file = resolve(upstream, name);
    if (generated) {
      if (group === 'meta' && ['data.bin','w2m_meta.json'].includes(name)) file = resolve(generatedArg, name);
      if (group === 'split' && /^(?:index\.mjs|register\.bin|chunk_\d+\.(?:mjs|js))$/.test(name)) file = resolve(splitArg, name);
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
  const expanded = statSync(file).size;
  let encoding = 'identity';
  if (typeof file === 'string') for (const e of formatChoices(req)) {
    const encoded = file + (e === 'br' ? '.br' : '.gz');
    try {
      if (!statSync(encoded).isFile()) continue;
      file = encoded;
      encoding = e;
      break;
    } catch {}
  }
  encodedResponse(res, pathname, statSync(file).size, encoding, true, expanded);
  createReadStream(file).on('error',()=>res.destroy()).pipe(res);
});
await new Promise((r,j)=>{server.once('error',j); server.listen(0,'127.0.0.1',r);});
let browser;
let debug;
if (process.env.W2M_TRACE === '1') debug = setInterval(() => {
  console.log('served', served.size, 'missing', missing.size);
}, 10000);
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
    await page.goto(origin + '/?mode='+mode+(bootOnly ? '&boot=1' : ''), {waitUntil:'domcontentloaded'});
    await page.waitForFunction(() => globalThis.outcome !== undefined, null, {timeout:mode === 'threads-converted' ? 420000 : 240000});
  })()]);
  const outcome = await page.evaluate(() => globalThis.outcome);
  const report = {
    browser:browser.version(), mode, outcome,
    chunks:[...served].filter(s=>s.startsWith('/split/chunk_')).length,
    wasmFiles:[...served].filter(s=>s.endsWith('.wasm')),
    missing:[...missing], transfers, requestCounts,
    uniqueBodyBytes:[...uniqueEncoded.values()].reduce((a,b)=>a+b,0),
    uniqueExpandedBytes:[...uniqueExpanded.values()].reduce((a,b)=>a+b,0),
  };
  console.log(JSON.stringify(report));
  if (!outcome.ok ||
      (mode === 'base' && (report.wasmFiles.length || report.missing.length || !outcome.calls?.export)) ||
      (mode === 'threads' && (report.wasmFiles.length !== 1 || report.missing.length || !(outcome.pthreadWorkers > 0 && outcome.pthreadStarts > 0))) ||
      (mode === 'threads-converted' && (report.wasmFiles.length || report.missing.length ||
        outcome.generatedMain !== 1 || !(outcome.generatedPthreads > 0) ||
        (bootOnly ? outcome.stage !== 'boot' : !(outcome.pthreadStarts > 0))))) process.exitCode = 1;
} finally {
  clearInterval(debug);
  await browser?.close();
  server.close();
}
