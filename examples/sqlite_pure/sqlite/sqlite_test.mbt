///|
test "sqlite version and basic CRUD" {
  let sqlite = @sqlite.Sqlite::new().unwrap()
  let ver = sqlite.version()
  assert_true(ver.has_prefix("3."))

  let db = sqlite.open().unwrap()
  assert_true(
    db.exec(
      "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, score REAL, bio TEXT, raw BLOB);",
    )
    is Ok(_),
  )
  assert_true(
    db.exec(
      "INSERT INTO users (name, score, bio, raw) VALUES ('Alice', 95.5, 'MoonBit', X'DEADBEEF00FF'), ('Bob', 88.0, NULL, NULL), ('太郎', 100.25, '日本語テスト', X'010203');",
    )
    is Ok(_),
  )

  let res = db
    .query("SELECT id, name, score, bio, raw FROM users ORDER BY id;")
    .unwrap()
  assert_eq(res.columns, ["id", "name", "score", "bio", "raw"])
  assert_eq(res.rows.length(), 3)
  assert_eq(res.rows[0], [
    @sqlite.Value::Int(1L),
    @sqlite.Value::Text("Alice"),
    @sqlite.Value::Float(95.5),
    @sqlite.Value::Text("MoonBit"),
    @sqlite.Value::Blob(b"\xde\xad\xbe\xef\x00\xff"),
  ])
  assert_eq(res.rows[1], [
    @sqlite.Value::Int(2L),
    @sqlite.Value::Text("Bob"),
    @sqlite.Value::Float(88.0),
    @sqlite.Value::Null,
    @sqlite.Value::Null,
  ])
  assert_eq(res.rows[2], [
    @sqlite.Value::Int(3L),
    @sqlite.Value::Text("太郎"),
    @sqlite.Value::Float(100.25),
    @sqlite.Value::Text("日本語テスト"),
    @sqlite.Value::Blob(b"\x01\x02\x03"),
  ])
  db.close()
}

///|
test "sqlite prepared statements, positional/named binds, and reuse" {
  let sqlite = @sqlite.Sqlite::new().unwrap()
  let db = sqlite.open().unwrap()
  assert_true(
    db.exec(
      "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT, weight REAL, tag TEXT, data BLOB);",
    )
    is Ok(_),
  )

  // Positional bind via exec_with (including SQL-injection-like text & empty blob)
  assert_true(
    db.exec_with(
      "INSERT INTO items (label, weight, tag, data) VALUES (?, ?, ?, ?);",
      [
        @sqlite.Value::Text("O'Reilly'; DROP TABLE items; --"),
        @sqlite.Value::Float(1.25),
        @sqlite.Value::Null,
        @sqlite.Value::Blob(b""),
      ],
    )
    is Ok(_),
  )
  assert_eq(db.last_insert_rowid(), 1L)

  // Reusable prepared statement with named parameters
  let ins = db
    .prepare(
      "INSERT INTO items (label, weight, tag, data) VALUES (:label, :weight, :tag, :data);",
    )
    .unwrap()
  assert_true(ins.bind_named(":label", @sqlite.Value::Text("抹茶")) is Ok(_))
  assert_true(ins.bind_named(":weight", @sqlite.Value::Float(2.5)) is Ok(_))
  assert_true(ins.bind_named(":tag", @sqlite.Value::Text("tea")) is Ok(_))
  assert_true(
    ins.bind_named(":data", @sqlite.Value::Blob(b"\x00\xff\x10")) is Ok(_),
  )
  assert_true(ins.exec() is Ok(_))
  assert_eq(db.last_insert_rowid(), 2L)

  // Reuse same statement with different values
  assert_true(ins.clear_bindings() is Ok(_))
  assert_true(
    ins.bind_named(":label", @sqlite.Value::Text("焙じ茶")) is Ok(_),
  )
  assert_true(ins.bind_named(":weight", @sqlite.Value::Float(3.0)) is Ok(_))
  assert_true(ins.bind_named(":tag", @sqlite.Value::Text("tea")) is Ok(_))
  assert_true(ins.bind_named(":data", @sqlite.Value::Null) is Ok(_))
  assert_true(ins.exec() is Ok(_))
  ins.finalize()

  let q = db
    .query_with(
      "SELECT id, label, weight, tag, data FROM items WHERE id = ? OR tag = ? ORDER BY id;",
      [@sqlite.Value::Int(1L), @sqlite.Value::Text("tea")],
    )
    .unwrap()
  assert_eq(q.rows.length(), 3)
  assert_eq(q.rows[0], [
    @sqlite.Value::Int(1L),
    @sqlite.Value::Text("O'Reilly'; DROP TABLE items; --"),
    @sqlite.Value::Float(1.25),
    @sqlite.Value::Null,
    @sqlite.Value::Blob(b""),
  ])
  assert_eq(q.rows[1], [
    @sqlite.Value::Int(2L),
    @sqlite.Value::Text("抹茶"),
    @sqlite.Value::Float(2.5),
    @sqlite.Value::Text("tea"),
    @sqlite.Value::Blob(b"\x00\xff\x10"),
  ])
  assert_eq(q.rows[2], [
    @sqlite.Value::Int(3L),
    @sqlite.Value::Text("焙じ茶"),
    @sqlite.Value::Float(3.0),
    @sqlite.Value::Text("tea"),
    @sqlite.Value::Null,
  ])
  db.close()
}

