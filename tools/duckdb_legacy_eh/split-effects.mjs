// MoonBit RC2 split ESM lowering for functions with a typed raise effect.
// Each chunk links independently, so use structural tags, not instanceof
// against separately emitted constructors. The fixture verifies this ABI.
const SPLIT_OK_VOID = Object.freeze({$tag: 1, _0: undefined});
export const splitOk = value => value === undefined ? SPLIT_OK_VOID : {$tag: 1, _0: value};
export const splitErr = exception => ({$tag: 0, _0: exception});
export function unwrapSplit(result, toError) {
  if (result !== null && typeof result === 'object') {
    const tag = result.$tag;
    if (tag === 1 && '_0' in result) return result._0;
    if (tag === 0 && '_0' in result) throw toError(result._0);
  }
  throw new TypeError('generated JS violated the MoonBit RC2 raising-function ABI');
}

export function wrapWasmException(
  error,
  wasmTags,
  runtimeTags,
  { allowPureJs = false, isPureJsException = null } = {},
) {
  const isNativeWasmExc =
    typeof WebAssembly !== 'undefined' &&
    typeof WebAssembly.Exception === 'function' &&
    error instanceof WebAssembly.Exception;
  const isPureJsExc =
    allowPureJs === true &&
    !isNativeWasmExc &&
    error !== null &&
    typeof error === 'object' &&
    (typeof isPureJsException === 'function'
      ? isPureJsException(error) === true
      : typeof error.is === 'function' && typeof error.getArg === 'function');
  if (!isNativeWasmExc && !isPureJsExc) throw error;
  const index = wasmTags.findIndex(tag => error.is(tag));
  if (index < 0) throw error;
  return splitErr({
    $tag: 0,
    _0: runtimeTags[index],
    _1: {buf: [{$tag: 0, _0: error.getArg(wasmTags[index], 0)}], len: 1},
    _2: 0,
  });
}

export function unwrapWasmException(error, wasmTags, runtimeTags, createException = null) {
  const idx = error?._0?.index;
  if (!Number.isInteger(idx) || !wasmTags[idx] ||
      error._0.identity !== runtimeTags[idx].identity || error._2 !== 0 ||
      error._1?.len !== 1 || error._1.buf[0]?.$tag !== 0) {
    return new TypeError('unsupported escaping DuckDB guest exception');
  }
  if (typeof createException === 'function') {
    return createException(wasmTags[idx], [error._1.buf[0]._0]);
  }
  if (typeof WebAssembly !== 'undefined' && typeof WebAssembly.Exception === 'function') {
    return new WebAssembly.Exception(wasmTags[idx], [error._1.buf[0]._0]);
  }
  return new TypeError('cannot construct escaping exception without WebAssembly.Exception or createException adapter');
}
