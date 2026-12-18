# Plan 513: `ST-6` Batch 1 SIMD Toolchain Full Regression & `>= 94%` Parity Verification

- **Goal**: Complete `ST-6` in `docs/todos_self_hosted.md` by verifying all Batch 1 (`ST-1..5`) standard library, SIMD foundation, and standalone `zsimd` Oracle/cross-compile test suites, running the complete isolated 3-way benchmark comparison (C++ upstream vs pure Zig `zsimd` vs `zray` RX/ZX across all 30 operators in all 6 groups) with `>= 94.0%` parity vs same-machine `zsimd`, updating `docs/zx_simd_toolchain_plan.md` and progress docs, and pushing cleanly.
- **Baseline Commit**: `be46bbcc3` (already verified `test-standard-float`, `test-standard-json`, `packages/compiler`, and `w512-stage1` smoke).
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, SHA-256 `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).

## Verification Checklist

- [x] **Batch 1 `packages/test` Suites (`ReleaseSafe`, `-Dstage0=w500-stage3`)**:
    - [x] `test-standard-utf` + `test-standard-bytes-scan` (`exit 0`, 2m52s).
    - [x] `test-standard-hash` + `test-standard-rand` (`exit 0`, 30s).
    - [x] `test-simd-vectors` + `test-simd-semantics` + `test-writable-buffers` (`exit 0`, 1m19s).
    - [x] `test-standard-float` (`6,213` Dragonbox + `5,033` `fast_float` Oracle + E2E) & `test-standard-json` (`448` Oracle + E2E) & `packages/compiler` unit tests (verified at `be46bbcc3`).
- [x] **Standalone `zsimd` Unit/Oracle Tests & Cross-Compile (`x86_64` + AVX2 `x86_64_v3`)**:
    - [x] `zsimd` Debug unit tests (`zig build test`).
    - [x] `zsimd` `ReleaseFast` full Oracle tests (`-Doracle-dir=.../oracle`).
    - [x] `x86_64-linux-gnu` baseline & `x86_64_v3` (AVX2) cross-compilation builds (`exit 0`, 24s total).
- [x] **Isolated 3-Way Batch 1 Benchmark (`C++ Upstream` vs `zsimd` vs `zray` RX/ZX)**:
    - [x] After 15s idle cooldown, ran `run_bench.py --skip-tests --pause 3.0 --zray-bin tmp/simd-toolchain-lab/zray_bench --assert-no-regression` (`exit 0`, 38s).
    - [x] Verified all `30/30` operators across all `6` groups (`utf`, `encoding`, `bytes`, `hash`, `float`, `prng`) passed `>= 94.0%` vs same-machine `zsimd` (range `94.79%`–`247.50%`) and all `NON_REGRESSION_FLOORS_GBPS` passed.
- [x] **Docs Update, Audit, Commit & Push**:
    - [x] Updated `docs/zx_simd_toolchain_plan.md` (§2.1), `docs/todos_self_hosted.md` (`[x] ST-6`), `plan-513.md`, `wave-513.md`, and `HANDOFF.md`.
    - [x] Ready for repo rules check, audit gate, commit & push.
