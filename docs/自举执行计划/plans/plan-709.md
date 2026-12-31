# Plan 709 — `DX-119` + `KIT-6H`: Unified `fail-closed` Type/Alias Helpers, O(N) Indexed & Interprocedural Exclusive-`mut` COW Elimination, and Multi-Step Loop-Slot Direct Reuse

## Context & Goal

Following `wave-708.md` (`3c30bf853`, where `37/37` `packages/kit` RSS targets `<= 1.50x` Blood passed with `rss_over_1.50x=0`), `Plan 709` executes `DX-119` (`docs/todos_self_hosted.md:762`) together with `KIT-6H` first-principles midend optimizations (strict `AR-31`: zero edits to `packages/kit/`, zero edits to `packages/website/`, `PROD_ZIG = +0`):

1. **`DX-119` ① + ② (Unified `fail-closed` Type Reachability & `bounds/unwrap_scopes` Alias-Limit Unification)**:
    - Replace parallel `kind_*` BFS loops in `iter_lanes/cap_set_live.zx` (which had a `fail-open` `_ => []` default) and `placement/type_can_alias.zx` with a single shared `fail-closed` BFS `packages/genz/src/analysis/types/reachability/reaches.zx` built on `core/type_table/kind` + `types/reachability/{unary,aggregate,children}`.
    - Extend `packages/genz/src/analysis/bounds/unwrap_scopes.zx` with optional `limit?: u64` and `unwrap_widen?: bool`, returning `{ id: u32, aliases: Alias[], limit: u64 }`, and remove duplicate `peelOwner` + `lookupBefore` implementations from `iteration/hoist/{peel_field_owner,peel}.zx` and `aliases.slice(...)` trimming in `state_fields.zx`.
2. **`DX-119` ③ + ④ + `KIT-6H` Interprocedural Exclusive-`mut` `reserveExclusive` Elimination (`segment_tree_lazy`, `persistent_stack_share`, `persistent_vec_trie`, `history_time_travel`, `disjoint_set_uf`, `ordered_set_rank`, `ordered_map_btree`)**:
    - Replace `elem_only_mut.zx`'s depth-2 `hasInlineMultiply` AST heuristic with a general register-pressure criterion (pin `zx_mut_val_<sym>` when `sym` is read-modify-written via `Index` reads or maximum enclosing `Iteration` nesting depth is `<= 2`).
    - Pre-index `{ skipped: bool[], mutated_syms: u32[], call_rows: u32[] }` once in `O(N)` per body in `hoistable_cow.zx` + `hoistable_cow_call.zx`, eliminating repeated `0..table.kinds.length` scans inside `ResolveCall` and `PeelValue` (recovering the `+625ms` `smoke_stage1` `emit` delta) and hoisting single-write loop-free `mut` helpers.
    - Add `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_param.zx` using `caller_index` (`ProgramEnv` + full multi-hop `caller_index` in `function_init.zx` when `mut_masks[fn_idx] != 0`): when an internal `mut` parameter (or struct slice field) is called exclusively across all module callers with arguments initialized from provably exclusive constructors (`Array.filled`, `Array.withCapacity`, `[]`, `Copy`, exclusive `ListOperation`s, or internal constructor helpers returning them) and all mutations preserve `cap > 0 || len == 0`, skip `reserveExclusive` completely (both inline `indexAddress` and `cow_prelude`), allowing LLVM to inline small `mut` leaf helpers (`applySet`, `applyAdd`, `pullOne`, `pushOne`, `PersistentStack.{push,pop,release}`).
