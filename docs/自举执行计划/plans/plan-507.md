# Plan 507 (`ST-3`): Pure ZX `std:hash` (`rapidhash` V3) + Compiler Lexer SWAR `u64` Keyword Lookup

- **Target Todo**: `ST-3` in [docs/todos_self_hosted.md](../../todos_self_hosted.md)
- **Pinned `STAGE0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`)
- **Design Constraint**: Zero `memory.write*` / `mutable_opaque` / `zig:*` escape hatches; reuse `SJ-1` `mulWide64` and `readU32LeOrZero` / `readU64LeOrZero`; preserve 100% identical ZX lexer token/keyword/diagnostic semantics and `Keyword` enum; achieve bit-exact C++ `rapidhash` V3 parity and isolated same-machine `>= 94.0%` throughput parity (`<= 6%` tolerance) across all 6 `ST-3` benchmarks.

## Parallel Tracks (`invoke_subagent`, `TypeName="self"`, `Workspace="inherit"`, NO `zig build` in subagents)

### Track A (`--owns packages/std/src/hash --owns packages/std/modules.json --owns packages/std/src/bytes/reader.zig --owns packages/std/src/integer.zig --owns packages/simd --owns packages/core/src/bytes/intern.zig`)

- [x] Register `"std:hash"` (`kind: "source"`, `root: "src/hash"`, `entry: "src/hash/index.zx"`) in `packages/std/modules.json`.
- [x] Mark `readU32LeOrZero`, `readU64LeOrZero`, `readScalarOrZero` in `packages/std/src/bytes/reader.zig` and `mulWide64` in `packages/std/src/integer.zig` as `inline`.
- [x] Implement pure ZX `packages/std/src/hash/` (`const.zx`, `model.zx`, `init_seed.zx`, `mix_block.zx`, `finalize.zx`, `hash_short.zx`, `finish_long.zx`, `rapidhash.zx`, `rapidhash_with_seed.zx`, `rapidhash_micro.zx`, `rapidhash_micro_with_seed.zx`, `rapidhash_nano.zx`, `rapidhash_nano_with_seed.zx`, `index.zx`) bit-exact with C++ `rapidhash` V3 and `zsimd/src/hash.zig`.
- [x] Add scalar `-fno-llvm`-safe `packages/simd/src/hash.zig` (`rapidhash`, `rapidhashWithSeed`, `rapidhashMicro`, `rapidhashNano`, `rapidhashNanoWithSeed`), export from `packages/simd/src/root.zig`, add `packages/simd/tests/hash_test.zig` + wire in `packages/simd/build.zig`, and switch `packages/core/src/bytes/intern.zig` (`StringInterner`) to `simd.rapidhashNano`.

### Track B (`--owns packages/compiler/src/zx/frontend/lexer --owns packages/compiler/src/zx/analysis/expression_program/bindings/path/ascii.zx`)

- [x] Update `packages/compiler/src/zx/frontend/lexer/generate_keywords.py` to generate `keyword_model.zx`, `is_keyword.zx`, `match_keyword_word.zx`, `match_keyword.zx`, and `match_keyword_packed.zx` (`matchKeywordSpan` using `readU64LeOrZero` + masked `u64` jump table for `<= 8` and `9..11` lengths + `matchKeywordPacked` for incremental byte feeding).
- [x] Update lexer state (`model.zx`, `initial.zx`, `begin.zx`, `advance.zx`, `end_identifier.zx`, `emit.zx`, `template/{close,open_interpolation,open_template}.zx`, `index.zx`), add fast identifier scanning + `matchKeywordSpan` hot path in `bytes.zx`, update `packages/compiler/src/zx/analysis/expression_program/bindings/path/ascii.zx`, and remove obsolete `keyword_transition/`, `transition_keyword.zx`, and `keyword_value.zx`.

### Track C (`--owns packages/test/build/standard_hash.zig --owns packages/test/tests/standard/hash --owns packages/test/build.zig --owns skills/simd-toolchain-benchmark`)

- [x] Create `packages/test/build/standard_hash.zig`, wire `test-standard-hash` into `packages/test/build.zig`, add `packages/test/tests/standard/hash/` (`compile.zig`, `fixtures/program.zx`, `execution_test.zig`, `app_e2e/{main.rx,run.zx}`) checking embedded & 270-row `rapidhash_oracle.txt` bit-exact parity, zero-allocation, and RX app E2E.
- [x] Add `skills/simd-toolchain-benchmark/zray_bench/{swar_keywords.zx,bench_hash.zx}` and update `load.zx`, `measure.zx`, `main.rx`, `report.zx`, and `scripts/run_bench.py` (`ZRAY_RE`, `GROUPS`, `ZRAY_ROWS`, `supported`) for isolated `hash` + `swar_keywords_4k` parity benchmarking.

## Serial Build, Verification, Benchmark Tuning & Closeout (Main Agent)

- [x] Kill all 3 subagents upon completion; build `packages/cli` (`ReleaseSafe`, `STAGE0=w500-stage3`, `ZXC_RESIDENT_GENERATOR=0`).
- [x] Run `packages/simd` tests (Debug & ReleaseSafe), `packages/compiler` tests, `test-standard-hash`, `test-arena`, and regression checks (`test-standard-bytes-scan`, `test-standard-utf`, `test-standard-json`).
- [x] Build `/tmp/zray_toolchain_bench` (`ReleaseFast`) and run isolated `run_bench.py --bench-only --only-group hash --zray-bin /tmp/zray_toolchain_bench --pause 8.0 --assert-no-regression` — all 6/6 benchmarks achieved 98.06%–178.34% (>= 94.0%).
- [x] Build `w507-stage1` (`bootstrap-stage -Doptimize=ReleaseSmall`, `12.42 MB <= 13.00 MB`), run `smoke_stage1.py` (`STAGE1_SMOKE=PASS wall=11.25s max_rss=318MB`), cross-compile `x86_64_v3` (`4.5M`), run `format:zray:check`, `zxc lint`, `test:rules` (`53/53`), `check_repo_rules.py`, `audit_wave.py --diagnosis-gate --check-serve`, `git diff --check`, update docs, commit, and push to `origin/master`.
