# Plan 711 — `DX-120`: Program-Level Shared `caller_index`, Per-Function `mut` Proof Memoization, Lazy `iter_lanes` Indexing & `smoke_stage1.py` Cumulative Climb Guard

## Context & Goal

Following `wave-710.md` (`6abccdc7b`) and the remediation directive in [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) / [todos_self_hosted.md](../../todos_self_hosted.md) `DX-120`, `smoke_stage1` `emit` sits at `8,944 ms` (`wall = 13.04 s` vs `w707` `emit = 7,822 ms` / `wall = 11.86 s` while module count only grew `12,157 -> 12,176` = `+0.16%`). Direct code inspection confirms all four `DX-120` root causes:

1. **Redundant Per-Function & Entry `caller_index` Rebuilds**:
    - `packages/genz/src/analysis/facts/collect_errors.rx:14-21` **already computes** full program `caller_index` (`single_target: null`) once per program on a background worker thread, then discards it instead of retaining `caller_entry_calls`, `caller_offsets`, and `caller_ids` into `Analysis` -> `ProgramContext`.
    - Consequently, `entry_init.zx` and `function_init.zx` (`init_emit.zx`) repeatedly rescan up to `65,536` expressions across all functions in the program to rebuild `caller_index` on every entry and every `mut_index || bounds_hit` function.
2. **Unmemoized `exclusiveMutParam` / `hoistableCow` / `buildSummary` / `collectMutatedSyms` Scans & Duplicate `samePath`**:
    - `place.zx` invokes `exclusiveMutParam` and `hoistableCow` directly on every `ExpressionKind.Index` site without per-`(sym, field_path)` memoization on `PlacementState`, and `hoistable_cow.zx` / `hoistable_cow_call.zx` re-run `buildSummary` (`Array.filled(n, false)` + full scan) and `collectMutatedSyms` (full scan) on every body visit during interprocedural `exclusiveMutParam` / `exclusiveMutBirth` traversal, while `exclusive_mut_param.zx` and `exclusive_mut_birth.zx` duplicate `samePath`.
3. **Eager 7-Table `buildIndex` Allocation & Linear BFS `includes` in `iter_lanes`**:
    - `iter_lanes/run.zx` allocates 7 `Array.filled` CSR tables in `buildIndex` plus `owner` and `fo` (`9` heap arrays) on every function containing any `ExpressionKind.Iteration`, even when zero `Iteration` rows satisfy `kind_object`, `1 <= fc <= 16`, `roots[r] != func_escape`, and distinct raw `init`/`step` object spines; `lanes_closed.zx` uses linear `bfs.v.includes(id)` inside its per-field BFS.
4. **Cumulative Normalized Climb Blindspot in `scripts/smoke_stage1.py`**:
    - `evaluate_wall_curve` only flagged single-step spikes (`> 1.2s` and `> 12%`) or 3 consecutive steps each `>= +5.0%`, letting multi-step climbs such as `+5.5%` + `+4.2%` (`+10.0%` / `+1.18s` above the recent code-size-normalized 15-wave low) pass unchecked.

## Strictly Disjoint Concurrent Tracks (`Workspace="inherit"`, `Model="Gemini Helium (XHigh)"`)

- [x] **Track A — Program-Level Shared `caller_index` Retention & Reuse (`PROD_ZIG <= 0`)**
    - `--owns`:
        - `packages/genz/src/analysis/facts/model.zx`
        - `packages/genz/src/analysis/facts/function_errors.zx`
        - `packages/genz/src/analysis/facts/collect_errors.rx`
        - `packages/genz/src/analysis/facts/retain.zx`
        - `packages/genz/src/analysis/lower_state/driver.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/function_init.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/entry_init.zx`
        - `packages/genz/src/zx/function_analysis.zig`
        - `packages/genz/src/zx/function_analysis/generated.zig`
        - `packages/genz/src/zx/lower.zig`

- [x] **Track B — Per-Function `MutDecision` & Interprocedural `BodyMemo` Cache + Shared `samePath`**
    - `--owns`:
        - `packages/genz/src/analysis/lower_state/model.zx`
        - `packages/genz/src/analysis/lower_state/index.zx`
        - `packages/genz/src/analysis/lower_state/empty_placement.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/mut_memo.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_call.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_param.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth_step.zx`

