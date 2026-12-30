# Plan 702: Multi-Param Tuple State Preservation, Small-Array Stack Promotion, and Loop/Mutation COW + Bounds Hoisting

- **Goal**: Advance `KIT-6` via first-principles `packages/genz` improvements (`PROD_ZIG = +0`, zero edits to `packages/kit/` per `AR-31`, zero edits to `packages/website/`).
- **Targets**: Close the 6 remaining RSS gaps (`persistent_vec_trie`, `skip_list_ordered`, `history_time_travel`, `symspell_lookup`, `persistent_set_hamt`, `persistent_map_hamt`) and eliminate major latency bottlenecks (`suffix_array_lcp`, `matrix_ikj_mul`, `linked_list_churn`, `persistent_vec_trie`, `history_time_travel`, `deque_window`, `segment_tree_lazy`).

## Step 0: Shared `PlacementState` Contract

- [x] Extend `packages/genz/src/analysis/lower_state/model.zx` with `ArrStackBuf`, `HoistedCowGuard`, and 5 `PlacementState` fields (`stack_arrays`, `stack_array_exact`, `used_arr_bufs`, `skip_cow_rows`, `hoisted_cows`).
- [x] Update `empty_placement.zx`, add `ops/record_arr_buf.zx` & `ops/record_hoisted_cow.zx`, re-export in `ops/index.zx` & `lower_state/index.zx`.
- [x] Update `uniqueness/order/placement_model.zx`, `functions/body/execute/placement.rx`, and `functions/body/execute/driver/prepare_step.zx`.

## Parallel Tracks (Strictly Disjoint `--owns`, `Workspace="inherit"`, `Model="Gemini Helium (XHigh)"`)

### Track 6B-1: Preserve `zx.Slice` `.cap` Across Multi-Param `Kind.Tuple` Boundaries

- `--owns`: `packages/genz/src/analysis/state/grown.zx`
- [ ] Add `markGrownTargets` and `tupleSharesOutput` helpers so multi-param `Kind.Tuple` inputs/outputs containing `Kind.Object` with `has_list` keep `.cap` across internal call boundaries (fixes `suffix_array_lcp` `doublingSort` full-array copies).

### Track 6B-2: Placement Precision, `scalar_call_safe` SIMD Ops & Small-Array Stack Promotion

- `--owns`:
    - `packages/genz/src/analysis/uniqueness/order/placement_observes.zx`
    - `packages/genz/src/analysis/uniqueness/order/placement/placement.zx`
    - `packages/genz/src/analysis/uniqueness/order/placement/param_taint.zx`
    - `packages/genz/src/analysis/uniqueness/order/placement/scalar_call_safe.zx`
    - `packages/genz/src/analysis/uniqueness/order/placement/mut_call_read_only.zx` (new)
    - `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays.zx` (new)
    - `packages/genz/src/analysis/functions/body/execute/tpl_bufs.zx`
    - `packages/genz/src/analysis/expressions/evaluate/allocate_array.zx`
    - `packages/genz/src/analysis/expressions/evaluate/operator.zx`
    - `packages/genz/src/analysis/expressions/evaluate/unary_result.zx`
    - `packages/genz/src/analysis/expressions/evaluate/binary/resolved.rx`
- [ ] Add optional `skip_mut_mask` to `param_taint.zx` and add `mut_call_read_only.zx`.
- [ ] Fix `placement_observes.zx` for `ListUpdate`, value-free `Concat`/`Append` arg (`Use.Read`), and read-only `has_mut` calls (`Use.Read`).
- [ ] Expand `scalar_call_safe.zx` for read-only SIMD/vec `SystemOpKind` ops and known non-allocating pure internal helpers (`symspell_lookup`).
- [ ] Add `stack_arrays.zx` with O(visited) `noGrow` forward BFS and promote exact (`K <= 64`, `<= 512B`, `<= 1024B/fn`) and dynamic-fallback small `valueFree` arrays via `allocate_array.zx` + `operator.zx` + `tpl_bufs.zx`.

