# Plan 517: `ST-8b` Pure RX/ZX `std:csv` (`simdcsv`) Integration, Parity Tests & Isolated Benchmark

- **Goal**: Migrate `ST-8a`'s two-stage 64-byte `simdcsv` algorithm (`skills/simd-toolchain-benchmark/zsimd/src/csv.zig`) into `packages/std/src/csv/` as pure RX/ZX `std:csv`, verify 100% RFC 4180 differential parity against `zsimd.csv` (SIMD & scalar) plus RX two-stage E2E execution, and reach `>= 94.0%` (`<= 6%` tolerance) isolated throughput vs same-machine `zsimd.csv` across `csv_numeric_1mb`, `csv_quoted_1mb`, and `csv_wide_1mb` (`index` & `parse`).
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).

## Track & Verification Checklist

- [x] **Track A (`packages/std/modules.json`, `packages/std/src/csv/{const,model,index_csv,index}.zx`) — `std:csv` Registration & Stage 1**:
    - [x] Registered `"std:csv"` (`"kind": "source"`, `"root": "src/csv"`, `"entry": "src/csv/index.zx"`) in `packages/std/modules.json`.
    - [x] Defined `const.zx`, `model.zx`, and `index.zx` exports matching the shared `std:csv` contract (keeping `default_delimiter`/`default_quote` scalar exports per ZX closed-scalar `export const` rules).
    - [x] Implemented 64-byte SIMD `indexCsv` in `index_csv.zx` (`unchecked_load16` trigger, `simd.boolMaskBulk64`, `simd.prefixXor64`, zero-quote fast skip, cross-block/tail `pending_cr`, `UnclosedQuote` & `InputTooLarge`).
- [x] **Track B (`packages/std/src/csv/{parse_unquoted,parse_quoted,parse_csv,row_count,row_fields,field_bytes,field_len,is_field_unescaped}.zx`) — Stage 2 & Accessors**:
    - [x] Implemented Stage 2 `parseUnquoted`, `parseQuoted` (with private `unescapeField` preserving `unescape_buf` capacity and inline unquoted/zero-copy fast paths), and `parseCsv` preserving zero-copy slices, on-demand `""` unescaping, and `strict_quotes` `InvalidQuote` checks.
    - [x] Implemented document/field accessors `rowCount`, `rowFields`, `fieldBytes`, `fieldLen`, `isFieldUnescaped`.
    - [x] Inlined `packages/std/src/bytes.zig` `indexOfScalar` and `packages/std/src/bytes/find.zig` `findScalar` (`< 64B` fast `std.mem.findScalarPos`, `>= 64B` 4x16 SIMD scan) from first principles, lifting `csv_quoted_1mb` parse parity from `64.38%` to `94.17%`.
- [x] **Track C (`packages/test/build/standard_csv.zig`, `packages/test/build.zig`, `packages/test/tests/standard/csv/**`) — Parity Tests, RX E2E & Benchmark**:
    - [x] Implemented `compile.zig`, `fixtures/{run,index_stage,parse_unquoted_stage,parse_quoted_stage,bench_entry}.zx`, `fixtures/parse_rx.rx`, `app_e2e/`, `execution_test.zig`, `rx_execution_test.zig`, and `bench.zig`.
    - [x] Registered `test-standard-csv` (`standard-csv`, `standard-csv-rx`, `test-standard-csv-app`) and isolated `bench-st8-csv` (`ReleaseFast -Dcpu=native`) in `packages/test/build/standard_csv.zig` and `packages/test/build.zig`.
- [x] **Serial Integration, Isolated Benchmark, First-Principles Tuning & Closure (`ST-8` Complete)**:
    - [x] Passed `zxc format --check`, `zxc lint --semantic --check-ownership --max-lines 360 --warn-loop-copy --warn-shortcuts --warn-redundant-widen packages/std/src/csv/index.zx` (0 diagnostics), `npm run format:zray:check`, and `npm run test:rules` (55/55).
    - [x] Passed `packages/cli` `ReleaseSafe` build and `test-standard-csv`, `test-standard-bytes-scan`, and `test-simd-vectors` (`ReleaseSafe`, 100% parity + RX two-stage E2E + OOM/empty-arena checks).
    - [x] Passed isolated `bench-st8-csv` (`ALL_PARITY_PASS=true`, `MIN_PARITY_RATIO=0.9417`): `csv_numeric_1mb` idx `15.056 GB/s` (`140.61%`) / parse `9.338 GB/s` (`197.99%`); `csv_quoted_1mb` idx `16.830 GB/s` (`147.41%`) / parse `2.108 GB/s` (`94.17%`); `csv_wide_1mb` idx `3.648 GB/s` (`98.98%`) / parse `1.522 GB/s` (`122.10%`).
    - [x] Checked `[x] ST-8` in `docs/todos_self_hosted.md`, wrote `wave-517.md`, updated `HANDOFF.md`, passed `check_repo_rules.py` and `audit_wave.py --diagnosis-gate --check-serve`.