- [x] **Track C — Lazy `iter_lanes` Spine Pre-Filter & O(1) Stamp Visited Set + `smoke_stage1.py` 15-Wave Normalized Cumulative Climb Check & Unit Tests**
    - `--owns`:
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/model.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/run.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/check.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/lanes_closed.zx`
        - `scripts/smoke_stage1.py`
        - `scripts/test_repo_rules.py`

- [x] **Phase 2A (from Cold `ZXC_PROFILE=1` Diagnosis) — Gate `LowerState.env` Program Tables & `active_control` on `mut_index` / Indexed Loops**
    - `--owns`:
        - `packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/function_init.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/entry_init.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/finalize_target.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`

- [x] **Phase 2B (from Cold `ZXC_PROFILE=1` Diagnosis) — Lazy Copy-on-Write `unwrap_scopes.zx`, `hoist_bounds.zx` Unproven-Access Precheck & Deferred `isBodySafe`**
    - `--owns`:
        - `packages/genz/src/analysis/bounds/unwrap_scopes.zx`
        - `packages/genz/src/analysis/iteration/workflow/execute/hoist_bounds.zx`
        - `packages/genz/src/analysis/iteration/hoist/analyze.zx`

- [x] **Phase 3A (Inline `@sizeOf(EmitState)` `-1,088 B` Shrink) — Box Cold `ProgramEnv` & `PlacementState` Fields into `0..1`-Element Slices (`extra: ProgramExtra[]`, `mut_cache: MutPlacement[]`)**
    - Root cause confirmed by Phase 2 measurement: in Zig, optional value structs `?Functions` (`264 B`) + `2x ?Control` (`688 B`) + `?Expressions` (`104 B`) + `?[]const bool` (`24 B`) + `?u32` (`8 B`) still occupy `1,088 B` inline inside `LowerState` even when `null`, adding `~1.08 ms/byte` (`+630 ms` in `w708` for `+592 B`, `+498 ms` in `w709` for `+480 B`, `+59 ms` in `w711` for `+16 B`) across millions of by-value `EmitState` returns during `06b_funcs_done`. Replacing inline cold fields with `extra: ProgramExtra[]` (`16 B`) and `mut_cache: MutPlacement[]` (`16 B`) shrinks `@sizeOf(EmitState)` by `-1,088 B` back to `w707` layout size.
    - `--owns`:
        - `packages/genz/src/analysis/lower_state/model.zx`
        - `packages/genz/src/analysis/lower_state/index.zx`
        - `packages/genz/src/analysis/lower_state/init.zx`
        - `packages/genz/src/analysis/lower_state/empty_placement.zx`
        - `packages/genz/src/analysis/lower_state/ops/record_hoisted_cow.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/finalize_target.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`

- [x] **Phase 3B (Inline `@sizeOf(EmitState)` `-1,088 B` Shrink) — Update `ProgramExtra[]` & `MutPlacement[]` Readers in Prelude, Hoist & Mutation**
    - `--owns`:
        - `packages/genz/src/analysis/functions/body/execute/tpl_bufs.zx`
        - `packages/genz/src/analysis/iteration/workflow/execute/hoist_bounds.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_param.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx`
    - Includes cross-`Index`-site `BodyMemo` persistence inside `MutPlacement` (`+0 B` inline cost on `EmitState`) and restores the 4 `///` field doc comments in `packages/genz/src/zx/function_analysis.zig` (`PROD_ZIG = -5 <= 0`).

## Verification & Gate

1. Bump `packages/compiler/src/backends/zig/fingerprint/const.zx` (`v125 -> v126`), then run serial `ReleaseFast` `zxc` build using pinned `w703-stage3/bin/zxc-bootstrap`; `test_repo_rules.py`, `test-cz1` (`89/89`), `test-bt17`, `test-mut`, and `test-ownership-contracts` (`166/166`) all pass (`PROD_ZIG <= 0`, zero edits to `packages/kit/` or `packages/website/`).
2. Monolithic `ReleaseSmall -Dgenerated-partitions=0` `w711-stage1` build (`ZXC_MAX_RSS_MB=12288`) + 20s cooldown + isolated `smoke_stage1.py`: verify `emit` drops back to `~7.8–8.0s` (`wall` drops back to `~11.8–12.1s`, passing the new 15-wave normalized cumulative climb guard!) and `RSS` stays healthy (`~273–276MB`).
3. Tick `[x] DX-120` in `docs/todos_self_hosted.md`, update `docs/behavior_health_diagnosis.md` / `wave-711.md` / `HANDOFF.md`, pass `check_repo_rules.py` and `audit_wave.py --base HEAD --diagnosis-gate --check-serve`, commit & push `origin/master`.
