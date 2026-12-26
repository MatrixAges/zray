# Plan 637: `arena_runtime` & `mem_runtime` `mut` AST Emit Rollout (`MVS-6` / `AR-22`)

> Prerequisite baseline: `w636-stage3` (`7d2c466d3`, `17,419,056 B`, SHA-256 `82a9890ed1d437154f5acfaa372e63cd5fb36093518af49d4145b91b991d5f78`), 3x idle `smoke_stage1.py` `10.71–10.73s / 266–267 MB`.
> Scope boundary: `arena_runtime/declarations/` + `types/definitions/arena.rx` and `mem_runtime/` + `types/definitions/mem.rx` (~19,611 lines total) plus missing shared `ast/emit` and `runtime_ast/mut` primitives. `map_runtime/declarations/` and deleting obsolete by-value `runtime_ast/*.zx` + `growth/declarations/` remain deferred to Plan 638.

## Track 1 (Parallel Phase 1 — Shared Primitives)

- [x] **Track 1A (`--owns packages/genz/src/ast/emit/`)**: Add `comptime.zx`, `block_scope.zx`, `for_loop.zx`, `path.zx`, `invoke.zx`, spec records (`BlockScopeSpec`, `ForLoopSpec`) in `model.zx`, and export all new helpers/specs in `index.zx`; run `zxc format --write` and `zxc lint` on `packages/genz/src/ast/emit/`.
- [x] **Track 1B (`--owns packages/genz/src/analysis/runtime_ast/mut/`)**: Inspect `mut/append_fields.zx` & `runtime_ast/struct_type.zx`, implement `mut/struct_type.zx`, and export in `mut/index.zx`; run `zxc format --write` and `zxc lint` on `packages/genz/src/analysis/runtime_ast/mut/`.

## Track 2 (Parallel Phase 2 — Subsystem Rollout)

- [x] **Track 2A (`--owns packages/genz/src/analysis/arena_runtime/, packages/genz/src/analysis/types/definitions/arena.rx`)**:
    - Migrate all `arena_runtime/declarations/**/*.zx` functions from by-value `State -> { state, ... }` / `Env` to `mut s: RuntimeState` + read-only `env: Env`.
    - Delete `arena_runtime/declarations/build.rx`, create `arena_runtime/declarations/build.zx`, and switch `types/definitions/arena.rx:24` to `<Call fn="../../arena_runtime/declarations/build" />`.
    - Prune dead `Node` records / obsolete helper wrappers; format & lint owned paths.
- [x] **Track 2B (`--owns packages/genz/src/analysis/mem_runtime/, packages/genz/src/analysis/types/definitions/mem.rx`)**:
    - Separate mutable `MemState` (`ast`, `statements`, `whiles`) from read-only `Symbols`; migrate all `mem_runtime/**/*.zx` emitters to `mut s: MemState` / `mut ctx: Context`.
    - Delete linear `.rx` orchestration files (`build.rx`, `emit_fixed_len.rx`, `emit_copy.rx`, `emit_eql.rx`, `emit_order.rx`, `emit_sort.rx`), create `mem_runtime/build.zx`, and switch `types/definitions/mem.rx:52,77` to `<Call fn="../../mem_runtime/build" />`.
    - Prune dead `Node` records / obsolete helper wrappers; format & lint owned paths.

## Track 3 (Main Agent Serial Verification & Closeout)

- [x] Run `zxc format --check`, `zxc lint`, and `w636-stage3 --report-unreferenced --workspace`; prune any dead definitions until `unref == 0`.
- [x] Build `w637-stage1` (`ReleaseSmall`, `ZXC_RESIDENT_GENERATOR=0`, cleared `bootstrap-functions`) and run 6 core suites (`test-mut`, `test-fs2b`, `test-bt17`, `test-map-set`, `test-m2a`, `test-m2b`) on `w637-stage1` first.
- [x] Build `w637-stage2 -> w637-stage3` and verify bit-exact equality (`wc -c`, `shasum -a 256`).
- [x] Clear all workspace `bootstrap-functions`, rebuild `packages/compiler` (`partitions=4` and `0`), `packages/pkgs`, `packages/cli`, and root `./zig-out/bin/zxc`; record binary & monolithic generated Zig byte deltas.
- [x] Run ALL 11 test suites + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` `test-bt17`, plus 3x idle `smoke_stage1.py`.
- [x] Verify health status, run `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`; update `.cleanup-keep`, clean stale cache bins, write `wave-637.md`, update `HANDOFF.md`, commit & push cleanly.
