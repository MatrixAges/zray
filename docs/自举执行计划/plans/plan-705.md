# Plan 705 (`KIT-6D`): Activate `stack_arrays` Placement & Add Midend Regression Tests

Target: Fix the 3 concrete bugs preventing `stack_arrays` from firing across `packages/kit` (previously 0 emissions across all 37 workloads), eliminating main-arena scratch allocations behind the 5 RSS outliers (`persistent_vec_trie`, `history_time_travel`, `symspell_lookup`, `persistent_set_hamt`, `persistent_map_hamt`) plus `skip_list_ordered` and `fuzzy_map_myers`, and add targeted `cow_prelude`/`stack_arrays` regression tests in `packages/test/tests/midend/cz1_compact_codegen_test.zig`.

Constraints: strict `AR-31` (zero edits to `packages/kit/`), zero edits to `packages/website/`, zero worktrees (`workspace="inherit"`), no `zig build` inside subagents.

## Track A (`--owns`: `packages/genz/src/analysis/uniqueness/order/placement/`, `packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`)

- [x] Create `packages/genz/src/analysis/uniqueness/order/placement/stack_array_list.zx` exporting `default isStackArrayList` and split `has_stack_array_alloc.zx` exporting `default hasStackArrayAlloc` (ZX single default-export rule)
- [x] Update `packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx` to import `isStackArrayList` and track `has_read_consumer` (`Index`, `Call`, `Concat`, `Append`)
- [x] Update `packages/genz/src/analysis/uniqueness/order/placement/placement.zx` (`360L`) to guard `no_scratch_scope` with `!hasStackArrayAlloc(...)` and lazily `copy(ret.live)` before `crossArena` so `stackArrays(...)` receives true pre-`crossArena` liveness
- [x] Update `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays.zx` to raise `max_elems` from `64` to `128`
- [x] Update `packages/genz/src/analysis/uniqueness/order/placement/stack_arrays_no_grow.zx` to allow `Expr.Scope` with `Role.evaluation` as action `1` via `match role`
- [x] Bump `packages/compiler/src/backends/zig/fingerprint/const.zx` `v109 -> v110`

## Track B (`--owns`: `packages/test/tests/midend/cz1_compact_codegen_test.zig`)

- [x] Add `cow_prelude` hoisting + shared/exclusive runtime parity test
- [x] Add `stack_arrays` non-loop `.concat` test (`[32]u32 = undefined;`)
- [x] Add `stack_arrays` loop-carried `Array.withCapacity(8)` + `appendAssumeCapacity` + read-only `mut` callee test (`testing.failing_allocator`, `[8]u32 = undefined;`)
- [x] Add `stack_arrays` dynamic `Array.filled(n * 3, 0)` + `ListUpdate` nested-loop test (`n = 10/42` zero-alloc, `n = 43/60` heap fallback, `[128]u32 = undefined;`)
- [x] Add `stack_arrays` negative cases test (return escape, `mut` field escape, `.push(...)` growth)

## Serial Verification & Acceptance (Master Agent)

- [x] Rebuild `ReleaseFast` `zxc` with pinned `w703-stage3`
- [x] Run `python3 scripts/test_repo_rules.py` (`43/43 PASS`)
- [x] Run `test-cz1` (`75/75 PASS`), `test-mut`, `test-ownership-contracts`, and 7/7 kit suites (`PASS`)
- [x] Build monolithic `ReleaseSmall` `w705-stage1` (`16,411,408 B`, `180` stack-array cache files), cool 20s, pass `smoke_stage1.py` (`11.95s / 273MB`, `rss_curve -0.1%`, `wall_curve -0.4%`, `norm_vs_w704 -0.5%`)
- [x] Run isolated 37-workload kit benchmark (`failures=0, checksum_mismatches=0`, 18 modules / 32 stack array buffers active; RSS >1.50x Blood reduced `6 -> 3`)
- [x] Clean temporary `w705-stage1` and `w705-cold-cache` artifacts (preserved pinned `w703-stage3`)
- [x] Check `AGENTS.md` health patrol date, write `wave-705.md`, update `HANDOFF.md`, run `check_repo_rules.py` & `audit_wave.py`, commit & push `origin/master`