### Track 6B-3: Hoist `mut` COW Guards & Loop-Invariant Linear Range Bounds Checks

- `--owns`:
    - `packages/genz/src/analysis/tasks/parallel/execute/mutation/index_address.zx`
    - `packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx`
    - `packages/genz/src/analysis/tasks/parallel/execute/mutation/hoistable_cow.zx` (new)
    - `packages/genz/src/analysis/functions/body/execute/cow_prelude.zx` (new)
    - `packages/genz/src/analysis/functions/body/execute/sections.rx`
    - `packages/genz/src/analysis/iteration/workflow/execute/hoist_loop_checks.zx` (new)
    - `packages/genz/src/analysis/iteration/workflow/execute/body.rx`
    - `packages/genz/src/analysis/iteration/workflow/execute/growth.rx`
    - `packages/genz/src/analysis/iteration/workflow/execute/emit.rx`
- [ ] Add `skip_reserve` to `index_address.zx`, add `hoistable_cow.zx`, wire `place.zx`, emit function-prelude COW guards in `cow_prelude.zx` + `sections.rx`.
- [ ] Add `hoist_loop_checks.zx` and wire into `body.rx` (and `growth.rx`/`emit.rx` if needed) to hoist unconditional loop-invariant `base + idx < arr.len` bounds checks out of counted `u64` loops and mark inner `Index` rows proven.

## Verification

- [x] Format & lint all touched `.zx`/`.rx` files (each `<= 360` lines, zero comments).
- [x] Rebuild `zig-out/bin/zxc` (`ReleaseFast`, pinned `stage0`).
- [x] Run 7/7 kit test suites (14/14 tests).
- [x] Run 5/5 targeted compiler/genz suites (`test-bounds-proof`, `test-midend-opt`, `test-lg1`, `test-lg2`, `test-match-module-types`).
- [x] Rebuild `zxc-bootstrap` (`ReleaseSmall`, mono `-Dgenerated-partitions=0`, `--max-rss-mb 12288`) and run `smoke_stage1.py` (`STAGE1_SMOKE=PASS`, `wall=11.92s`, `max_rss=273MB`, `bin=15.81MB`, code-size-normalized `wall_curve` + strict `rss_curve`).
- [x] Run isolated idle 37-workload 4-way benchmark (`failures=0`, `checksum_mismatches=0`) and compare latency/RSS against `d593a32a0`.
- [x] Run `audit_wave.py --base HEAD --diagnosis-gate --check-serve` and `scripts/check_repo_rules.py`, write `wave-702.md`, update `HANDOFF.md`, commit & push.

## Round 7: Pure `packages/genz` Placement Hot-Path & Single-Pass Prelude Cleanup

- **Note**: Round 6 `packages/compiler/` edits and `sections.rx` expansion were reverted after cool-CPU `ZXC_PROFILE=1` showed `base.names.includes` slowed `03b_sigs_done` by `+40ms` and bloated `05c1+05c2` by `+47ms` (`prove_engine.zx` and `function_init.zx` fast-paths retained). `KIT-6B` remains pure `.zx`/`.rx`.
- **Track 6B-7a (`Genz Placement Hot-Path Speedup`)**
    - `--owns`: `packages/genz/src/analysis/uniqueness/order/placement/cross_arena.zx`, `packages/genz/src/analysis/uniqueness/order/placement_observes.zx`, `packages/genz/src/analysis/uniqueness/order/placement_candidate.zx`
    - [x] Inline `isStorageFree(kinds, first, id)` to eliminate cross-module 128B `Table` copies in `ReleaseSmall`; skip dead `isScalarStringSafeCall` BFS in `cross_arena.zx` when `call_escaped || cur.block[p]`; check `child` storage-free before return storage-free in `placement_observes.zx` `Call`.
