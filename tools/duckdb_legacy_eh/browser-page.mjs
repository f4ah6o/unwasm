import { checkBaseQueries } from './browser-sql.mjs';

async function threadsControl(generated, bootOnly) {
  const { AsyncDuckDB, VoidLogger } = await import('/upstream/duckdb-browser.mjs');
  if (!crossOriginIsolated || typeof SharedArrayBuffer !== 'function') {
    throw new Error('threads control needs a cross-origin isolated browser');
  }
  const worker = new Worker(generated ? '/harness/browser-threads-converted.js' : '/harness/thread-control.js');
  let pthreadWorkers = 0;
  let pthreadStarts = 0;
  let generatedMain = 0;
  let generatedPthreads = 0;
  let rejectWorker;
  const workerFailure = new Promise((_,reject) => {rejectWorker = reject;});
  worker.addEventListener('error', e => rejectWorker(new Error(e.message)));
  worker.addEventListener('message', e => {
    if (e.data?.control === 'pthread-created') {
      pthreadWorkers++;
      e.stopImmediatePropagation();
    } else if (e.data?.control === 'generated-main') {
      generatedMain++;
      e.stopImmediatePropagation();
    } else if (e.data?.control === 'generated-pthread') {
      generatedPthreads++;
      e.stopImmediatePropagation();
    } else if (e.data?.control === 'generated-failure') {
      e.stopImmediatePropagation();
      rejectWorker(new Error(e.data.error + '\n' + e.data.stack));
    } else if (e.data?.control === 'pthread-start') {
      pthreadStarts++;
      e.stopImmediatePropagation();
    }
  });
  const db = new AsyncDuckDB(new VoidLogger(), worker);
  try {
    return await Promise.race([workerFailure, (async () => {
      console.info('starting threads', generated ? 'converted' : 'official');
      const locationPath = generated ? '/meta/converted-engine' : '/upstream/duckdb-threads.wasm';
      await db.instantiate(new URL(locationPath, location.href).href, null);
      console.info('threads instantiated');
      if (bootOnly) return {ok:true, stage:'boot', pthreadWorkers, pthreadStarts, generatedMain, generatedPthreads};
      console.info('reading engine version');
      console.info('threads version:', await db.getVersion());
      await db.open({maximumThreads:2});
      const c = await db.connect();
      try {
        console.info('threads connected');
        const checks = await checkBaseQueries(c);
        console.info('basic threads SQL passed');
        await c.query('SET threads=2');
        const threads = Number((await c.query("SELECT current_setting('threads') AS n")).get(0).n);
        if (threads !== 2) throw new Error('threads setting is ' + threads);
        const rows = generated ? 800000n : 8000000n;
        const runs = rows / 97n;
        const tail = rows % 97n;
        const expected = runs * 97n * 96n / 2n + tail * (tail - 1n) / 2n;
        const work = 'SELECT sum(i % 97)::BIGINT AS total FROM range(' + rows + ') t(i)';
        const total = (await c.query(work)).get(0).total;
        if (total !== expected) throw new Error('unexpected threads aggregate: ' + total);
        return {ok:true, version:await db.getVersion(), checks, threads, total:String(total), pthreadWorkers, pthreadStarts, generatedMain, generatedPthreads};
      } finally { await c.close(); }
    })()]);
  } finally { await db.terminate(); }
}

function generatedBase() {
  return new Promise((resolve, reject) => {
    const worker = new Worker('/harness/browser-worker.mjs', {type:'module'});
    worker.onmessage = e => { worker.terminate(); resolve(e.data); };
    worker.onerror = e => { worker.terminate(); reject(new Error(e.message)); };
  });
}

try {
  const params = new URL(location.href).searchParams;
  const mode = params.get('mode');
  globalThis.outcome = await (mode === 'base' ? generatedBase() :
    threadsControl(mode === 'threads-converted', params.get('boot') === '1'));
} catch (e) {
  globalThis.outcome = {ok:false, error:String(e), stack:e?.stack};
}
document.body.textContent = JSON.stringify(globalThis.outcome, null, 2);
