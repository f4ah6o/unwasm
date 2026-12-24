# Phase 22 — Benchmark Integrity (R22-03 .. R22-06)

## R22-03: Unified Stage Hash Contract

`tools/phase20/manifest.mjs` now defines a single source of truth `STAGE_CONTRACTS` keyed by stage name (`transpile`, `moon-build`, `split-esm`), and bumps `MANIFEST_SCHEMA` to `unwasm-phase22-stage-manifest-v2` (explicitly rejecting older v1 manifests):

| Stage | Included Files | Excluded Files | Required Artifacts |
|---|---|---|---|
| `transpile` | All generated files except `.git`, `.DS_Store`, `target`, `_build`, `.log`, `.tmp` | Logs, temp files, VCS metadata | `moon.mod.json` (or `moon.mod`), `boot/boot.mbt` (or contract-verified required set) |
| `moon-build` | `.core`, `.js`, `.wasm` | `.mi`, `.mbti`, `.d.ts`, debug info, `.log`, `.tmp`, source maps | Target build output (`.js` / `.wasm` / `.core` as defined by contract) |
| `split-esm` | `.mjs`, `.js`, `.wasm`, `.json` | `.log`, `.tmp`, `.map` | Entry module & chunk manifest |

Both `writeStageManifest` and `verifyStageManifest` resolve the filter predicate and required artifacts exclusively through `getStageContract(stage)` — no duplicate anonymous predicates exist in `duckdb.mjs` or `manifest.mjs`.

## R22-04: Incomplete Manifest Rejection

- `validateManifestStructure(manifest, contract)` strictly validates `schema`, `stage`, `status === 'complete'`, `source`, `input`, `compiler`, `config`, `dependencies`, and `artifacts`.
- `artifacts.tree_sha256` is mandatory (64-char hex); missing or malformed values are rejected unconditionally.
- `hashDirectoryTree` fails fast if any contract-required artifact is missing, preventing silent omission and preventing `status: 'complete'` from ever being written for a partial build.
- Required files are enforced from `STAGE_CONTRACTS` (not blindly trusted from the manifest's own `required_files` array).
- Upstream manifest hashes (`dependencies`) are verified; cached timing provenance must match the verified manifest.
- In `--strict-reuse` mode, any violation fails immediately with a specific reason code; in normal reuse mode, execution re-runs from the invalidated stage.

## R22-05: Deterministic Streaming Source Identity

- `sha256File` in `tools/phase20/lib.mjs` was upgraded to 64 KiB chunked streaming (`fs.openSync` / `fs.readSync`) so large files are never loaded wholesale into memory.
- `collectSourceIdentity(repoDir, { excludePaths })` uses NUL-delimited Git commands (`git status --porcelain=v1 -z -uall`, `git rev-parse HEAD`, `git diff --cached`, etc.) to handle spaces, Unicode (including Japanese), and newlines in paths.
- Tracked, staged, unstaged, untracked, and binary file changes are all hashed by streaming content (sorted lexicographically for deterministic ordering).
- Paths under `excludePaths` (such as `workDir` and `cache` in `duckdb.mjs`) are excluded to prevent benchmark outputs from self-invalidating the source fingerprint.
- If Git fails or the directory is not a Git repository, `collectSourceIdentity` never reports `clean`: it sets `reusable: false` and records `reason` so reuse is blocked while fresh runs remain traceable.

## R22-06: Race-Free Benchmark Lock

`acquireBenchLock(workDir, options)` replaces the racy `read -> unlink -> create` sequence with:

1. **Unique Ownership Token**: Each acquisition writes `{ pid, hostname, token: randomUUID(), created_at, started_at }` to a unique temp file and claims `bench.lock` via atomic `fs.linkSync` (POSIX hard link).
2. **Token-Verified Release**: `release()` reads `bench.lock`, verifies `parsed.token === ownToken`, and unlinks only if it still owns the lock.
3. **Serialized Stale Recovery**: Before recovering a dead/stale lock, a contender acquires a separate atomic `.recover` mutex (`O_CREAT | O_EXCL`), re-reads `bench.lock`, checks hostname match and PID liveness (rejecting cross-host locks or unverified PID-reuse/corrupt states with explicit manual recovery instructions), and unlinks only when the token matches the verified stale lock.
4. **Multi-Process Verification**: `tools/phase20/manifest.test.mjs` spawns 8 real Node.js worker processes synchronized via a `.ready-N`/`.go` file barrier against a pre-seeded stale lock and verifies `maxConcurrent === 1` across all execution intervals.