3. **`KIT-6H` Multi-Step & Conditional `carried_slot` + `heap` Provenance Direct Loop-Reuse + Wide-Input Pure Leaf Inlining (`vp_tree_metric`, `kd_tree_knn`, `inverted_index_gallop`, `quickselect` / swap loops)**:
    - Update `packages/genz/src/analysis/uniqueness/function/transfer/carried_slot.zx` to unwrap `ExpressionKind.Scope` and `TupleField(_, 0)` on buffer-preserving 2-tuple `ListOperation`s, preserve `s.linear` across intermediate same-region `Object`/`Tuple` step states (`s.arr[i] = ...; s.arr[i - 1] = ...`), and join `ExpressionKind.Conditional` branches when both arms reduce to the same carried `(owner, slot)`.
    - Extend `packages/genz/src/analysis/heap/{slot,leaf_list,slot_fast}.zx` so empty-list initializers (`[]` as `{ valid: true, allocated: false }`), 2-tuple list-allocating/preserving `ListOperation`s (`Push`/`Append` as `{ valid: true, allocated: true }`; `Reverse`/`Sort` preserving `previous`), and `UnaryOperator.Copy` on `Kind.List` satisfy `isHeapExpr`, enabling `collections/update` `direct` in-place element writes without `zx.duplicate`.
    - Raise `maximum_scalar_input_fields` in `packages/genz/src/analysis/entry/const.zx` from `5` to `8` so 6-field pure leaf helpers stay eligible, bump `fingerprint/const.zx` to `"zxc.zig.input.v124"`, and add midend codegen regression tests in `cz1_compact_codegen_test.zig`.

## Strictly Disjoint Concurrent Tracks (`Workspace="inherit"`, `Model="Gemini Helium (XHigh)"`)

- [x] **Track A — Shared `fail-closed` `types/reachability/reaches.zx` & `bounds/unwrap_scopes.zx` Alias-Limit Unification (`DX-119` ① + ②)**
    - `--owns`:
        - `packages/genz/src/analysis/types/reachability/index.zx`
        - `packages/genz/src/analysis/types/reachability/reaches.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/cap_set_live.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/type_can_alias.zx`
        - `packages/genz/src/analysis/bounds/unwrap_scopes.zx`
        - `packages/genz/src/analysis/bounds/bound_step_core.zx`
        - `packages/genz/src/analysis/iteration/hoist/peel_field_owner.zx`
        - `packages/genz/src/analysis/iteration/hoist/peel.zx`
        - `packages/genz/src/analysis/iteration/hoist/state_fields.zx`

- [x] **Track B — O(N) Indexed `hoistable_cow`, Principled `elem_only_mut` Register-Pressure Rule & Interprocedural Exclusive-`mut` `reserveExclusive` Elimination (`DX-119` ③ + ④ + `KIT-6H`)**
    - `--owns`:
        - `packages/genz/src/analysis/lower_state/model.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/function_init.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/finalize_target.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/elem_only_mut.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_call.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_param.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth_step.zx`

- [x] **Track C — Multi-Step/Conditional `carried_slot` + `heap` Provenance Direct Loop-Reuse, Wide-Input Leaf Limit & Midend Codegen Tests (`KIT-6H`)**
    - `--owns`:
        - `packages/genz/src/analysis/uniqueness/function/transfer/carried_slot.zx`
        - `packages/genz/src/analysis/heap/slot.zx`
        - `packages/genz/src/analysis/heap/leaf_list.zx`
        - `packages/genz/src/analysis/heap/slot_fast.zx`
        - `packages/genz/src/analysis/entry/const.zx`
        - `packages/compiler/src/backends/zig/fingerprint/const.zx`
        - `packages/test/tests/midend/cz1_compact_codegen_test.zig`

## Verification & Gate

1. Serial `ReleaseFast` `zxc` build using pinned `w703-stage3/bin/zxc-bootstrap`; `test_repo_rules.py`, `test-cz1`, `test-bt17`, `test-mut`, `test-ownership-contracts`, and all 7 `test-kit-*` suites pass.
2. Monolithic `ReleaseSmall -Dgenerated-partitions=0` `w709-stage1` build (`ZXC_MAX_RSS_MB=12288`) + 20s cool-down + `smoke_stage1.py` (`emit` time back down from `8.45s` toward `~7.8s`, `rss_curve` & `wall_curve` `PASS`) + temp artifact cleanup.
3. Isolated 37-workload `run_kit_bench.py --zxc zig-out/bin/zxc` (`37/37 PASS`, `failures=0`, `checksum_mismatches=0`, `rss_over_1.50x=0`, net drop in `lat_over_1.06x`), tick `[x] DX-119`, `check_repo_rules.py`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`, commit & push `origin/master`.
