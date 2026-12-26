# Plan 638: `map_runtime` & `growth/declarations` `mut` AST Emit Rollout + Obsolete `runtime_ast/*.zx` Deletion (`MVS-6` / `AR-22`)

> Prerequisite baseline: `w637-stage3` (`321da544c`, `16,986,192 B` / `16.20 MiB`, SHA-256 `4f3a976f7399ec5e0e38c0e071c442bbce15d091882f10c61f6f8efa7e49d223`), 3x idle `smoke_stage1.py` `10.44–10.47s / 266–268 MB`, `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`).
> Scope boundary: complete `map_runtime/declarations/` (`101` files) and `growth/declarations/` (`84` files) migrations using `mut` AST emit, physically `git rm` all `19` obsolete by-value `runtime_ast/*.zx` wrappers, verify 3-stage bit-exact fixed point + 12 test suites + idle smoke, then hand off isolated `MVS-6` Blood benchmarks & `MVS-6`/`AR-22`/`TK-4` closeout to Plan 639.

## Track 1 (Shared Primitives — Codex Worker `plan638-primitives`)

- [x] **`--owns packages/genz/src/ast/emit,packages/genz/src/analysis/runtime_ast/mut`**:
    - Add `ast/emit/{errdefer,checked,unreachable}.zx` and export them alphabetically in `ast/emit/index.zx`.
    - Add `analysis/runtime_ast/mut/tuple_type.zx` and export it alphabetically in `analysis/runtime_ast/mut/index.zx`.
    - Format & lint both directories cleanly.

## Track 2 (Parallel Full-Subsystem Rollout — Codex Workers `plan638-map` & `plan638-growth`)

- [x] **Track 2A (`--owns packages/genz/src/analysis/map_runtime,packages/genz/src/analysis/types/definitions/map.rx`, Codex `plan638-map`)**:
    - Separate mutable `RuntimeState` (`mut s: RuntimeState`) from read-only `Symbols`/`Env`.
    - Migrate all `map_runtime/declarations/**/*.zx` emitters to `@/ast/emit` + `@/analysis/runtime_ast/mut` (keeping only `emptyState`, `stmtPos`, and types from `@/analysis/runtime_ast`).
    - Delete `declarations/build.rx`, `declarations/hash/build_hash.rx`, `declarations/eql/build_eql.rx`; create `declarations/build.zx` and `hash`/`eql` `.zx` entry points; update `types/definitions/map.rx:18` to `<Call fn="../../map_runtime/declarations/build" />`.
    - Prune dead `Node` types/unused helpers; format & lint owned paths.
- [x] **Track 2B (`--owns packages/genz/src/analysis/growth/declarations,packages/genz/src/analysis/types/definitions/growth.rx`, Codex `plan638-growth`)**:
    - Separate mutable `GrowthState` from read-only `Symbols` (remove `state` from `Renewal`, delete `Node`).
    - Add `growth/declarations/stmt/*.zx` helpers mutating `s.statements.*` and `s.scopes.*` directly in place; migrate all `growth/declarations/**/*.zx` emitters to `mut s: GrowthState` / `mut ctx: Context`.
    - Delete all 6 `.rx` files (`build.rx`, `emit_{convert,copy,drop,is_plain,mutate}.rx`); create `growth/declarations/build.zx`; update `types/definitions/growth.rx:42` to `<Call fn="../../growth/declarations/build" ... />`.
    - Prune dead `Node` types/unused helpers; format & lint owned paths.

## Track 3 (Obsolete By-Value Wrapper Removal)

- [x] Verify zero remaining external callers of the 19 obsolete by-value `runtime_ast/*.zx` wrappers, `git rm` all 19 `.zx` files, prune `Node` from `runtime_ast/model.zx` and trim `runtime_ast/index.zx`, format & lint `packages/genz/src/analysis/runtime_ast`.

## Track 4 (Orchestrator Verification, Fixed Point, Tests, Smoke & Closeout)

- [x] Run `zxc format --check`, `zxc lint`, and `w637-stage3 --report-unreferenced --workspace` (`files=0 exports=0`).
- [x] Build `w638-stage1` (`ReleaseSmall`, `ZXC_RESIDENT_GENERATOR=0`, cleared `bootstrap-functions`) and pass 7 core suites (`test-mut`, `test-fs2b`, `test-bt17`, `test-map-set`, `test-m2a`, `test-m2b`, `test-arena`) on `w638-stage1`.
- [x] Build `w638-stage2 -> w638-stage3` and verify bit-exact equality (`wc -c`, `shasum -a 256`).
- [x] Clear all workspace `bootstrap-functions`, rebuild `packages/compiler` (`partitions=0` & default), `packages/pkgs`, `packages/cli`, and root `zig build`; record monolithic `functions.zig` & binary sizes.
- [x] Run all 12 test suites (batched `< 8 GB` RSS) + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` `test-bt17`, plus 3x isolated idle `smoke_stage1.py`.
- [x] Verify health date, run `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`; update `.cleanup-keep`, clean stale bins, update docs, commit & push cleanly.
