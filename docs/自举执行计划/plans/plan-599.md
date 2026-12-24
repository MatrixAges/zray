# Plan 599: `MVS-0` Go/No-Go Prototype + `AR-32` / `AR-22` Compiler Slimming & `DX-43` Benchmark Alignment

## Goals

1. **`MVS-0` / `TK-0` Prototype Go/No-Go**: Validate handwritten `inout` / 24B single-owner / `Map.getOrPutDefaultPtr` / graded `zx.Arena` Zig lowering on `nested_map_vec_mut`, `alloc_churn_mixed`, `str_push`, `forest_lru_64x64`, and `ast_enum_fold` (`<= 1.06x` Blood time, `<= 1.50x` Blood RSS, 100% checksum parity, sharp binary symbol & size reduction).
2. **`AR-32` Traverser Consolidation**: Unify the 4 redundant traversers (`collections/update/drop_*`, `tasks/parallel/execute/map/{owned_*,set_owned_*,scope_binding,tree_links,branch_exclusion}`, `scope/bindings/reuse_*`, and `iteration/assignment/{can_reuse_empty_slice,reset_alias,reset_taint,unwrap_constant}`) into `packages/genz/src/analysis/uniqueness/owned/` consuming shared IR facts directly (zero `AstLog` string tainting, 100% fail-closed budgets).
3. **`AR-22` Runtime AST Deduplication**: Extract `packages/genz/src/analysis/runtime_ast/` and eliminate all 15 duplicate `ast/*.zx` groups across `arena_runtime`, `parallel_map_runtime`, `page_region_runtime`, `vector_runtime`, `map_runtime`, and `mem_runtime`.
4. **`DX-43` Benchmark Group & Headroom Fix**: Remove cross-group `BT-17`/`BT-25` misbindings from `BT-16` in `skills/blood-as-teacher/scripts/{run_bench,run_subsystems}.py` and reclaim `smoke_stage1.py` headroom below `12.0s / 1200MB`.

## Phase 1 Tracks (Strictly Disjoint `--owns`)

- [x] **Track A (`tmp/blood-as-teacher-lab/inout_proto/`, `skills/blood-as-teacher/scripts/{run_bench,run_subsystems}.py`)**: Handwritten `MVS-0` Zig prototype (`zx_proto.zig` + `main.zig`) covering all 5 workloads + `DX-43` `BT-16` script fixes.
- [x] **Track B (`packages/genz/src/analysis/runtime_ast/`, `arena_runtime/`, `parallel_map_runtime/`, `page_region_runtime/`, `vector_runtime/`)**: Extract unified `runtime_ast/` (`model.zx`, shared AST builders, `index.zx`) and migrate `arena_runtime`, `parallel_map_runtime`, `page_region_runtime`, `vector_runtime`, deleting all duplicate `ast/*.zx`.
- [x] **Track C (`packages/genz/src/analysis/uniqueness/owned/`, `collections/update/`, `tasks/parallel/execute/map/`, `scope/bindings/`, `iteration/assignment/`, `iteration/workflow/execute/{assignment.rx,assignment_input.zx}`)**: Build `uniqueness/owned/` unified IR fact module (fail-closed) and rewire all 4 callers, physically deleting 43 redundant traverser files.

## Phase 2 Tracks (Strictly Disjoint `--owns`)

- [x] **Track B2 (`packages/genz/src/analysis/map_runtime/`)**: Migrate `map_runtime/declarations/` to `@/analysis/runtime_ast` and delete 19 duplicate `map_runtime/declarations/ast/*.zx`.
- [x] **Track B3 (`packages/genz/src/analysis/mem_runtime/`)**: Migrate `mem_runtime/` to `@/analysis/runtime_ast` and delete 6 overlapping `mem_runtime/ast/*.zx`.

## Serial Verification & Finalization

- [x] Hot-path fast paths in `uniqueness/owned/{reuse_loop,reuse_reset,drop_safe,map_set_owned}.zx` & `callee_drop_safe.zx`; compiler build (`ReleaseSmall` `bootstrap-stage test`), CLI install (`ReleaseSafe`), `test-bt17` (5/5) & 8 core suites + `test-ownership-contracts` all pass.
- [x] `MVS-0` isolated benchmark vs `blood_bench_bin` (`<= 1.01x` time, `<= 1.03x` RSS, `423.9 KB` vs `713.5 KB`, `GO`).
- [x] 3× isolated `smoke_stage1.py` (`11.92–11.97s`, `537–588MB`, `15.42MB`, `PASS`) + `run_bench.py --only alloc_churn_mixed,str_push,nested_map_vec_mut`.
- [x] Update `docs/zx_inout_mutable_value_semantics_plan.md`, `docs/todos_self_hosted.md`, `wave-599.md`, `HANDOFF.md`.
- [x] `npm run format`, `format:check`, `test:rules`, `check_repo_rules.py`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`, commit & push.
