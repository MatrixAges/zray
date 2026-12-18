# Plan 505 (`ST-2`): Pure RX/ZX SIMD `std:bytes/scan`, Native `std:bytes` SIMD Upgrade & Compiler `LineMap` Acceleration

- **Target Todo**: `ST-2` in [docs/todos_self_hosted.md](../../todos_self_hosted.md)
- **Design Reference**: [docs/zx_simd_toolchain_plan.md](../../zx_simd_toolchain_plan.md) & [skills/simd-toolchain-benchmark/SKILL.md](../../../skills/simd-toolchain-benchmark/SKILL.md)
- **Acceptance Bar**: Every `ST-2` pure RX/ZX benchmark (`count_newlines_gsoc`, `build_line_offsets_gsoc`, `find_substr_gsoc_miss`, `find_substr_twitter_all`, `find_byteset_twitter`, `to_lower_ascii_twitter`) achieves `>= 94.0%` (`<= 6%` tolerance) of same-machine pure Zig `zsimd` in isolated runs (`--optimize fast --cpu native`), plus `test-standard-bytes-scan`, `test-standard-utf`, `test-standard-json`, `packages/compiler` tests, `w505-stage1 <= 13.00 MB`, `STAGE1_SMOKE=PASS`, `x86_64_v3` cross-compile, and repo/lint checks.

## Track A (`--owns packages/std/src/bytes.zig --owns packages/std/src/bytes/find.zig --owns packages/core/src/source.zig`)

- [x] Upgrade `packages/std/src/bytes/find.zig` with `ByteSet` dual-`tbl16` 256B lookup for `findAny` (`needles.len > 4`), 64B 3-probe rare-byte SIMD `find` (`needle.len >= 3`), 64B `findScalar`, and 64B 4-acc `countScalar` (keeping non-LLVM `-fno-llvm` and x86_64 compatibility).
- [x] Update `packages/std/src/bytes.zig` (`count` -> SIMD `countScalar`, `startsWith` -> fast bounded equality) and `packages/core/src/source.zig` (`locate` -> `std.mem.countScalar` + `lastIndexOfScalar`).

## Track B (`--owns packages/std/src/bytes_scan --owns packages/std/modules.json`)

- [x] Implement pure RX/ZX SIMD `std:bytes/scan` (`index.zx`, `model.zx`, `byte_set.zx`, `contains.zx`, `find_any_bitset.zx`, `count_scalar.zx`, `build_line_offsets.zx`, `index_of_scalar.zx`, `index_of.zx`, `to_lower_ascii.zx`, `to_upper_ascii.zx`) and register `"std:bytes/scan"` (`"kind": "source"`) in `packages/std/modules.json`.

## Track C (`--owns packages/compiler/src/rx/analysis/app_state/metadata.zx --owns packages/compiler/src/zx/modules/native/diagnostic.zx`)

- [x] Wire `metadata.zx` `lineStarts` to 64B/16B `std:simd` + `std:bytes.count` preallocation and `diagnostic.zx` to `std:bytes.count` + `lastIndexOfScalar` (`STAGE0` `w500-stage3`-compatible imports).

## Track D (`--owns packages/test/build/standard_bytes_scan.zig --owns packages/test/tests/standard/bytes_scan --owns packages/test/build.zig`)

- [x] Add `test-standard-bytes-scan` suite (ZX/RX `std:bytes/scan` conformance + edge/OOM/false-positive probe tests, native `bytes.zig`/`find.zig`/`core/source.zig` tests, and RX app E2E `test-standard-bytes-scan-app`) wired in `packages/test/build.zig`.

## Track E (`--owns skills/simd-toolchain-benchmark/zray_bench --owns skills/simd-toolchain-benchmark/scripts/run_bench.py`)

- [x] Extend `zray_bench` (`load.zx`, `measure.zx`, `bench_bytes.zx`, `main.rx`, `report.zx`) and `run_bench.py` (`ZRAY_RE`, `ZRAY_ROWS`, `selected` groups) to benchmark and isolate-compare all 6 `ST-2` `bytes` rows against `zsimd_bytes`.

## Track F (First-Principles `genz` Bounds Prover & Natural ZX Cleanup)

- [x] Extend `packages/genz/src/analysis/bounds/extract.zx` (+ `subtraction_bound.zx` helper to respect the 360-line limit) to derive general upper-bound facts from overflow-safe unsigned subtraction guards (`A - B >= C`, `A - B > C`, `C <= A - B`, `C < A - B` for `arr.length`, `arr.length - M`/`arr.length - dyn`, proven-bounded `x + M`, and general variables via `LessVar`).
- [x] Extend `packages/genz/src/analysis/bounds/check.zx` (`resolveStrictSubLength`) so `NonEmpty(arr)` proves `arr.length / K` (`K >= 2`) and `arr.length >> S` (`S >= 1 && S < 64`) in-bounds alongside `0` and `arr.length - 1`.
- [x] Remove forced `noinline` on `Method.Convert` in `packages/genz/src/analysis/growth/declarations/complete.zx` so LLVM naturally inlines and hoists loop-invariant value conversions across regular `pub fn call` functions; update `packages/test/tests/ownership/returns_test.zig:3573` expectation to `"pub fn convert("` and hoist `zx_iteration_arena` in `skills/simd-toolchain-benchmark/zray_bench/measure.zx`.
- [x] Remove workaround expressions from `packages/std/src/bytes_scan/{index_of.zx,count_scalar.zx,build_line_offsets.zx}` and add general BCE tests in `packages/test/tests/ir/s2c2_bce_effects_test.zig` (and unchecked `loadVec16` assertion).
- [x] Upgrade `zx.Arena` chunk and header alignment in `packages/genz/src/analysis/arena_runtime/declarations/` from 16 bytes to 64 bytes (cache-line alignment) so arena-allocated SIMD buffers avoid 64B (x86-64) and 128B (Apple Silicon) cache-line split loads/stores.

## Build, Verification, Tuning & Closeout

- [x] Serially build CLI (`ReleaseSafe` + pinned `STAGE0`), format & lint all new `.rx`/`.zx` files, and pass `test-standard-bytes-scan` + `bytes_test.zig`.
- [x] Build `/tmp/zray_toolchain_bench` (`--mode app --optimize fast --cpu native --result discard`), verify checksums match `zsimd_bytes`, inspect NEON disassembly, and iterate until 6/6 isolated `ST-2` benchmarks achieve `>= 94.0%`.
- [x] Run final acceptance (`w505-stage1 <= 13.00 MB`, `STAGE1_SMOKE=PASS`, `test-standard-bytes-scan`, `test-standard-utf`, `test-standard-json`, `packages/compiler` tests, `x86_64_v3` cross-compile, `format:zray:check`, `zxc lint`, `test:rules`, `check_repo_rules.py`, `audit_wave.py --diagnosis-gate --check-serve`, `git diff --check`).
- [x] Update `todos_self_hosted.md` (`[x] ST-2`), `plan-505.md`, `wave-505.md`, `HANDOFF.md`, commit cleanly, and push to `origin/master`.
