// Separate positive control using the official Wasm engine. Count actual
// nested pthread Worker constructions, not just the availability of SAB.
const RealWorker = self.Worker;
self.Worker = class extends RealWorker {
  constructor(url, options) {
    super(url, options);
    if (options?.name === 'em-pthread') {
      self.postMessage({control:'pthread-created'});
    }
  }
  postMessage(msg, transfer) {
    // dev128's pinned Emscripten message ABI: cmd 2 dispatches a pthread entry.
    if (msg?.cmd === 2 && Number.isInteger(msg.pthread_ptr)) {
      self.postMessage({control:'pthread-start'});
    }
    if (transfer === undefined) return super.postMessage(msg);
    return super.postMessage(msg, transfer);
  }
};
importScripts('/upstream/duckdb-browser-threads.worker.js');
