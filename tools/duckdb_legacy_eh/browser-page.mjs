import { checkBaseQueries } from './browser-sql.mjs';

async function threadsControl() {
  const { AsyncDuckDB, VoidLogger } = await import('/upstream/duckdb-browser.mjs');
  if (!crossOriginIsolated || typeof SharedArrayBuffer !== 'function') {
    throw new Error('threads control needs a cross-origin isolated browser');
  }
  const worker = new Worker('/harness/thread-control.js');
  let pthreadWorkers = 0;
  let pthreadStarts = 0;
  worker.addEventListener('message', e => {
    if (e.data?.control === 'pthread-created') {
      pthreadWorkers++;
      e.stopImmediatePropagation();
    } else if (e.data?.control === 'pthread-start') {
      pthreadStarts++;
      e.stopImmediatePropagation();
    }
  });
  const db = new AsyncDuckDB(new VoidLogger(), worker);
  try {
    console.info('starting native threads control');
    await db.instantiate(new URL('/upstream/duckdb-threads.wasm', location.href).href,
      null);
    console.info('native threads control instantiated');
    await db.open({maximumThreads:2});
    const c = await db.connect();
    try {
      console.info('native threads control connected');
      const checks = await checkBaseQueries(c);
      console.info('native threads basic SQL passed');
      await c.query('SET threads=2');
      const threads = Number((await c.query("SELECT current_setting('threads') AS n")).get(0).n);
      if (threads !== 2) throw new Error('threads setting is ' + threads);
      const work = 'SELECT sum(i % 97)::BIGINT AS total FROM range(8000000) t(i)';
      const total = (await c.query(work)).get(0).total;
      if (total !== 383999175n) throw new Error('unexpected control aggregate: ' + total);
      return {ok:true, version:await db.getVersion(), checks, threads, total:String(total), pthreadWorkers, pthreadStarts};
    } finally { await c.close(); }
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
  globalThis.outcome = await (new URL(location.href).searchParams.get('mode') === 'threads'
    ? threadsControl() : generatedBase());
} catch (e) {
  globalThis.outcome = {ok:false, error:String(e), stack:e?.stack};
}
document.body.textContent = JSON.stringify(globalThis.outcome, null, 2);
