// The DuckDB browser bridge never reads codegen-analysis tables. Keep the
// full metadata next to the generated project, but don't ship it to Workers.
export function browserMeta(meta) {
  const fields = [
    'schema','legacyExceptions','memShared','startCall','memInitial','memMax','dataWrites',
    'funcPacked','table0','globalsInit','sigLengths','imports','exportsFn','exportsGlobal',
  ];
  return Object.fromEntries(fields.map(key => {
    if (!Object.hasOwn(meta,key)) throw new Error('generated metadata is missing '+key);
    return [key,meta[key]];
  }));
}