///|
test "sqlite serialize and deserialize binary .db round-trip" {
  let sqlite1 = @sqlite.Sqlite::new().unwrap()
  let db1 = sqlite1.open().unwrap()
  assert_true(
    db1.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);") is Ok(_),
  )
  assert_true(
    db1.exec_with("INSERT INTO notes (body) VALUES (?);", [
      @sqlite.Value::Text("persisted in sqlite3 format"),
    ])
    is Ok(_),
  )

  let db_bytes = db1.serialize().unwrap()
  // Standard SQLite 3 file header: "SQLite format 3\0"
  assert_true(db_bytes.length() >= 4096)
  assert_eq(db_bytes[0], b'S')
  assert_eq(db_bytes[1], b'Q')
  assert_eq(db_bytes[2], b'L')
  assert_eq(db_bytes[3], b'i')
  assert_eq(db_bytes[4], b't')
  assert_eq(db_bytes[5], b'e')
  assert_eq(db_bytes[15], b'\x00')
  db1.close()

  // Load serialized .db bytes into a brand-new Sqlite instance
  let sqlite2 = @sqlite.Sqlite::new().unwrap()
  let db2 = sqlite2.open_bytes(db_bytes).unwrap()
  let res = db2.query("SELECT id, body FROM notes;").unwrap()
  assert_eq(res.rows, [
    [@sqlite.Value::Int(1L), @sqlite.Value::Text("persisted in sqlite3 format")],
  ])
  // Resizable: can continue mutating the deserialized DB
  assert_true(
    db2.exec_with("INSERT INTO notes (body) VALUES (?);", [
      @sqlite.Value::Text("added after deserialize"),
    ])
    is Ok(_),
  )
  assert_eq(db2.query("SELECT count(*) FROM notes;").unwrap().rows, [
    [@sqlite.Value::Int(2L)],
  ])
  db2.close()

  // Read-only deserialize rejects writes
  let ro = sqlite2.open_bytes(db_bytes, read_only=true).unwrap()
  assert_true(ro.exec("INSERT INTO notes (body) VALUES ('fail');") is Err(_))
  ro.close()
}

