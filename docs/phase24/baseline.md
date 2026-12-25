# Phase 24 Baseline (`78fa86154a4b16d8f8387229297c51711d2523c6`)

- **Base commit**: `78fa86154a4b16d8f8387229297c51711d2523c6` (PR #112 squash-merge, CI 5/5 PASS)
- **Toolchain**: `moon 0.1.20261207`, `moonc v1.0.0-rc2+ca74ebe6d`, Node `v18.20.4` (local) / Node `v24` (CI)
- **Environment**: Linux `6.12.105+` x86_64, 2 logical CPUs, `7.8 GiB` RAM, `/dev/shm` `2.0G` free

## Fixtures

| Fixture | Bytes | SHA-256 |
| :--- | ---: | :--- |
| `duckdb-base.wasm` | 33,733,211 | `76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119` |
| `unkernel-up.wasm` | 11,081,691 | `00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69` |
| `sqlite3.wasm` | 909,466 | `179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5` |

## Phase 23 Measured Reference (PR #112)

| Workload | Wall (ms) | Peak RSS (MB) | Gen Size (bytes) |
| :--- | ---: | ---: | ---: |
| `duckdb-base.wasm` | 148,549.3 | 688.7 | 978,438,084 |
| `unkernel-up.wasm` | 39,762.4 | 300.7 | 199,958,166 |
| `sqlite3.wasm` | 6,844.7 | 80.3 | 32,162,942 |
