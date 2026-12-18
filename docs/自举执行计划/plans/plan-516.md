# Plan 516: `ST-8a` Independent Pure-Zig `simdcsv` Prototype, Conformance & Benchmark Suite

- **Goal**: Build and verify the standalone pure-Zig `0.17.1` `simdcsv` reference implementation in `skills/simd-toolchain-benchmark/zsimd/` (`csv.zig`, `prefixXor64` in `simd_ops.zig`, `csv_test.zig`, `bench/main.zig` `--only-csv`), proving 100% RFC 4180 differential parity against an independent scalar baseline, verifying `x86_64` / `x86_64_v3` (+`pclmul`) cross-compilation and ARM64 NEON assembly, and measuring isolated multi-GB/s throughput before migrating `std:csv` in pure RX/ZX (`ST-8b`).
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (untouched in `ST-8a`, which adds standalone `zsimd` files only).

## Track & Verification Checklist

- [x] **Track 1 (`skills/simd-toolchain-benchmark/zsimd/src/{simd_ops.zig,csv.zig,root.zig}`) — `simdcsv` Core**:
    - [x] Add `prefixXor64(bitmask, use_hw_clmul, force_scalar)` in `simd_ops.zig` (`pclmulqdq` on x86_64, `pmull` on aarch64 AES, 6-step GPR XOR fallback).
    - [x] Implement `csv.zig`: `Error`, `Options`, `IndexSummary`, `FieldRef`, `CsvDocument`, 64-byte Stage 1 `indexCsvInto`, Stage 2 `parseCsvInto`, and independent byte-by-byte scalar reference (`indexCsvScalarInto`, `parseCsvScalarInto`).
    - [x] Export `pub const csv = @import("csv.zig");` in `root.zig`.
- [x] **Track 2 (`skills/simd-toolchain-benchmark/zsimd/{tests/csv_test.zig,build.zig,bench/main.zig}`) — Parity Tests & Benchmark**:
    - [x] Implement `csv_test.zig`: 5 test suites covering RFC 4180 edge cases, zero-copy assertions, `strict_quotes` + `UnclosedQuote` parity, `0..132` 64B boundary stress, and 600 deterministic PRNG fuzz documents.
    - [x] Wire `tests/csv_test.zig` in `build.zig`, add `--only-csv` mode and `csv_numeric_1mb` (`10.890 GB/s` idx, `4.710 GB/s` parse), `csv_quoted_1mb` (`13.507 GB/s` idx, `2.292 GB/s` parse), `csv_wide_1mb` (`3.722 GB/s` idx, `1.227 GB/s` parse) in `bench/main.zig`.
- [x] **Serial Build, Cross-Compile, Assembly & Isolated Benchmark (`ST-8a` Complete)**:
    - [x] Passed `zig build test` in `Debug` and `ReleaseFast` (output under `tmp/simd-toolchain-lab/`).
    - [x] Passed `x86_64-linux-gnu`, `x86_64_v3`, and `x86_64_v3+pclmul` (`pclmulqdq` + `vpmovmskb` verified via `objdump`) cross-compilation; verified ARM64 NEON (`cmeq.16b`, `addp.16b`, `rbit`, `clz` in `_csv.indexCsvInto`).
    - [x] Passed isolated `zsimd_bench --only-csv`: `csv_numeric_1mb` idx `10.890 GB/s` (`8.16x`), parse `4.710 GB/s` (`5.43x`); `csv_quoted_1mb` idx `13.507 GB/s` (`5.81x`), parse `2.292 GB/s` (`2.84x`); `csv_wide_1mb` idx `3.722 GB/s` (`3.14x`), parse `1.227 GB/s` (`2.41x`).
    - [x] Updated `plan-516.md`, wrote `wave-516.md`, updated `HANDOFF.md`, passed `check_repo_rules.py` and `audit_wave.py --diagnosis-gate --check-serve`, commit & push.
