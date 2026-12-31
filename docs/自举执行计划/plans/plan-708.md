# Plan 708 — `KIT-6G`: `mut` `noalias` & Inductive COW Hoisting, Stack-Backed List Literals, and Loop-State Preheader Bounds Hoisting

## Context & Goal

Following `wave-707.md` (`94669c12b`, where `36/37` `packages/kit` RSS targets `<= 1.50x` Blood passed, leaving only `inverted_index_gallop` at `3.55 / 2.30 MiB = 1.54x` Blood per `DX-118`), `KIT-6G` + `DX-118` target the instruction-level root causes behind `inverted_index_gallop` RSS and the remaining `> 1.06x` latency items via pure first-principles `packages/genz` and `packages/compiler` improvements (strict `AR-31`: zero edits to `packages/kit/`, zero edits to `packages/website/`, `PROD_ZIG = +0`).

### Verified Root Causes

1. **Un-hoisted `cap == 0` COW guards & missing `noalias` on exclusive `mut` parameters (`matrix_ikj_mul`, `history_time_travel`, `persistent_vec_trie`, `persistent_stack_share`, `deque_window`, `segment_tree_lazy`)**:
    - `hoistable_cow.zx` fails to peel `TupleField(_, 0)` and local `Reference`/`Control` bindings in `isExclusiveRhs` (missing `.push(x).value`, `.pop().value`, `.append(x)`, `.concat(xs).value`), and unconditionally rejects any `mut` parameter passed to a helper `Call` (blocking `cow_prelude` in `cloneLeaf`, `cloneBranch`, `releaseNode`, `pushBack`, `pushFront`), leaving `if (cap == 0 and len > 0) try reserveExclusive(...)` inside 32-way node-clone loops and blocking SIMD unrolling.
    - `mut` pointer parameters (`*T`, statically disjoint from all other parameters by `MVS-2` `E3`) lack Zig `noalias`, forcing LLVM to reload `input_0.*.ptr`/`len` after every element store and blocking `LoopVectorize` runtime non-overlap checks in `matrix_ikj_mul` `mulInto`.
2. **Heap `allocator.dupe` on non-escaping `no_grow` list literals `[e0, ..., ek]` (`vp_tree_metric`, `kd_tree_knn`, `interval_tree_stab`, `history_time_travel`, `suffix_array_lcp`)**:
    - Non-static, non-escaping, non-growing list literals (`const query: f64[] = [c0, c1, c2, c3]`) emit `try allocator.dupe(T, &[_]T{...})` on every query instead of reusing a function-level stack `[N]T` buffer (`zx_arr_buf_<row>`).
3. **Un-hoisted bounds checks on length-invariant loop-state slices (`s.<field>[s.i]`) and `<=` inclusive upper bounds (`s.i <= limit`) (`graph_csr_algos` `pageRank`, `suffix_array_lcp`, `segment_tree_lazy`, `deque_window`)**:
    - `iteration/hoist` (`KIT-6E`) only hoists outer slice bounds on `<` loops, leaving `if (idx >= s.<field>.len) return error.IndexOutOfBounds` inside counted loops over length-invariant state slices (`pageRank` `finalizeRank`, `suffix_array_lcp` `s3`/`s5`/`s8`, `segment_tree_lazy` `build`), blocking 8-wide NEON `fmul.2d`+`fadd.2d`, `@memcpy`, and `@memset`.

## Strictly Disjoint Concurrent Tracks (`Workspace="inherit"`, `Model="Gemini Helium (XHigh)"`)

- [x] **Track A — Register-Pinned `zx_mut_val_<sym>` for Element-Only `mut T[]` Parameters & Inductive `hoistable_cow` Across 2-Tuple Ops and Safe `mut` Callees**
    - `--owns`:
        - `packages/genz/src/analysis/lower_state/model.zx`
        - `packages/genz/src/analysis/lower_state/empty_symbols.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/enter_function_scope.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/finalize_target.zx`
        - `packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/enter_predicate.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/reserve_context.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/elem_only_mut.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/mutation_symbols.zx`
        - `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`
        - `packages/genz/src/analysis/functions/body/execute/prelude_request.zx`
        - `packages/genz/src/analysis/functions/body/execute/cow_prelude.zx`
        - `packages/genz/src/analysis/functions/body/execute/tpl_bufs.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_call.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx`
    - Deliverables:
        1. Keep signature parameters untouched (`input_k: *Slice(T)` without `noalias`), and for element-only `mut T[]` parameters (`kind_list` when `state_active && selected[type_id]`, mutated solely via direct `Index` writes with zero whole-slice `MutWrite`, zero `MutRef` forwarding, zero `MutProject`, and zero `Capture`), record `mut_val_origins[sym] = param_name`, rename body symbol `names[sym] = "zx_mut_val_<sym>"` with `mut_pointer_symbols[sym] = false`, run hoisted `cow_prelude` on `input_k.*`, and bind `const zx_mut_val_<sym> = input_k.*;` in `tpl_bufs.zx` so hot inner loops keep `.ptr`/`.len` in SSA registers and unlock LLVM `LoopVectorize` NEON vectorization (`matrix_ikj_mul` `mulInto` / `transposeInto`).
        2. Plumb `active_control?: Control` and `functions?: Functions` on `ProgramEnv` so `hoistable_cow.zx` peels `Scope`, `Reference`, and `TupleField(_, 0)` in `isExclusiveRhs`, and recursively verifies (depth `<= 4`) that `mut` helper `Call`s preserve the inductive $(s.\text{cap} > 0 \lor s.\text{len} == 0)$ invariant.

