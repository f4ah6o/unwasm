// Experimental, dedicated Chromium worker. The pinned host retains its
// Emscripten lifecycle, but its metadata-only engine handoff is fulfilled by
// split JS. The same entrypoint is used in the parent and em-pthread workers.
const pending = [];
function queue(e) {
  pending.push({data:e.data, ports:e.ports, origin:e.origin, lastEventId:e.lastEventId});
  e.stopImmediatePropagation();
}
self.addEventListener('message', queue);
const nativeWorker = self.Worker;
const nativeInstance = WebAssembly.Instance;
const nativeCompile = WebAssembly.compile;
const nativeStreaming = WebAssembly.instantiateStreaming;
const nativeInstantiate = WebAssembly.instantiate;
const isChild = self.name === 'em-pthread';
const role = isChild ? 'pthread' : 'main worker';
console.info(role, 'loading converted engine');
const emit = (control, extra={}) => self.postMessage({control, ...extra});
function failed(error) {
  emit('generated-failure', {error:String(error), stack:error?.stack});
}
self.addEventListener('unhandledrejection', e => failed(e.reason));
self.Worker = class extends nativeWorker {
  constructor(url, options) {
    super(url, options);
    if (options?.name !== 'em-pthread') return;
    emit('pthread-created');
    this.addEventListener('message', e => {
      if (e.data?.control === 'generated-pthread' || e.data?.control === 'generated-failure') {
        e.stopImmediatePropagation();
        self.postMessage(e.data);
      }
    });
  }
  postMessage(msg, transfer) {
    if (msg?.cmd === 2 && Number.isInteger(msg.pthread_ptr)) {
      emit('pthread-start');
      console.info(role, 'dispatching pthread entry', msg.start_routine);
    }
    return transfer === undefined ? super.postMessage(msg) : super.postMessage(msg, transfer);
  }
};
async function start() {
  async function asset(name, method) {
    const res = await fetch('/meta/' + name);
    if (!res.ok) throw new Error(name + ': HTTP ' + res.status);
    return res[method]();
  }
  const [core, chunks, meta, info, bin] = await Promise.all([
    import('./emscripten-core.mjs'), import('/split/index.mjs'),
    asset('w2m_meta.json','json'), asset('descriptor.json','json'), asset('data.bin','arrayBuffer'),
  ]);
  console.info(role, 'loaded split JS and metadata');
  const engine = core.makeDuckDbEngine({...info, signatures:new Map(info.signatures)},
    meta, new Uint8Array(bin), chunks.registerAll);
  const matches = (a, b) => a.length === b.length && a.every((value,i) => value === b[i]);
  function isCarrier(module) {
    if (!(module instanceof WebAssembly.Module) || WebAssembly.Module.exports(module).length !== 0 ||
        WebAssembly.Module.imports(module).length !== 0) return false;
    const sections = WebAssembly.Module.customSections(module, 'dylink.0');
    return sections.length === 1 && matches(new Uint8Array(sections[0]), info.dylink);
  }
  function converted(module, imports) {
    if (!isCarrier(module)) throw new Error('not the pinned metadata-only carrier');
    console.info(role, 'running guest start');
    const instance = engine.instantiate(imports).instance;
    console.info(role, 'guest started');
    emit(isChild ? 'generated-pthread' : 'generated-main');
    return instance;
  }
  // The regular browser binding instantiates streaming bytes. The pthread
  // entrypoint uses a synchronous Instance constructor on the cloned carrier.
  WebAssembly.instantiateStreaming = async (res, imports) => {
    res = await res;
    if (res.headers.get('x-w2m-carrier') !== 'duckdb-dev128-threads') return nativeStreaming(res, imports);
    const bytes = new Uint8Array(await res.arrayBuffer());
    if (!matches(bytes, engine.metadataBytes)) throw new Error('unexpected carrier bytes');
    const module = await nativeCompile(bytes);
    return {instance:converted(module, imports), module};
  };
  WebAssembly.instantiate = async (input, imports) => {
    if (isCarrier(input)) return converted(input, imports);
    return nativeInstantiate(input, imports);
  };
  WebAssembly.Instance = new Proxy(nativeInstance, {
    construct(target, args) {
      return isCarrier(args[0]) ? converted(args[0], args[1]) : Reflect.construct(target,args);
    }
  });
  importScripts('/upstream/duckdb-browser-threads-converted-host.worker.js');
  console.info(role, 'official host installed', pending.length, 'queued messages');
  self.removeEventListener('message', queue);
  for (const message of pending) self.dispatchEvent(new MessageEvent('message', message));
}
start().catch(failed);
