// Pinned real-world Wasm fixtures for Phase 20.
//
// Binaries are never committed: `fetch` downloads into a cache directory
// (default .local/phase20-a/fixtures) and verifies the pinned SHA-256 before
// the benchmark runner is allowed to use them. `verify` re-checks an existing
// cache without touching the network.
//
// Usage:
//   node tools/phase20/fixtures.mjs fetch [--cache <dir>]
//   node tools/phase20/fixtures.mjs verify [--cache <dir>]
//   node tools/phase20/fixtures.mjs manifest
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

export const FIXTURES = {
  'duckdb-base': {
    kind: 'npm-wasm',
    package: '@duckdb/duckdb-wasm',
    version: '1.33.1-dev128.0',
    license: 'MIT',
    source: 'https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-1.33.1-dev128.0.tgz',
    tarball_sha512_base64: 'XiDStGvwCWes6WOrHwfXQhB2as83hSvqk372GaYaYbTezH+X1Yr7TfSBJBh02MXKbGoLP8bFqhtP/868x52CGQ==',
    member: 'dist/duckdb-base.wasm',
    cache_name: 'duckdb-base.wasm',
    bytes: 33733211,
    sha256: '76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119',
    note: 'DuckDB-Wasm base engine used by tools/duckdb_legacy_eh/run-sql.sh; legacy EH is required.',
  },
  'duckdb-threads': {
    kind: 'npm-wasm',
    package: '@duckdb/duckdb-wasm',
    version: '1.33.1-dev128.0',
    license: 'MIT',
    source: 'https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-1.33.1-dev128.0.tgz',
    tarball_sha512_base64: 'XiDStGvwCWes6WOrHwfXQhB2as83hSvqk372GaYaYbTezH+X1Yr7TfSBJBh02MXKbGoLP8bFqhtP/868x52CGQ==',
    member: 'dist/duckdb-threads.wasm',
    cache_name: 'duckdb-threads.wasm',
    bytes: 33748435,
    sha256: 'a5d97cd38500219dcd2b446d29c37988193103c93944441a2714d8c663facee3',
    note: 'Threaded sibling, fetched for inventory only; SQL benchmark uses base.',
  },
  sqlite3: {
    kind: 'http',
    package: '@sqlite.org/sqlite-wasm',
    version: '3.55.0-build1',
    license: 'Apache-2.0 (npm package); SQLite itself is public domain',
    source: 'https://unpkg.com/@sqlite.org/sqlite-wasm@3.55.0-build1/dist/sqlite3.wasm',
    cache_name: 'sqlite3.wasm',
    bytes: 909466,
    sha256: '179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5',
    note: 'Same version as tools/icall_survey/fetch_fixtures.sh and tools/build_example.',
  },
  'unkernel-up': {
    kind: 'http',
    package: 'unkernel',
    version: 'v0.3.0-261211-8c60aa6',
    license: 'GPL-2.0-or-later (unkernel); bundled Linux 7.3 GPL-2.0 and BusyBox GPL-2.0; see THIRD-PARTY.md',
    source: 'https://github.com/pithings/unkernel/releases/download/v0.3.0-261211-8c60aa6/unkernel-up.wasm',
    cache_name: 'unkernel-up.wasm',
    bytes: 11081691,
    sha256: '00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69',
    extra_sources: {
      'THIRD-PARTY.md':
        'https://github.com/pithings/unkernel/releases/download/v0.3.0-261211-8c60aa6/THIRD-PARTY.md',
    },
    note: 'Referenced by examples/unkernel_boot/README.md as unkernel-up.wasm; upstream repository is pithings/unkernel.',
  },
}

export function fixtureDir(cacheDir) {
  return resolve(cacheDir)
}

export function fixturePath(cacheDir, name) {
  const f = FIXTURES[name]
  if (!f) throw new Error(`unknown fixture: ${name}`)
  return join(fixtureDir(cacheDir), f.cache_name)
}

export function verifyBuffer(buf, fixture) {
  const digest = createHash('sha256').update(buf).digest('hex')
  return {
    ok: digest === fixture.sha256 && buf.length === fixture.bytes,
    sha256: digest,
    bytes: buf.length,
    expected_sha256: fixture.sha256,
    expected_bytes: fixture.bytes,
  }
}

