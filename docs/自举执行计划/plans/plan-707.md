# Plan 707 (`KIT-6F` + `DX-116..117`): Clear Final 2 RSS Outliers (`symspell_lookup`, `persistent_vec_trie`) & Unify Midend Helpers

Target: Resolve `DX-116` and `DX-117` from [todos_self_hosted.md](../../todos_self_hosted.md) and clear the final 2 `packages/kit` workloads exceeding `1.50x` Blood RSS (`symspell_lookup` `1.60x`, `persistent_vec_trie` `1.58x`) via first-principles `genz` placement and `arena_runtime` improvements (strict `AR-31`: zero edits to `packages/kit/` or `packages/website/`, `PROD_ZIG=+0`, zero worktrees, no `zig build` inside subagents).

- **Track A (`DX-116` + 3-Bit Aggregate Buffer Taint + Non-Alloc External & Part/Call Taint)**: Parameterize `placement_mut_read_only.zx` (`pass_through?: bool`) and `git rm` duplicate `placement_call_pass_through.zx`; introduce `allow_string?: bool` in `value_free.zx` and `taint_agg_buf` (`4`) in `expr_taint.zx` / `param_taint.zx` (keeping buffer-free `Call` args and buffer-free `BindKind.Part` destructuring at `taint_inner`), plus allow pure/local non-allocating `function_errors` externals in `scalar_call_safe.zx`, unlocking `zx_iteration_arena` per-iteration scratch reclamation on `interval_tree_stab` and `symspell_lookup`.
- **Track B (`DX-117` `iteration/hoist/` Unification)**: Delete `iteration/hoist/is_unsigned.zx` in favor of `bounds/unsigned.zx`, unify `Alias` with `bounds/model.zx` and reuse `ir/unwrap_scopes.zx` in `resolve_init.zx`, and inline `Scope` symbol collection in `safety.zx` to eliminate `hint[borrowed-param-cow-copy]`.
- **Track C (`KIT-6F` One-Shot `zx.Arena.initExec`, Smaller-Rung Eviction & `>= 64 KiB` 1.5x Slice Growth + Midend Tests)**: Add `cache_large: bool = true` and `zx.Arena.initExec` (`cache_large = false` on one-shot `zx_exec_arena` in `execute(...)` while keeping `cache_large = true` on `zx.Arena.init` and child scratch/iteration arenas), evict smaller cached rungs (`0 ..< lcls`) on `allocLarge` misses, and use `1.5x` growth (`cap + cap / 2`) for `>= 64 KiB` slices in `reserve_capacity.zx`; add 2 regression tests in `cz1_compact_codegen_test.zig`.

## Track A (`--owns`: `packages/genz/src/analysis/uniqueness/order/{placement_mut_read_only,placement_call_pass_through,placement_observes}.zx`, `packages/genz/src/analysis/uniqueness/order/placement/{stack_arrays_no_grow,value_free,expr_taint,param_taint,scalar_call_safe}.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`)

- [x] Parameterize `placement_mut_read_only.zx` with `pass_through?: bool`, update `placement_observes.zx` and `stack_arrays_no_grow.zx`, and remove `placement_call_pass_through.zx` (`DX-116`)
- [x] Add `allow_string?: bool` to `placement/value_free.zx` (`true` treats immutable `scalar_string` as buffer-free)
- [x] Upgrade `placement/expr_taint.zx` and `placement/param_taint.zx` to 3-bit lattice (`taint_buf = 1`, `taint_inner = 2`, `taint_agg_buf = 4`, `taint_all = 7`) so `Field`/`Index`/`TupleField` only restore `taint_buf` when `(target & (taint_buf | taint_agg_buf)) != 0` and target type is not buffer-free
- [x] Allow pure/local non-allocating `function_errors` externals (`!allocates(errs)`, `no_mut`, `rhs.is_zero`) in `placement/scalar_call_safe.zx`
- [x] Keep `ExpressionKind.Call` with buffer-free args and `BindKind.Part` with buffer-free `src` at `taint_inner` in `{expr_taint,param_taint}.zx` and bump `fingerprint/const.zx` `v117 -> v118`
- [x] Preserve multi-site `Constant`/`Scope`/`Destructure`/`Iteration`/`UnionMatch`/`Transform` bindings via `ExtraBind[]` (`record_bind.zx` + `param_bindings.zx` + `param_taint.zx`) and raise `param_taint` fixed-point `max_passes` `12 -> 64` (`fingerprint/const.zx` `v120`) so 24-hop generator-inlined `Seq<T>` reductions (`SymSpell.lookup`) converge to `taint_inner`