- [x] **Track B — Stack-Backed Non-Escaping `no_grow` `ExpressionKind.List` Literals Across Non-Aliasing Calls & Closed-Lane `Iteration` Liveness Narrowing**
    - `--owns`:
        - `packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement_retained.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/cross_arena.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/placement.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/has_stack_array_alloc.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/stack_array_list.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays_no_grow.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/type_can_alias.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/index.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/model.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/run.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/check.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/lanes_closed.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/iter_lanes/cap_set_live.zx`
        - `packages/genz/src/analysis/expressions/aggregate/execute/sequence_source.zx`
        - `packages/genz/src/analysis/expressions/aggregate/execute/sequence_list.rx`
        - `packages/genz/src/analysis/expressions/aggregate/execute/emit_stack_list.zx`
        - `packages/genz/src/analysis/state/list/emit/index.zx`
    - Deliverables:
        1. Select and lower non-empty, non-static, non-escaping, `no_grow` `ExpressionKind.List` literals (`1 <= count <= 128`, `<= 512B`, total `<= 1024B`) via `emit_stack_list.zx` + `recordTplBuf` into function-level `var zx_arr_buf_<id>: [<N>]<Elem> = undefined;`, and allow `isScalarStringSafeCall` calls in `stack_arrays_no_grow.zx` whose return type cannot transitively carry a slice aliasing the root list type (`vp_tree_metric`, `kd_tree_knn`, `inverted_index_gallop`).
        2. Narrow liveness across non-escaping `kind_object` `ExpressionKind.Iteration`s (`iter_lanes.zx` + `placement_retained.zx`) for closed loop-state lanes that never cross into sibling fields, routing per-iteration dead lanes (`InvertedIndex.build` `s1.seen`) to `zx_iteration_arena` and non-escaping outer lanes (`counts`, `pair_term`, `pair_doc`) to `zx_scratch_arena`.

- [x] **Track C — Counted-Loop Preheader Bounds Hoisting Across `control` Initializers, Single-Spread Step Objects, Length-Invariant State Slices & `<=` Bounds + Midend Tests**
    - `--owns`:
        - `packages/genz/src/analysis/iteration/workflow/execute/evaluate_step.rx`
        - `packages/genz/src/analysis/iteration/workflow/execute/hoist_bounds.zx`
        - `packages/genz/src/analysis/iteration/hoist/model.zx`
        - `packages/genz/src/analysis/iteration/hoist/analyze.zx`
        - `packages/genz/src/analysis/iteration/hoist/resolve_init.zx`
        - `packages/genz/src/analysis/iteration/hoist/peel.zx`
        - `packages/genz/src/analysis/iteration/hoist/peel_field_owner.zx`
        - `packages/genz/src/analysis/iteration/hoist/loop_idx.zx`
        - `packages/genz/src/analysis/iteration/hoist/state_fields.zx`
        - `packages/genz/src/analysis/iteration/hoist/resolve_limit.zx`
        - `packages/genz/src/analysis/iteration/hoist/collect.zx`
        - `packages/genz/src/analysis/iteration/hoist/match_check.zx`
        - `packages/genz/src/analysis/iteration/hoist/path.zx`
        - `packages/genz/src/analysis/iteration/hoist/emit_checks.zx`
        - `packages/genz/src/analysis/iteration/hoist/emit_path.zx`
        - `packages/compiler/src/backends/zig/fingerprint/const.zx`
        - `packages/test/tests/midend/cz1_compact_codegen_test.zig`
    - Deliverables:
        1. Pass `state_name` and `projected` into `hoist_bounds.zx`; detect length-invariant `kind_list` fields on non-projected struct loop states (`inv_state_fields`) and allow `s.<field>[s.i]` / `s.<field>[s.i + off]` and `s.<field>.length` in `path.zx` + `emit_path.zx`.
        2. Support `BinaryOperator.LessEqual` (`s.i <= limit`) when `limit` cannot overflow `u64 + 1` (compile-time constant `< u64.max`, or unsigned `u8`/`u16`/`u32` expression).
        3. Bump cache fingerprint `"zxc.zig.input.v120" -> "zxc.zig.input.v123"` and add 3 midend codegen regression tests in `cz1_compact_codegen_test.zig` covering Tracks A, B, and C.

- [x] **Track D (`DX-118`) — `run_kit_bench.py` `RSS/B` Column & Automatic `rss_over_1.50x` / `lat_over_1.06x` Summary**
    - `--owns`:
        - `scripts/run_kit_bench.py`
        - `scripts/test_repo_rules.py`
        - `docs/自举执行计划/waves/wave-707.md`
        - `docs/自举执行计划/HANDOFF.md`
        - `docs/todos_self_hosted.md`

## Verification & Gate

1. Serial `ReleaseFast` `zxc` build using pinned `w703-stage3/bin/zxc-bootstrap`; `test_repo_rules.py`, `test-cz1`, `test-bt17`, `test-mut`, `test-ownership-contracts`, and all 7 `test-kit-*` suites pass.
2. Monolithic `ReleaseSmall -Dgenerated-partitions=0` `w708-stage1` build (`ZXC_MAX_RSS_MB=12288`) + 20s cool-down + `smoke_stage1.py` (`rss_curve` & `wall_curve` `PASS`) + temp artifact cleanup.
3. Isolated 37-workload `run_kit_bench.py --zxc zig-out/bin/zxc` (`37/37 PASS`, `failures=0`, `checksum_mismatches=0`, `rss_over_1.50x=0`), `check_repo_rules.py`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`, commit & push `origin/master`.
