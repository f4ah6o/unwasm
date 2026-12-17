# Pure MoonBit SQLite (`unwasm` example)

Transpiles the official `@sqlite.org/sqlite-wasm` (`dist/sqlite3.wasm`, 889 KB, 2,742 functions) via `unwasm --inline-data` into a 100% Pure MoonBit SQLite engine with **0 C FFI** and **0 Wasm runtime**, supporting:

- **Full SQLite SQL Engine**: CRUD, UTF-8, `BLOB`, transactions (`BEGIN`/`COMMIT`/`ROLLBACK`), CTE (`WITH RECURSIVE`), window functions, JSON1 (`json_extract`), FTS5 full-text search, and `datetime(...)`.
- **Prepared Statements & Parameter Binding**: `Database::prepare`, `Statement::bind` / `bind_all` / `bind_named` (`:name` / `@name` / `$name`), `reset` / `clear_bindings`, plus one-shot `Database::exec_with` / `query_with`.
- **Binary `.db` Serialization (`sqlite3_serialize` / `sqlite3_deserialize`)**: Export any in-memory database to standard `"SQLite format 3\0"` `Bytes` (`Database::serialize`) and open/restore `.db` bytes in a fresh instance (`Sqlite::open_bytes` / `Database::deserialize`, with optional `read_only=true`).
- **Minimal Pure MoonBit Emscripten/WASI Host Shim**: 36 imported functions shimmed in Pure MoonBit (`emscripten_resize_heap` backed by `@rt.Memory::grow`, UTC `_localtime_js`/`_tzset_js`, monotonic clocks, and minimal syscall stubs).
- **Snapshot / Restore (`Sqlite::snapshot` / `Sqlite::restore`)**: Instant in-memory VM state snapshotting and rollback via `@boot.Module::snapshot` / `restore`.

## Build & Test (all 4 targets: `wasm`, `wasm-gc`, `js`, `native`)

Requires only `curl` and `moon` (no C compiler or Emscripten SDK needed).

```bash
moon run tools/build_example -- sqlite /tmp/sqlite_pure
```

To use a local `sqlite3.wasm` binary instead of downloading from unpkg:

```bash
SQLITE_WASM=/path/to/sqlite3.wasm moon run tools/build_example -- sqlite /tmp/sqlite_pure
```

## API

```moonbit
let sqlite = @sqlite.Sqlite::new().unwrap()
let db = sqlite.open().unwrap()
let _ = db.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT);")
let _ = db.exec_with("INSERT INTO users (name) VALUES (?);", [@sqlite.Value::Text("Alice")])
let res = db.query_with("SELECT id, name FROM users WHERE name = ?;", [@sqlite.Value::Text("Alice")]).unwrap()

// Export as standard SQLite 3 binary file bytes and reload in another instance
let raw_db = db.serialize().unwrap()
let db2 = sqlite.open_bytes(raw_db).unwrap()
```
