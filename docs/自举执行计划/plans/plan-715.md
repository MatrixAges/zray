# Plan 715 — `DX-122` + `KIT-6M`: Unified `ir_lookup` `MutBind` Resolution, `< 260L` IR/Mutation Modular Split, Single-Pass `scanExprFlags` & `Match`-Birth / `Tuple` Loop-Leaf Codegen

## Context & Goal

Following `58b79758a` (`KIT-6L`, `smoke_stage1` `wall=12.06s`, `emit=7,980ms`, `max_rss=274MB`, `bin=15.84MB`, `kit_4way` `reserveExclusive` `143 -> 36`), this plan closes `[x] DX-122` (`docs/todos_self_hosted.md:765`) end-to-end while advancing `KIT-6M` first-principles codegen on the remaining `kit_4way` hot loops:

1. **`ir_lookup.zx` `MutBind` Unification & Zero Duplicate `Scope` Scans (`DX-122` ①)**:
    - Extend `LookupQuery.ScopeBindingRhs` (`include_mut_bind?: bool`) and `LookupQuery.ScopeBindingByRhs` (`control?: Control`) via `analysis/ir/lookup/ir_control_bind.zx` (preserving `decodeOptional` `none_id` filtering), removing the duplicate `mut_bind_symbols` loop in `analysis/ir/peel.zx` and replacing `mutation/mut_project_target.zx`'s 72-line full-table `Kind.Scope` scan (`O(M*N)` inside `hoistable_cow`).
2. **Modular Split of All 6 Near-360L IR/Exclusivity Files + `ExpressionKind.Match` Fresh-Birth Proof (`DX-122` ② + `KIT-6M`)**:
    - Split `analysis/ir/peel.zx` (`357L`), `mutation/hoistable_cow_rhs.zx` (`355L`), `mutation/exclusive_mut_birth_step.zx` (`351L`), `mutation/exclusive_mut_param.zx` (`350L`), `mutation/hoistable_cow.zx` (`349L`), and `mutation/hoistable_cow_call.zx` (`344L`) by single responsibility so every file stays `<= 260L`.
    - Add shared `analysis/ir/match_arms.zx` (`matchResultArms`) and wire `ExpressionKind.Match` branch peeling into both `exclusive_mut_birth_step.zx` and `hoistable_cow_rhs.zx`, eliminating the remaining hoisted `reserveExclusive` guards on `match`-initialized buffers (`top_k`, `skip_list`).
3. **Single-Pass `scanExprFlags` & Tightened `MutProject`-Gated Local `mut` Env (`DX-122` ④)**:
    - Add `analysis/ir/scan_flags.zx` (`scanExprFlags`) to replace 3x `.includes(...)` passes in `function_init.zx`, `entry_init.zx`, `finalize_target.zx`, and `prepare_step.zx`, and gate pure-function `local_mut_index` / `entry_local_mut` on `has_mut_proj` (`ExpressionKind.MutProject`).
4. **Packed-ABI Pure Scalar Loop-Leaf, Nested Scalar `record_result`, `88`-Expr `mut` Leaf & Single-Call `thin_wrapper` Guard (`DX-122` ③ + `KIT-6M`)**:
    - Generalize `loop_leaf_ok` in `entry/inlined.zx` to `input_kind == Kind.Tuple || (wide && scan.has_switch)` with `maximum_loop_leaf_expressions = 160` (covering `vp_tree/metricDist`, `suffix_array/comparePattern`, and `interval_tree` / spatial tuple-input scalar reductions while preserving `cz1` & `MVS-5`), cap `thin_wrapper` at `scan.call_count == 1`, raise `maximum_mut_leaf_expressions` to `88` (`linked_list/moveToFront`), and allow 1-level nested scalar objects (`<= 4` total scalar leaves) in `entry/record_result.zx` (`persistent_stack/pop`).

## Shared Helpers Ownership (`AR-31`)

- `LookupQuery.ScopeBindingRhs({ ..., include_mut_bind?: bool })` & `LookupQuery.ScopeBindingByRhs({ ..., control?: Control })` -> owned exclusively by **Track A** (`analysis/ir/lookup/`), consumed by **Track B** (`mut_project_target.zx`).
- `matchResultArms` & `scanExprFlags` -> owned exclusively by **Track A** (`analysis/ir/{match_arms,scan_flags,index}.zx`), `matchResultArms` consumed by **Track B** (`exclusive_mut_birth_step.zx`, `hoistable_cow_rhs.zx`).

