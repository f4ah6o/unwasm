// An unused chunk is available but must never be fetched by the classic Worker.
import {createReadStream, mkdtempSync, writeFileSync} from 'node:fs';
import {createServer} from 'node:http';
import {createRequire} from 'node:module';
import {spawnSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import assert from 'node:assert/strict';

const work = mkdtempSync(join(tmpdir(), 'w2m-lazy-check-'));
writeFileSync(join(work,'chunk_000.mjs'),'export function f_0(x){return x+1;}');
writeFileSync(join(work,'chunk_001.mjs'),'export function f_1(x){return x+10;}');
writeFileSync(join(work,'index.mjs'),`import * as chunk_000 from "./chunk_000.mjs";
import * as chunk_001 from "./chunk_001.mjs";
export function registerAll(rt) {
  rt.fn_sig_0[0] = chunk_000.f_0;
  rt.fn_sig_0[1] = chunk_001.f_1;
}
`);
const stage = join(work,'lazy');
const prep = spawnSync(process.execPath,
  [fileURLToPath(new URL('lazy-split.mjs',import.meta.url)),work,work,stage],{stdio:'inherit'});
assert.equal(prep.status,0);
const require = createRequire(import.meta.url);
const {chromium} = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const seen = [];
const server = createServer((req,res)=>{
  seen.push(req.url);
  if (req.url === '/') return res.end('<meta charset=utf-8>');
  if (req.url === '/worker') {
    res.setHeader('content-type','text/javascript');
    return res.end(`import('./index.mjs').then(({registerAll})=>{
      const rt={fn_sig_0:[]}; registerAll(rt); postMessage(rt.fn_sig_0[0](41));
    }).catch(e=>postMessage(String(e)));`);
  }
  if (!/^\/(index\.mjs|register\.bin|chunk_00[01]\.js)$/.test(req.url)) {
    return res.writeHead(404).end();
  }
  res.setHeader('content-type',req.url.endsWith('.bin')?'application/octet-stream':'text/javascript');
  res.setHeader('content-encoding','br');
  createReadStream(join(stage,req.url.slice(1)+'.br')).pipe(res);
});
await new Promise(r=>server.listen(0,'127.0.0.1',r));
let browser;
try {
  browser = await chromium.launch({executablePath:process.env.CHROME_EXE,args:['--no-sandbox']});
  const page = await browser.newPage();
  await page.goto('http://127.0.0.1:'+server.address().port);
  const value = await page.evaluate(()=>new Promise((resolve,reject)=>{
    const worker = new Worker('/worker');
    const deadline = setTimeout(()=>{worker.terminate(); reject(new Error('worker timeout'));},15000);
    worker.onmessage = event=>{clearTimeout(deadline);worker.terminate();resolve(event.data);};
    worker.onerror = event=>{clearTimeout(deadline);worker.terminate();reject(new Error(event.message));};
  }));
  assert.equal(value,42);
  assert(seen.includes('/chunk_000.js'));
  assert(!seen.includes('/chunk_001.js'));
  console.log('Chromium Brotli lazy loader: PASS; unused chunk not requested');
} finally {
  await browser?.close();
  server.close();
}
