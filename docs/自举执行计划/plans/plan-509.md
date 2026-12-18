# Plan 509: `ST-5` Pure ZX `std:rand` Vectorized Xoshiro256++ & Once-Per-Process Runtime CPU/FMV Dispatch

- **Goal**: Implement pure ZX vectorized `Xoshiro256++` (`std:rand`), once-per-process lock-free runtime CPU feature probing (`std:os`), and first-principles `packages/genz` FMV cached function-pointer lowering across ZX `match`/`switch` and RX `<Switch>` dispatch on `std:os.simdTier()`.
- **Baseline `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, SHA-256 `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).

## Module Checklist

- [x] **Track A — `std:simd` `u64x4ToBytesLe` & Pure ZX `std:rand` (`Xoshiro256++`)**:
    - [x] `packages/std/interfaces/simd.d.zx` & `packages/std/src/simd.zig`: `u64x4ToBytesLe(v: Vec<u64, 4>): Vec<u8, 32>` with LLVM little-endian `@bitCast` and scalar `-fno-llvm` / big-endian fallback.
    - [x] `packages/std/modules.json` & `packages/std/src/rand/**`: register `"std:rand"` source module implementing pure-value `ScalarXoshiro256`, 4-lane `Xoshiro256++`, and dual 4-lane (8-lane) `Xoshiro256++` with zero-copy `appendBytes*` and allocating `fillBytes*`.
- [x] **Track B — `std:os` Runtime CPU Probing & `genz` First-Principles FMV Dispatch**:
    - [x] `packages/std/interfaces/os.d.zx` & `packages/std/src/os.zig`: read-only `CpuArch`, `SimdTier`, `CpuFeatures`, `cpuFeatures()`, `simdTier()`, `simdTierName(tier)` with once-per-process atomic bitfield cache (`cached_bits`), macOS `sysctlbyname` / Linux `getauxval` / x86_64 `cpuid`+`xgetbv` (with `-fno-llvm` fallback), plus `probeCallCount()` and thread-safe `Dispatcher`.
    - [x] `packages/genz/src/analysis/iteration/workflow/execute/omit_changed.zx`: omit redundant `state_changed_` trackers when `Object`/`Tuple` loop states contain `Kind.Vector` fields alongside scalars.
    - [x] `packages/genz/src/analysis/fmv/**` + hooks in `packages/genz/src/analysis/functions/body/execute/`, `value/call/build.rx`, `inline/plan.zx`, and `compiler/backends/zig/{modules.zig,library.zig,ref_fn_support.zig,function_files/write.zx}`: structured-AST FMV detection and `os.Dispatcher` cached function-pointer lowering for ZX `match`/`switch` and RX `<Switch>` on `std:os.simdTier()` (`inlined = false`), preserved from IR inlining, with first-principles fixes for nested `Step8x` return dereferencing and standalone FMV `zxc_standard` import lifetime.
- [x] **Track C & Integration — Conformance, Isolated Benchmark & Stage1 Smoke**:
    - [x] `packages/test/build/standard_rand.zig`, `packages/test/tests/standard/rand/**`, `packages/test/build.zig`: bit-exact oracle vs `zsimd`, zero-alloc `appendBytes*` / `next*`, OOM safety, once-per-process CPU probe, FMV Zig emission & runtime verification (both ZX `match` and RX `<Switch>`), RX App E2E (`3/3` seeds).
    - [x] `skills/simd-toolchain-benchmark/{zray_bench,scripts/run_bench.py}`: isolated PRNG 4x/8x 1 MiB fill benchmark (`>= 94.0%` parity vs same-machine pure Zig `zsimd`, `xoshiro8x_fill_1mb >= 16.0 GB/s`), NEON disassembly check, `x86_64-linux-gnu` baseline & `x86_64_v3` cross-compile, `w509-stage1` smoke, lint & repo audits.

## Verification Results

- **Suites**: `packages/cli` (`ReleaseSafe`, `-Dstage0=w500-stage3`), `test-standard-rand` (`standard-rand` 5/5, `standard-rand-rx` 1/1, `test-standard-rand-app` 3/3), `test-simd-vectors`, `test-writable-buffers`, `packages/compiler` unit tests all PASS.
- **Isolated PRNG Benchmark** (`-Doptimize=ReleaseFast -Dcpu=native`, 8s cooldown):
    - `xoshiro4x_fill_1mb`: `33.530 GB/s` (`zray`) vs `12.908 GB/s` (`zsimd`) -> **259.76%** PASS
    - `xoshiro8x_fill_1mb`: `37.441 GB/s` (`zray`) vs `18.815 GB/s` (`zsimd`, stdlib `4.971 GB/s`) -> **199.00%** PASS (`>= 16.0 GB/s`)
    - NEON disassembly (`_62761552...call`): pure ARMv8.4 vector inner loop (`add.2d`, `xar.2d`, `eor3.16b`, `shl.2d`, `stp q*`), zero scalar fallback, zero spills.
- **Cross-Compile & Smoke**: `x86_64-linux-gnu` (`x86_64_v3` `zray_bench` & `baseline` `app_e2e`) PASS; `w509-stage1` (`12.50 MB <= 13.00 MB`) `STAGE1_SMOKE=PASS` (`wall=11.29s <= 12.00s`, `max_rss=319MB <= 400MB`).

## Disjoint Ownership (`--owns`)

| Track | Role                                | Exclusive `--owns` Paths                                                                                                                                                                                                           |
| :---- | :---------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A     | `Stdlib Rand Developer`             | `packages/std/interfaces/simd.d.zx`, `packages/std/src/simd.zig`, `packages/std/modules.json`, `packages/std/src/rand/**`                                                                                                          |
| B     | `Genz FMV & OS CPU Developer`       | `packages/std/interfaces/os.d.zx`, `packages/std/src/os.zig`, `packages/genz/src/analysis/iteration/workflow/execute/omit_changed.zx`, `packages/genz/src/analysis/fmv/**`, `packages/genz/src/analysis/functions/body/execute/**` |
| C     | `Tests & PRNG Benchmark Integrator` | `packages/test/build/standard_rand.zig`, `packages/test/tests/standard/rand/**`, `packages/test/build.zig`, `skills/simd-toolchain-benchmark/zray_bench/**`, `skills/simd-toolchain-benchmark/scripts/run_bench.py`                |