## Hard Constraints

- `+0 B` inline size growth on `EmitState`, `LowerState`, `ProgramEnv`, `PlacementState`, and `SymbolTables`.
- `AR-31`: Zero edits to `packages/kit/`; zero edits to `packages/website/`; `PROD_ZIG <= 0`.
- Every modified/created `.zx` file `<= 260` lines (well below `360`), zero comments, `zxc format --check` and `zxc lint` clean.
- Subagents NEVER run `zig build`; all builds, tests, isolated 37-workload `kit_4way` runs, and `smoke_stage1.py` run serially in master.

## Disjoint Concurrent Tracks

- [x] **Track A — `analysis/ir/` `MutBind` Lookup, `peel_chain` / `match_arms` / `scan_flags` & Single-Pass Driver Scans** (`--owns`: `packages/genz/src/analysis/ir/index.zx`, `packages/genz/src/analysis/ir/peel.zx`, `packages/genz/src/analysis/ir/peel_chain.zx`, `packages/genz/src/analysis/ir/match_arms.zx`, `packages/genz/src/analysis/ir/scan_flags.zx`, `packages/genz/src/analysis/ir/lookup/ir_lookup.zx`, `packages/genz/src/analysis/ir/lookup/ir_control_bind.zx`, `packages/genz/src/analysis/module/workflow/execute/driver/function_init.zx`, `packages/genz/src/analysis/module/workflow/execute/driver/entry_init.zx`, `packages/genz/src/analysis/module/workflow/execute/driver/finalize_target.zx`, `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`)
    - Unify `mut_bind` lookup in `ir_lookup.zx` + `ir_control_bind.zx`, split `peel.zx` -> `peel.zx` + `peel_chain.zx` (`<= 230L`), add `match_arms.zx` + `scan_flags.zx`, and wire single-pass `scanExprFlags` (`has_mut_proj`-gated local `mut` env) across all 4 driver files.
- [x] **Track B — `mutation/` 5-File Modular Split, `ScopeBindingByRhs` `MutProject` Dedup & `Match` Fresh-Birth Proof** (`--owns`: `packages/genz/src/analysis/tasks/parallel/execute/mutation/mut_project_target.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_scan.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_call.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_peel.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_rhs.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_rhs_step.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth_step.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth_match.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_param.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_origin.zx`)
    - Replace `mut_project_target.zx` `Scope` scan with `LookupQuery.ScopeBindingByRhs`, split all 5 `344–355L` `mutation/` files to `<= 240L`, and support `ExpressionKind.Match` via `matchResultArms` in `exclusive_mut_birth_step.zx` and `hoistable_cow_rhs.zx` / `hoistable_cow_rhs_step.zx`.
- [x] **Track C — Packed-ABI Loop-Leaf, Nested Scalar `record_result`, Single-Call `thin_wrapper` Guard & `Match`-Birth Regression Test** (`--owns`: `packages/genz/src/analysis/entry/const.zx`, `packages/genz/src/analysis/entry/inlined.zx`, `packages/genz/src/analysis/entry/record_result.zx`, `packages/test/tests/ownership/mut_lowering_test.zig`)
    - Update `entry/const.zx` (`maximum_mut_leaf_expressions = 88`, `maximum_loop_leaf_expressions = 160`), `entry/inlined.zx` (`Tuple || (wide && has_switch)` `loop_leaf_ok` + `scan.call_count == 1` `thin_wrapper`), `entry/record_result.zx` (1-level nested scalar object support `<= 4` total leaves), and add `KIT-6M` `match`-initialized `mut` struct zero-`reserveExclusive` test in `mut_lowering_test.zig`.
- [x] **Master Integration — Fingerprint Bump, `[x] DX-122`, Serial Build, Tests, Isolated `kit_4way` & `smoke_stage1.py`** (`--owns`: `packages/compiler/src/backends/zig/fingerprint/const.zx`, `docs/`)
    - Bump Zig backend cache fingerprint (`v131 -> v132`), verify all 11 test suites, run isolated 37-workload `run_kit_bench.py` and monolithic `ReleaseSmall` `smoke_stage1.py`, and check `[x] DX-122` in `docs/todos_self_hosted.md`.
