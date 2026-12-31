# Plan 706 (`KIT-6E`): Pass-Through Call `stack_arrays` & Loop-Preheader Bounds-Check Hoisting

Target: Land two general, first-principles compiler optimizations plus 4 midend regression tests (strict `AR-31`: zero edits to `packages/kit/` or `packages/website/`, zero worktrees, no `zig build` inside subagents).

- **Track A**: Pass-through non-growing `mut` helper calls in `stack_arrays` (`skip_list/put.zx -> raiseLevels`), targeting `skip_list_ordered` RSS (`6.48 -> ~4.0 MiB`, clearing `<= 1.50x` Blood).
- **Track B**: Counted-loop preheader bounds-check hoisting in `iteration/hoist/` + `iteration/workflow/execute/`, emitting overflow-safe pre-loop `IndexOutOfBounds` guards and marking hoisted `Index` rows `proven_bounds = true` (`matrix_ikj_mul`, `vp_tree_metric`, `persistent_vec_trie`, `history_time_travel`, `kd_tree_knn`, `damerau_distance`).
- **Track C**: 4 targeted codegen + execution regression tests in `packages/test/tests/midend/cz1_compact_codegen_test.zig`.

## Track A (`--owns`: `packages/genz/src/analysis/uniqueness/order/placement_call_pass_through.zx`, `packages/genz/src/analysis/uniqueness/order/placement_observes.zx`, `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays_no_grow.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`)

- [x] Create `placement_call_pass_through.zx` (`export default function`) verifying internal pure multi-param `mut` callees never escape/store/grow tainted non-mut args (allowing `ListUpdate` buffer updates, rejecting `val_hit`)
- [x] Update `placement_observes.zx` to return `Use.Borrow` for non-`ret_free` `mut` calls passing `mutCallPassThrough`
- [x] Update `stack_arrays_no_grow.zx` to follow return value forward for non-`ret_free` `mut` calls passing `mutCallPassThrough`
- [x] Bump `packages/compiler/src/backends/zig/fingerprint/const.zx` `v110 -> v115`

## Track B (`--owns`: `packages/genz/src/analysis/iteration/hoist/`, `packages/genz/src/analysis/iteration/workflow/execute/`)

- [x] Create `iteration/hoist/{model,safety,is_unsigned,peel,walk_scopes,path,loop_idx,step_plus_one,resolve_init,collect,analyze,emit_path,emit_checks,emit,index}.zx` implementing counted-loop safety walk (including nested-`Scope` symbol exclusion), enclosing-`Scope` `Iteration.initial` resolution, backwards position-bounded SSA `Scope` alias & `Object`/`Tuple` member folding (`peel.zx`, `walk_scopes.zx`, `loop_idx.zx`, `step_plus_one.zx`), outer scalar/list/length/capture-tuple path parsing (`path.zx`), unconditional spine `Index` extraction, deduplicated overflow-safe preheader guard emission, `used` marking, and `proven_bounds` updates
- [x] Wire `hoist_bounds.zx` (merging `parameters.names` with `lower.names`) and `hoisted_bounds?: u64` through `iteration/workflow/execute/{evaluate_step,step_result,emit_assembly}.rx`, `continuation/make_step.zx`, and `{flow_model,update_model}.zx` (supporting both projected and non-projected loops across `executeIn` and `mut` functions)

## Track C (`--owns`: `packages/test/tests/midend/cz1_compact_codegen_test.zig`)

- [x] Add pass-through `mut` helper `stack_arrays` test (`[16]u32 = undefined;`, `testing.failing_allocator` when `new_lvl <= old_lvl`)
- [x] Add pure counted offset-loop bounds-check hoisting test (`dims == 4`, `dims == 0`, OOB, `u64` overflow)
- [x] Add `mut` slice read+write loop bounds-check deduplication test
- [x] Add negative early-exit/conditional-branch non-hoisting test

## Serial Verification & Acceptance (Master Agent)

- [x] Rebuild `ReleaseFast` `zxc` with pinned `w703-stage3`
- [x] Run `python3 scripts/test_repo_rules.py` (`43/43 PASS`)
- [x] Run `packages/test` (`test-cz1`, `test-mut`, `test-ownership-contracts`, 7/7 kit suites)
- [x] Build monolithic `ReleaseSmall` `w706-stage1` (`ZXC_MAX_RSS_MB=12288`), cool 20s, pass `smoke_stage1.py` (`rss_curve` & `wall_curve`)
- [x] Run isolated 37-workload kit benchmark (`failures=0, checksum_mismatches=0`) and verify generated Zig for `skip_list_ordered`, `matrix_ikj_mul`, `vp_tree_metric`, `persistent_vec_trie`
- [x] Clean temporary `w706-stage1` and `w706-cold-cache` artifacts (preserve pinned `w703-stage3`)
- [x] Check `AGENTS.md` health patrol date, write `wave-706.md`, update `HANDOFF.md`, run `check_repo_rules.py` & `audit_wave.py`, commit & push `origin/master`
