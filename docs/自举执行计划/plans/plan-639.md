# Plan 639: `DX-67` + `AR-22` Closeout (`mem_runtime/stmt/` Removal, `rt_debug_flags` `mut` Migration & Loop Buffer Cleanup)

> Prerequisite baseline: `w638-stage3` (`1d3871203`, `16,321,920 B` / `15.57 MiB`, SHA-256 `2e12de868b6c5a2f6910b98170476143675fdf1299d23e98a3736a024e57918d`), 3x idle `smoke_stage1.py` `10.17–10.20s / 264–267 MB`, `CODEX_DELEGATION=on` (`CODEX_SPEED_TIER=fast`, `high`).
> Scope boundary: complete `DX-67` and close `AR-22`; verify 3-stage fixed point, all 12 test suites + `SCRUB+GUARD`, 3x idle `smoke_stage1.py`, update `rules/RX开发约定.md` & `docs/todos_self_hosted.md` (`[x] DX-67`, `[x] AR-22`, clarify `AR-26`), then hand off `MVS-6` Blood benchmark audit & `MVS-7` to Plan 640.

## Track 1 (Shared AST Emit Prep — Codex Worker `plan639-emit-prep`)

- [x] **`--owns packages/genz/src/ast/emit`**:
    - Add `packages/genz/src/ast/emit/continue_loop.zx` (`continueLoop(mut ctx: Context): void`) and export alphabetically in `packages/genz/src/ast/emit/index.zx`.
    - Widen `packages/genz/src/ast/emit/result.zx` parameter `value: u32` -> `value: u32?`.
    - Run `zxc format --write`, `zxc lint`, and `git diff --check`.

## Track 2 (Parallel `mut` Rollout — Codex Workers `plan639-mem-emit` & `plan639-debug-flags`)

- [x] **Track 2A (`--owns packages/genz/src/analysis/mem_runtime`, Codex `plan639-mem-emit`)**:
    - Eliminate all 14 transition wrappers in `mem_runtime/stmt/` and remove `@/ast/statements/builder` from `mem_runtime/`.
    - Align `mem_runtime/model.zx`, `build.zx`, `finish.zx`, `ast/*.zx`, and all `mem_runtime/**/*.zx` emitters directly onto `mut s: RuntimeState` + `stmtPos(s)` + `@/ast/emit/`.
    - Replace `empty_tags`/`.concat(...)` loop buffers in `mem_runtime/ast/fold_branches.zx` with direct in-place `branch(s.context, ...)` emission.
    - Format & lint `packages/genz/src/analysis/mem_runtime`.
- [x] **Track 2B (`--owns packages/genz/src/analysis/rt_debug_flags,packages/genz/src/analysis/arena_runtime/declarations/methods/debug/flags.zx,packages/genz/src/analysis/store/epoch/rt_debug_flags.zx`, Codex `plan639-debug-flags`)**:
    - Migrate `rt_debug_flags/build.zx`, `model.zx`, and `index.zx` to `buildDebugFlags(mut ctx: Context, mut decls: Declarations, spec: BuildSpec): Output` using `@/ast/emit/`.
    - Update `arena_runtime/declarations/methods/debug/flags.zx` to mutate `s.context`/`s.declarations` in place (drop all 9 `s.context.*` field copies) and replace `inner`/`outer` `empty_tags` concat loops with direct in-place `assignment`/`branch` calls on `s.context`.
    - Update `store/epoch/rt_debug_flags.zx` caller cleanly; format & lint owned paths.
- [x] **Plan 639 Closeout Ownership Adjustments**:
    - Narrow `mem_runtime/ast/fold_branches.zx` loop cursor to `stmts`/`valid` via local `emitBranchCols` so `s.context.source` (`AstOrigin`) stays un-tainted in `types/definitions/build.rx:177`.
    - Upgrade `ast/declarations/table/variable.zx` to in-place `mut decls: Table` (`bool` result) shared by `growth/declarations/copy_trace.zx` and `rt_debug_flags/build.zx`.

## Track 3 (Documentation Boundary Clarification)

- [x] Clarify `genz` internal linear `mut` `build.zx` exemption in `rules/RX开发约定.md` (`编排复杂度与复用`) and `docs/todos_self_hosted.md` (`AR-26`), and check off `[x] DX-67` & `[x] AR-22`.

## Track 4 (Orchestrator Verification, Fixed Point, Tests, Smoke & Closeout)

- [x] Run `zxc format --check`, `zxc lint`, and `w638-stage3 --report-unreferenced --workspace` (`files=0 exports=0`).
- [x] Build `w639-stage1` (`ReleaseSmall`, `ZXC_RESIDENT_GENERATOR=0`, cleared `bootstrap-functions`) and pass 7 core suites (`test-mut`, `test-fs2b`, `test-bt17`, `test-map-set`, `test-m2a`, `test-m2b`, `test-arena`) on `w639-stage1`.
- [x] Build `w639-stage2 -> w639-stage3` and verify bit-exact equality (`wc -c`, `shasum -a 256`).
- [x] Clear all workspace `bootstrap-functions`, rebuild `packages/compiler` (`partitions=0` & default), `packages/pkgs`, `packages/cli`, and root `zig build`; record monolithic `functions.zig` & binary sizes.
- [x] Run all 12 test suites (4 sequential batches `< 8 GB` RSS) + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` `test-bt17`, plus 3x isolated idle `smoke_stage1.py`.
- [x] Verify health date, run `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`; update `.cleanup-keep`, clean stale bins, update docs, commit & push cleanly.
