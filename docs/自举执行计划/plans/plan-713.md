# Plan 713 — `DX-121` Shared IR Peeling & Tuple-Scope Index Cleanup + `KIT-6` Live-Caller & Deep Exclusivity Proving

## Context & Goal

Following `1b48295b5` (`smoke_stage1` `wall=11.95s`, `emit=7,923ms`, `max_rss=273MB`, `37/37` `kit_4way` `rss_over_1.50x=0`), this plan closes all three cleanup items in `DX-121` (`docs/todos_self_hosted.md:764`) together with four first-principles `packages/genz` exclusivity root causes uncovered in generated Zig for `disjoint_set_uf`, `segment_tree_lazy`, `deque_window`, `ordered_set_rank`, `persistent_vec_trie`, and `history_time_travel`:

1. **`DX-121` Shared `Scope` Peeling, `analysis/ir/peel.zx` Promotion, Single-Pass Tuple-Scope Index & Named `entry/const.zx` Constant**:
    - Extend `packages/genz/src/analysis/ir/unwrap_scopes.zx` with `table.lhs[s.cur] < table.extra.length` bounds protection and `empty_only?: bool`, eliminating all 3 duplicate `Scope`-peeling loops (`mutation/ir_peel.zx:peelScopeResult`, `alias_tuple_source.zx:unwrapEmptyScopes`, `alias_tuple_reach.zx:mutPlaceSafe`).
    - Promote `packages/genz/src/analysis/tasks/parallel/execute/mutation/ir_peel.zx` to `packages/genz/src/analysis/ir/peel.zx` (re-exported via `analysis/ir/index.zx`) and `git rm` `mutation/ir_peel.zx`.
    - Precompute a single-pass `TupleScopeIndex` on demand once per `alias_borrowed.zx` scope (only when `TupleField` candidates exist) and iterate `alias_tuple_escape.zx` solely over compact reachable `order: u32[]` returned by `alias_tuple_reach.zx` instead of repeated `0..n` scans.
    - Replace hardcoded `64` in `packages/genz/src/analysis/entry/inlined.zx` with `maximum_mut_leaf_expressions: u64 = 64` in `packages/genz/src/analysis/entry/const.zx`.
2. **`KIT-6` First-Principles Mutation Exclusivity & Live-Caller Reachability Fixes**:
    - **Live-caller pruning in `bounds/caller_index.zx`**: `caller_index.zx` previously indexed dead/unemitted sibling functions in imported library modules (such as unused `disjoint_set/groups`, `segment_tree/pointUpdate`, `deque/fromSlice`, `ordered_set/clear`), causing `exclusiveMutParam` to see callers with `has_caller == false` and abort exclusivity across shared helpers. Prune indexed callers to functions transitively reachable from `entry_expressions` and non-internal (`!internal[f]`) exported roots.
    - **`Kind.Field` stepping in `hoistable_cow_rhs.zx` (`stepBodyNode`) & `CaptureRef` in `peelValue`**: Handle post-SROA `Field(Reference(s_mid), field)` nodes when `rp.length < 3`, proving `dq.items = loop(...)` exclusivity in `deque/ensure_capacity.zx`.
    - **Loop-capture `TupleField` peeling in `exclusive_mut_birth_step.zx` (`stepFrame`)**: Resolve `CaptureRef` at the top of `stepFrame` so outer arrays captured into `loop` `return: s => ({ ..., sizes, lazy_add, lazy_set, has_set })` trace back to their `Array.filled` / `Array.withCapacity` allocations.
    - **Co-inductive `visited` cycle deduplication & depth-12 `mut` call chains in `hoistable_cow.zx` / `hoistable_cow_call.zx`**: Deduplicate visited `(fn_id, sym, path)` targets in `hoistable_cow.zx` and raise `resolveCall` depth cutoff from `4` to `12`, unlocking 5-level `segment_tree` call chains and recursive `persistent_vec` helpers.

## Hard Constraints