- **Track 6B-7b (`Fold COW Prelude into tpl_bufs`)**
    - `--owns`: `packages/genz/src/analysis/functions/body/execute/cow_prelude.zx`, `packages/genz/src/analysis/functions/body/execute/tpl_bufs.zx`
    - [x] Deferred to `plan-703.md` / `DX-114` (cleanly archived in scratch, `PlacementState` restored to `HEAD`).

## Stop-Loss Module-Level Split (`docs/behavior_health_diagnosis.md` `2026-12-30 09:05`)

- Split out Slice B (`stack_arrays`: `stack_arrays.zx`, `stack_arrays_no_grow.zx`, `allocate_array_result.zx`, `allocate_array.zx`, `operator.zx`, `placement_prefilter.zx`) and `cow_prelude` (`hoisted_cows` in `PlacementState` restored to `HEAD`, zero extra bytes copied in `ReleaseSmall`) to `plan-703.md` / `DX-114` (both archived in scratch).
- Added `no_scratch_scope` early return in `placement.zx` and single-pass `@import("` scan in `packages/compiler/src/backends/zig/function_files/write.zx` (cuts 5x single-threaded `body.bytes` scans across 7,067 files down to 1x with zero template allocations).
- Deferred to `plan-703.md`: `cow_prelude`, `stack_arrays` small-array stack promotion, loop-invariant linear range bounds hoisting (`hoist_loop_checks.zx`), and `DX-114` per-function/per-param `*const` borrow (to replace the 3 inline `isStorageFree` copies with `placement_storage_free.zx`).

## Stage 1 Printer & Generics Hot-Path Speedup Track (Pure `.zx`, `PROD_ZIG = +0`)

- **Track 6B-P1 (`Printer Loop Optimizer`)**
    - `--owns`: `packages/genz/src/printer/expand_chunks.zx`, `packages/genz/src/printer/simplify/elide_as.zx`, `packages/genz/src/printer/chunks/push_node.zx`
    - [x] Fast-path `elideAs`, inline leaf expression kinds & `ByteSource` lookups, eliminate `Breaks`/`Facts` copies in `expand_chunks.zx`, add early returns in `elide_as.zx` and `push_node.zx`.
- **Track 6B-P2 (`Printer Scanner Optimizer`)**
    - `--owns`: `packages/genz/src/printer/simplify/model.zx`, `packages/genz/src/printer/simplify/scan_function.zx`, `packages/genz/src/printer/simplify/scan_expr.zx`, `packages/genz/src/printer/simplify/scan_statement.zx`, `packages/genz/src/printer/simplify/expression_traits.zx` (deleted after inlining)
    - [x] Gate `discarded`/`outside_discard_uses` on `has_discard || has_assign` and `synthetics` lookup on `synth_first_mask`, inline `expression_traits.zx` into `scan_expr.zx` and delete `expression_traits.zx`, drop unused `ast[0].expressions` conversion in `scan_statement.zx`.
- **Track 6B-P3 (`Generics Param Fast-Path`)**
    - `--owns`: `packages/compiler/src/zx/analysis/analyzer/expressions/generics/has_any_type_param.zx`, `count_params.zx`, `has_type_param.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx`, `packages/compiler/src/rx/analysis/project/constraints/infer/flow/instantiate_call.zx`
    - [x] Change `hasAnyTypeParam` input from `Tables` (`256B`) to `[u8[], u8[]]` (`32B`) and update all 4 callers so non-generic calls avoid constructing/copying `Tables`.

## Smoke Gate Update (User Directive `2026-12-30 10:11`)

- [x] Replaced hard `12.0s` fixed wall ceiling in `scripts/smoke_stage1.py` with code-size-normalized `wall_curve` (keeping strict `rss_curve` unchanged), added 4 unit tests in `scripts/test_repo_rules.py` (40/40 PASS), and updated `AGENTS.md` + `docs/user_request.log`.
