# Plan 640: `Map.withCapacity(n)`, SwissTable `7/8` Load at `>= 131K`, and `zx.Arena` Bounded `32 KiB .. 4 MiB` Large-Block Cache

> Prerequisite baseline: `w639-stage3` (`30472adda`, `14,786,112 B` / `14.10 MiB`, SHA-256 `37af0a59ece646ee779682545839bcaf4327328e64e0fe43d9eea7e741b05950`), 3x idle `smoke_stage1.py` `10.19–10.21s / 252–253 MB`, `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`, `CODEX_CONCURRENT=6`).
> Scope: resolve `map_insert_u64` (page reclaims on `> 32 KiB` slabs) and `interner_100k` (rehashes + 262K oversize grow) via compiler/runtime first principles before `brc_10m` (`Plan 641`). Keep `MVS-6` and `BT-21` unchecked until `brc_10m` also passes.

## Track 1 (`Map.withCapacity` + SwissTable `7/8` Load at `>= 131K` — Codex `plan640-map-with-capacity`)

- [x] **`--owns packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/empty_collection.zx,packages/compiler/src/zx/ir/canonical/expressions/rules/unary_builtin.zx,packages/genz/src/analysis/expressions/evaluate,packages/genz/src/analysis/map_runtime/declarations`**:
    - Support `Map.withCapacity(n)` in `empty_collection.zx` reusing `Action.ArrayLength` + `ArrayStaticMethod.WithCapacity` + `UnaryOperator.ArrayWithCapacity` (`PROD_ZIG: +0 -0`).
    - Widen `unary_builtin.zx` `UnaryOperator.ArrayWithCapacity` validation to allow `Kind.List || Kind.Map`.
    - In `expressions/evaluate/operator.zx`, guard `creates_array` with `types.kinds[type_id] != kind_map`; add `allocate_map.zx` emitting `try <type_expr>.initCapacity(<resultOwner>, <size>)` and call it from `unary_result.zx`.
    - Lower `maxLoad` `7/8` load threshold in `map_runtime/declarations/table/capacity.zx` from `262144` to `131072`.
    - Add `map_runtime/declarations/table/init_capacity.zx` (`initCapacity(allocator, needed)`), export in `table/index.zx`, and emit in `map_runtime/declarations/build.zx`.
    - Format, lint, and `git diff --check` owned files.

## Track 2 (`zx.Arena` Bounded `32 KiB .. 4 MiB` Large-Block Cache — Codex `plan640-arena-large-cache`)

- [x] **`--owns packages/genz/src/analysis/arena_runtime`**:
    - Add `large_cache_classes = 7`, `large_cache_min_bytes = 32768`, `large_cache_max_bytes = 4194304`, `large_cache_limit_bytes = 8388608` to `const.zx` and `large_cache`/`large_cached_bytes` fields to `zx.Arena` (`model.zx`, `prepare.zx`, `finish.zx`).
    - Add `methods/alloc/large_class.zx` (`largeClass(total)` + call from `build.zx`), update `large_alloc.zx` to reuse/allocate power-of-2 slabs (`64 KiB << cls`) when `env.debug.cache` && `(32 KiB, 4 MiB]` && `hdr_off == 64`.
    - Update `free.zx` (`largeFree`) to cache freed `(32 KiB, 4 MiB]` 64B-aligned blocks up to `8 MiB` total cached bytes; update `emit_resize.zx` & `large_remap.zx` for cached-range in-place check; drain all `large_cache` slots to `child.rawFree` in `clear_direct.zx`.
    - Format, lint, and `git diff --check` owned files.

## Track 3 (Unit Tests & `interner_100k` Benchmark — Codex `plan640-tests-and-bench`)

- [x] **`--owns packages/test/tests/ownership/bt17_memory_model_test.zig,skills/blood-as-teacher/zray_bench/rows/interner_100k.zx`**:
    - Update `interner_100k.zx` line 7 from `Map.empty()` to `Map.withCapacity(in.length)`.
    - Append 3 tests to `bt17_memory_model_test.zig`: (a) `Map.withCapacity(n)` zero-rehash + `n == 0` + `FailingAllocator`; (b) `Map.withCapacity` negative diagnostics; (c) `zx.Arena` `large_cache` (`32 KiB .. 4 MiB`) slab reuse, `resize`/`remap`, `8 MiB` cap overflow, and `deinit`/`reset(0)` zero-leak.
    - Format `interner_100k.zx` (`zxc format --write`) and check `bt17_memory_model_test.zig` (`zig ast-check`).

## Track 4 (Orchestrator Fixed Point, Tests, Idle Smoke/Blood Benchmarks & Closeout)

- [x] Kill workers, verify clean `run_codex.sh --list-active`, run `w639-stage3 --report-unreferenced --workspace` (`files=0 exports=0`).
- [x] Build `w640-stage1` and pass 7 core suites + `SCRUB+GUARD` `test-bt17` FIRST; then build `w640-stage2 -> w640-stage3` (`stage2 == stage3` bit-exact) and rebuild workspace (`packages/compiler`, `packages/pkgs`, `packages/cli`, root `zig build`).
- [x] Pass all 12 test suites in 4 sequential batches + `SCRUB+GUARD` `test-bt17`, 3x idle `smoke_stage1.py`, `run_bench.py --assert-target` across non-1BRC `MVS-6` rows: 6/7 passed (`map_insert_u64` `0.80x / 0.97x` Blood, `24,910` page reclaims down from `74,047`), while `interner_100k` dropped from `0.886ms / 19.83 MiB` to `0.515ms / 15.64 MiB` (standalone `0.481ms`, `1,771` reclaims) with the remaining warmup-arena drop / SSO gap and `brc_10m` deferred to Plan 641+.
- [x] Verify health date, pass `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`; update `.cleanup-keep`, clean stale bins, write `wave-640.md` & `HANDOFF.md`, commit & push cleanly.
