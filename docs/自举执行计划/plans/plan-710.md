# Plan 710 — `KIT-6I`: Multi-Field Exclusive-`mut` Paths & Destructuring Peeling, 256-Slot Stack Arrays & Pre-Sized Growing List Seeds, and Unboxed Multi-Capture Loops

## Context & Goal

Following `wave-709.md` (`19803c9b6`, where `[x] DX-119` + `KIT-6H` landed with `37/37` `packages/kit` workloads at `rss_over_1.50x=0`, `persistent_stack_share -49.6%`, `matrix_ikj_mul 0.98x` Zig, `persistent_map_hamt 1.02x` Zig, `fenwick_prefix 1.05x` Zig), direct inspection of emitted `.zig` for the remaining `> 1.06x` hotspots (`segment_tree_lazy`, `persistent_stack_share`, `linked_list_churn`, `history_time_travel`, `persistent_vec_trie`, `ordered_set_rank`, `interval_tree_stab`, `vp_tree_metric`, `fuzzy_map_myers`) revealed three systemic `genz` root causes (strict `AR-31`: zero edits to `packages/kit/`, zero edits to `packages/website/`, `PROD_ZIG = +0`):

1. **Nested Loop-State `mut s.<container>` Paths, `control.destructure_*` Peeling & Multi-Loop Constructor Depth (`segment_tree_lazy`, `persistent_stack_share`, `linked_list_churn`, `history_time_travel`, `persistent_vec_trie`, `ordered_set_rank`, `disjoint_set_uf`)**:
    - `exclusive_mut_param.zx:257` restricted field arguments to `w.third.is_null && uk == ExpressionKind.Field`, rejecting callers that store a container struct inside a loop state field (`mut s.st`, `mut s.pool`, `mut s.list`, `mut s.hist`, `mut s.s`) when the callee indexes a slice field on that container (`st.sum[node]`, `2`-level path `[st_pos, sum_pos]`).
    - `hoistable_cow_call.zx` (`peelValue`) and `exclusive_mut_birth_step.zx` only queried `ScopeBindingRhs` (`ExpressionKind.Scope` + `control.constant_symbols`), missing top-level 2-tuple destructuring statements (`const [next_vals, id] = pool.values.append(val)` and `const [next_free, idx] = pool.free.pop()`) recorded in `control.destructure_{first,count,symbols,values}` (`pos == 0`).
    - `exclusive_mut_birth_step.zx:51` capped depth at `d > 4`, stopping 2 hops short of `Array.filled` inside 2-loop constructor helpers such as `SegmentTree.fromValues`.
2. **`256`-Entry (`2048 B`) Exact `stack_arrays` & Pre-Sized (`cap = 16`) Growing Dynamic List Seeds (`fuzzy_map_myers`, `interval_tree_stab`, `vp_tree_metric`, `kd_tree_knn`, `bk_tree_hamming`, `ordered_set_rank`)**:
    - `stack_arrays.zx` capped `max_elems = 128`, `max_single = 512`, `max_stack = 1024`, causing `myersDistance`'s non-escaping `no_grow` 256-entry ASCII bitmask table `Array.filled(256, 0)` (`2048 B`) to heap-allocate on every call. Raising `max_elems = 256`, `max_exact_single = 2048` (keeping unknown-size `max_single = 512`), and `max_stack = 4096` lowers `Array.filled(256, 0)` to stack storage `var zx_arr_buf_*: [256]u64 = undefined` with zero heap allocation.
    - Growing 1-element dynamic list literals like `const stack: u32[] = [tree.root]` emitted `allocator.dupe(u32, &[_]u32{root})` (`cap = 1`), triggering 2–3 cold `noinline reserveExclusiveRaw` reallocations (`1 -> 8 -> 16`) on every DFS query; pre-allocating `cap = 16` in `emit_grow_list.zx` for `1..8`-element represented non-stack dynamic list literals (and raising `reserveCapacity` `min_cap` to `16` when `elem_size <= 8`) keeps balanced-tree DFS stacks in a single 64B arena slot with zero reallocations.
3. **Unboxed Immutable Tuple-Field Loop Captures (`vp_tree_metric` `metricDist`, `segment_tree_lazy` `pushRange`/`pullRange`, multi-capture inner loops)**:
    - `scope/bindings/alias_candidate.zx:96` gated `resolveAtomicTupleSource` behind `is_atomic || has_borrow`, forcing plain immutable multi-capture loops (`l2Dist`, `cosineDist`) to keep a synthetic capture tuple and re-materialize `fromSlice(..., 0)` and span structs on every iteration, bloating `metricDist` past LLVM's inline threshold. Enabling `resolveAtomicTupleSource` for all `is_tuple_field` candidates (subject to all existing `safe_types`, `same_state`, `not_stack`, `not_loop_field`, and `immutable_src` guards) eliminates the capture tuple and per-iteration reconstructions.

## Strictly Disjoint Concurrent Tracks (`Workspace="inherit"`, `Model="Gemini Helium (XHigh)"`)

- [x] **Track A — Multi-Field `field_path: u32[]` Exclusive-`mut` Prover, `control.destructure_*` Peeling, `ignore_capture` Proof Bypass & Depth-16 Constructor Trace**
    - `--owns`:
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow_call.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_param.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/mutation/exclusive_mut_birth_step.zx`

- [x] **Track B — 256-Entry Exact `stack_arrays` (`2048 B`), Non-Escaping `grow_seed_bit` `emit_grow_list.zx` Pre-Sized Growing List Seeds & Entry `uses_capacity` `iter_grow`**
    - `--owns`:
        - `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays_no_grow.zx`
        - `packages/genz/src/analysis/expressions/aggregate/execute/emit_stack_list.zx`
        - `packages/genz/src/analysis/expressions/aggregate/execute/emit_grow_list.zx`
        - `packages/genz/src/analysis/expressions/aggregate/execute/sequence_list.rx`
        - `packages/genz/src/analysis/functions/body/execute/uses_capacity.zx`
        - `packages/genz/src/analysis/functions/body/execute/run.rx`

- [x] **Track C — Unboxed Immutable Tuple-Field Loop Captures, Fingerprint Bump (`v125`) & Midend Codegen Regression Tests**
    - `--owns`:
        - `packages/genz/src/analysis/scope/bindings/alias_candidate.zx`
        - `packages/compiler/src/backends/zig/fingerprint/const.zx`
        - `packages/test/tests/midend/cz1_compact_codegen_test.zig`

## Verification & Gate

1. Serial `ReleaseFast` `zxc` build using pinned `w703-stage3/bin/zxc-bootstrap`; `test_repo_rules.py`, `test-cz1` (`89/89`), `test-bt17`, `test-mut`, `test-ownership-contracts`, and all 7 `test-kit-*` suites pass.
2. Isolated 37-workload `run_kit_bench.py --zxc zig-out/bin/zxc` (`37/37 PASS`, `failures=0`, `checksum_mismatches=0`, `rss_over_1.50x=0`, large latency drops across `segment_tree_lazy`, `persistent_stack_share`, `linked_list_churn`, `history_time_travel`, `interval_tree_stab`, `vp_tree_metric`, `fuzzy_map_myers`, `ordered_set_rank`).
3. Monolithic `ReleaseSmall -Dgenerated-partitions=0` `w710-stage1` build (`ZXC_MAX_RSS_MB=12288`) + 20s cooldown + `smoke_stage1.py` (`STAGE1_SMOKE=PASS`) + temp cleanup, `check_repo_rules.py`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`, commit & push `origin/master`.