export function verifyFixture(cacheDir, name) {
  const f = FIXTURES[name]
  if (!f) throw new Error(`unknown fixture: ${name}`)
  const path = fixturePath(cacheDir, name)
  if (!existsSync(path)) return { name, path, present: false, ok: false }
  return { name, path, present: true, ...verifyBuffer(readFileSync(path), f) }
}

function run(cmd, args, opts = {}) {
  return execFileSync(cmd, args, { stdio: ['ignore', 'pipe', 'inherit'], maxBuffer: 64 * 1024 * 1024, ...opts })
}

function download(url, dest) {
  mkdirSync(dirname(dest), { recursive: true })
  run('curl', ['-fsSL', '--max-time', '300', url, '-o', dest])
}

export function fetchFixture(cacheDir, name) {
  const f = FIXTURES[name]
  if (!f) throw new Error(`unknown fixture: ${name}`)
  const dir = fixtureDir(cacheDir)
  mkdirSync(dir, { recursive: true })
  const dest = fixturePath(cacheDir, name)
  if (existsSync(dest) && verifyFixture(cacheDir, name).ok) return { name, path: dest, cached: true, ...verifyFixture(cacheDir, name) }
  if (f.kind === 'http') {
    download(f.source, dest)
    for (const [file, url] of Object.entries(f.extra_sources ?? {})) {
      const p = join(dir, file)
      if (!existsSync(p)) download(url, p)
    }
  } else if (f.kind === 'npm-wasm') {
    const tgz = join(dir, `duckdb-wasm-${f.version}.tgz`)
    if (!existsSync(tgz)) download(f.source, tgz)
    const actual = createHash('sha512').update(readFileSync(tgz)).digest('base64')
    if (actual !== f.tarball_sha512_base64) {
      throw new Error(`tarball sha512 mismatch for ${f.package}@${f.version}: ${actual}`)
    }
    const out = run('tar', ['-xOzf', tgz, `package/${f.member}`], { maxBuffer: 128 * 1024 * 1024 })
    writeFileSync(dest, out)
  } else {
    throw new Error(`unknown fixture kind: ${f.kind}`)
  }
  const v = verifyFixture(cacheDir, name)
  if (!v.ok) throw new Error(`fixture verification failed for ${name}: got ${v.sha256} (${v.bytes} bytes), expected ${v.expected_sha256} (${v.expected_bytes} bytes)`)
  return { name, path: dest, cached: false, ...v }
}

export function manifest() {
  return Object.fromEntries(
    Object.entries(FIXTURES).map(([k, v]) => [
      k,
      {
        package: v.package,
        version: v.version,
        license: v.license,
        source: v.source,
        bytes: v.bytes,
        sha256: v.sha256,
        note: v.note,
      },
    ]),
  )
}

function parseArgs(argv) {
  const opts = { command: argv[0] ?? 'verify', cache: '.local/phase20-a/fixtures', names: [] }
  for (let i = 1; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--cache') opts.cache = argv[++i]
    else if (a.startsWith('-')) throw new Error(`unknown argument: ${a}`)
    else opts.names.push(a)
  }
  if (!['fetch', 'verify', 'manifest'].includes(opts.command)) throw new Error(`unknown command: ${opts.command}`)
  return opts
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const opts = parseArgs(process.argv.slice(2))
  const names = opts.names.length ? opts.names : Object.keys(FIXTURES)
  if (opts.command === 'manifest') {
    console.log(JSON.stringify(manifest(), null, 2))
  } else if (opts.command === 'fetch') {
    for (const name of names) {
      const r = fetchFixture(opts.cache, name)
      console.log(`${r.ok ? 'PASS' : 'FAIL'} ${name} ${r.cached ? '(cached)' : '(fetched)'} ${r.bytes} bytes sha256=${r.sha256}`)
    }
  } else {
    let failed = 0
    for (const name of names) {
      const r = verifyFixture(opts.cache, name)
      console.log(`${r.ok ? 'PASS' : 'FAIL'} ${name} present=${r.present} ${r.bytes ?? 0} bytes sha256=${r.sha256 ?? '-'}`)
      if (!r.ok) failed++
    }
    process.exit(failed ? 1 : 0)
  }
}