## Track B (`--owns`: `packages/genz/src/analysis/iteration/hoist/`)

- [x] Remove `iteration/hoist/is_unsigned.zx` and switch `analyze.zx`, `collect.zx`, and `path.zx` to `../../bounds/unsigned` (`DX-117`)
- [x] Re-export `Alias` from `../../bounds/model` in `iteration/hoist/model.zx`, update `walk_scopes.zx` and `peel.zx` to `{ symbol, value }`, and reuse `@/analysis/ir/unwrap_scopes` in `resolve_init.zx` (`DX-117`)
- [x] Replace `collectScopeSyms` `mut` slice helper call inside `safety.zx` loop with direct `s.inner_syms` loop update, eliminating `hint[borrowed-param-cow-copy]` (`DX-117`)

## Track C (`--owns`: `packages/genz/src/analysis/entry/public/arena/parameters.zx`, `packages/genz/src/analysis/arena_runtime/declarations/methods/{finish,lifecycle/chunk_init,free/free,alloc/large_alloc,alloc/take_slab,resize/base_exprs,resize/emit_resize,resize/large_remap}.zx`, `packages/genz/src/analysis/growth/declarations/reserve_capacity.zx`, `packages/test/tests/midend/cz1_compact_codegen_test.zig`)

- [x] Extract `alloc/take_slab.zx` from `alloc/large_alloc.zx` and evict strictly smaller cached classes (`0 ..< lcls`) on `large_cache[lcls]` cache miss before `child.rawAlloc`
- [x] Add `cache_large: bool = true` + `zx.Arena.initExec` (`cache_large = false` for one-shot `zx_exec_arena` in `entry/public/arena/parameters.zx`), gate `large_cache` rounding/retention/resize-blocking on `self.cache_large`, and switch `>= 64 KiB` slice growth in `reserve_capacity.zx` to `1.5x` (`cap + cap / 2`)
- [x] Update the `KIT-6F` peak-live-bytes regression test in `packages/test/tests/midend/cz1_compact_codegen_test.zig` (`130,000` `< 2.0 MB` and `140,000` `< 3.5 MB`)

## Serial Verification & Acceptance (Master Agent)

- [x] Rebuild `ReleaseFast` `zxc` with pinned `w703-stage3` (confirm `initExec` and zero `borrowed-param-cow-copy` hints)
- [x] Run `python3 scripts/test_repo_rules.py` (`43/43 PASS`)
- [x] Run `packages/test` (`test-cz1` `81/81`, `test-mut`, `test-ownership-contracts`, 7/7 kit suites)
- [x] Build monolithic `ReleaseSmall` `w707-stage1` (`ZXC_MAX_RSS_MB=12288`), cool 20s, pass `smoke_stage1.py` (`rss_curve` & `wall_curve`)
- [x] Run isolated 37-workload kit benchmark (`failures=0, checksum_mismatches=0`) and verify `symspell_lookup` & `persistent_vec_trie` RSS `<= 1.50x` Blood (`0/37` RSS outliers remaining!)
- [x] Clean temporary `w707-stage1` and `w707-cold-cache` artifacts, tick `[x] DX-116` & `[x] DX-117` in `docs/todos_self_hosted.md`, write `wave-707.md`, update `HANDOFF.md`, run `check_repo_rules.py` & `audit_wave.py`, commit & push `origin/master`