- `+0 B` inline size growth on `EmitState`, `LowerState`, `ProgramEnv`, `PlacementState`, and `SymbolTables`.
- `AR-31`: Zero edits to `packages/kit/`; zero edits to `packages/website/`; `PROD_ZIG <= 0`.
- Every `.zx` file `<= 360` lines, zero comments, `zxc format --check` and `zxc lint` clean.
- Subagents NEVER run `zig build`; all builds, tests, isolated 37-workload `kit_4way` runs, and `smoke_stage1.py` run serially in master.

## Disjoint Concurrent Tracks

- [x] **Track A — `unwrapScopes` Bounds/`empty_only` Unification & Single-Pass Tuple-Scope Index / Compact Escape** (`--owns`: `packages/genz/src/analysis/ir/unwrap_scopes.zx`, `packages/genz/src/analysis/scope/bindings/`)
    - Extend `analysis/ir/unwrap_scopes.zx` with `empty_only?: bool` and `table.lhs[s.cur] < table.extra.length`.
    - Build `TupleScopeIndex` once on demand in `alias_borrowed.zx` filtered exclusively to `want_syms` (with zero-allocation early abort when single-symbol `TupleField` destructuring binds a non-`Tuple` expression such as `list.pop()`), consume it in `alias_candidate.zx` / `alias_tuple_source.zx`, remove `unwrapEmptyScopes`, remove duplicate `Scope` peeling in `alias_tuple_reach.zx`, return `order: u32[]` from `alias_tuple_reach.zx`, and iterate only `order` in `alias_tuple_escape.zx`.
- [x] **Track B — Promote `analysis/ir/peel.zx` & Deep/Loop-Capture/Field-SROA Mutation Exclusivity** (`--owns`: `packages/genz/src/analysis/ir/index.zx`, `packages/genz/src/analysis/ir/peel.zx`, `packages/genz/src/analysis/tasks/parallel/execute/mutation/`)
    - Promote `mutation/ir_peel.zx` to `analysis/ir/peel.zx` delegating `ScopeResult` to `unwrapScopes({ table, start, limit: 8 })`, re-export `{ irPeel, PeelQuery }` from `analysis/ir/index.zx`, update `mutation/` imports, and remove `mutation/ir_peel.zx`.
    - Add `CaptureRef` peeling to `exclusive_mut_birth_step.zx` (`stepFrame`) and `hoistable_cow_call.zx` (`peelValue`), handle `Kind.Field` (`rp.length < 3`) in `hoistable_cow_rhs.zx` (`stepBodyNode`), add `visited: CowTarget[]` cycle deduplication in `hoistable_cow.zx`, and raise `resolveCall` depth cutoff from `4` to `12` in `hoistable_cow_call.zx`.
- [x] **Track C — Named `maximum_mut_leaf_expressions`, Live-Caller `caller_index` Pruning & Ownership Regression Test** (`--owns`: `packages/genz/src/analysis/entry/const.zx`, `packages/genz/src/analysis/entry/inlined.zx`, `packages/genz/src/analysis/bounds/caller_index.zx`, `packages/genz/src/analysis/bounds/caller_live.zx`, `packages/test/tests/ownership/mut_lowering_test.zig`)
    - Export `maximum_mut_leaf_expressions: u64 = 64` in `entry/const.zx` and consume it in `entry/inlined.zx`.
    - Add `bounds/caller_live.zx` and prune dead/unemitted functions from caller edges and expression budget counting (`fn_count <= 2,048` O(1) guard + `262,144` live expressions) in `bounds/caller_index.zx` (both full CSR graph and `buildSingleTarget`).
    - Add end-to-end regression test in `mut_lowering_test.zig` verifying zero `zx.reserveExclusive` emission across a 5-level `mut` call chain + unused dead sibling caller + loop-captured `return:` arrays + `items = loop(...)` reassignment.
- [x] **Master Integration — Fingerprint Bump, Serial Build, Tests, Isolated 37-Workload `kit_4way` & `smoke_stage1.py`** (`--owns`: `packages/compiler/src/backends/zig/fingerprint/const.zx`, `docs/`)
    - Bump Zig backend cache fingerprint (`v127 -> v128`), build `ReleaseFast` `zxc`, run `test-cz1 test-mut test-bt17 test-ownership-contracts` + `test-kit-*`, measure isolated 37-workload `run_kit_bench.py` and verify `ReleaseSmall` monolithic `smoke_stage1.py`.