///|
test "sqlite CTE, JSON1, window functions, and transactions" {
  let sqlite = @sqlite.Sqlite::new().unwrap()
  let db = sqlite.open().unwrap()
  assert_true(db.exec("CREATE TABLE t (k TEXT, v INTEGER);") is Ok(_))
  assert_true(
    db.exec("BEGIN; INSERT INTO t VALUES ('a', 10), ('b', 20); ROLLBACK;")
    is Ok(_),
  )
  let after_rb = db.query("SELECT count(*) FROM t;").unwrap()
  assert_eq(after_rb.rows, [[@sqlite.Value::Int(0L)]])

  assert_true(
    db.exec(
      "BEGIN; INSERT INTO t VALUES ('a', 10), ('b', 20), ('c', 30); COMMIT;",
    )
    is Ok(_),
  )
  let res = db
    .query(
      "WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x < 10) SELECT count(*), sum(x), json_extract('{\"lang\":\"MoonBit\"}', '$.lang') FROM cnt;",
    )
    .unwrap()
  assert_eq(res.rows, [
    [
      @sqlite.Value::Int(10L),
      @sqlite.Value::Int(55L),
      @sqlite.Value::Text("MoonBit"),
    ],
  ])

  let win = db
    .query("SELECT k, sum(v) OVER (ORDER BY v) AS running FROM t ORDER BY v;")
    .unwrap()
  assert_eq(win.rows, [
    [@sqlite.Value::Text("a"), @sqlite.Value::Int(10L)],
    [@sqlite.Value::Text("b"), @sqlite.Value::Int(30L)],
    [@sqlite.Value::Text("c"), @sqlite.Value::Int(60L)],
  ])
  db.close()
}

///|
test "sqlite FTS5 and datetime" {
  let sqlite = @sqlite.Sqlite::new().unwrap()
  let db = sqlite.open().unwrap()
  assert_true(
    db.exec(
      "CREATE VIRTUAL TABLE docs USING fts5(title, body); INSERT INTO docs VALUES ('unwasm', 'Pure MoonBit transpiler for WebAssembly'); INSERT INTO docs VALUES ('sqlite', 'Embedded SQL database engine');",
    )
    is Ok(_),
  )
  let res = db
    .query("SELECT title FROM docs WHERE docs MATCH 'MoonBit';")
    .unwrap()
  assert_eq(res.rows, [[@sqlite.Value::Text("unwasm")]])
  let dt = db.query("SELECT datetime('now');").unwrap()
  assert_eq(dt.rows.length(), 1)
  db.close()
}

///|
test "sqlite heap growth via emscripten_resize_heap" {
  let sqlite = @sqlite.Sqlite::new().unwrap()
  let db = sqlite.open().unwrap()
  assert_true(
    db.exec("CREATE TABLE big (id INTEGER PRIMARY KEY, payload TEXT);") is Ok(_),
  )
  assert_true(
    db.exec(
      "WITH RECURSIVE r(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM r WHERE n < 5000) INSERT INTO big SELECT n, printf('row-%06d-%s', n, hex(zeroblob(512))) FROM r;",
    )
    is Ok(_),
  )
  let res = db.query("SELECT count(*), sum(length(payload)) FROM big;").unwrap()
  assert_eq(res.rows, [
    [@sqlite.Value::Int(5000L), @sqlite.Value::Int(5175000L)],
  ])
  db.close()
}

///|
test "sqlite snapshot and time-travel restore" {
  let sqlite = @sqlite.Sqlite::new().unwrap()
  let db = sqlite.open().unwrap()
  assert_true(
    db.exec("CREATE TABLE kv (k TEXT PRIMARY KEY, v INTEGER);") is Ok(_),
  )
  assert_true(db.exec("INSERT INTO kv VALUES ('a', 1);") is Ok(_))
  assert_eq(db.changes(), 1)

  let snap = sqlite.snapshot()
  assert_true(db.exec("INSERT INTO kv VALUES ('b', 2), ('c', 3);") is Ok(_))
  assert_eq(db.query("SELECT count(*) FROM kv;").unwrap().rows, [
    [@sqlite.Value::Int(3L)],
  ])

  sqlite.restore(snap)
  assert_eq(db.query("SELECT count(*) FROM kv;").unwrap().rows, [
    [@sqlite.Value::Int(1L)],
  ])
  db.close()
}
