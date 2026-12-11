# Wave 271: Built-in Structured Traversal Primitive `walk` (`docs/zx_private_helpers_and_walk_plan.md` Part B-1)

- **Date**: 2026-12-11
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w271-stage1` (`11.22 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **Part B-1** of `docs/zx_private_helpers_and_walk_plan.md`:
    - Added the built-in structured traversal primitive `walk({ state, node, context, local }, { step, limit? })` with `Walk.Visit({ node, context })` and `Walk.Done(value)` lowering 100% in the analyzer to `Scope` + `Iteration` IR over a flat `values` stack and zero-copy per-frame `base` slices (`ir_version 42 -> 43` solely for `UnaryOperator.WalkLimit` / `WalkDepthExceeded`; zero new `ExpressionKind`; self-hosted compiler sources remain strictly `stage0` compatible).
    - Updated `docs/zx_private_helpers_and_walk_plan.md` §6, `docs/zx_design_doc.md` (§8.1), `docs/deepthink_optimization.md` (S3), `docs/todos_self_hosted.md`, `docs/perf_rss_100x_diagnosis.md` §5, and `docs/自举执行计划/HANDOFF.md`.

## 1. Key Changes

1. **Core IR & Genz Error Guard (`packages/{core,compiler,genz}/`)**:
    - Added `UnaryOperator.WalkLimit` (opcode `32`) in `packages/core/interfaces/memory/function_descriptors.d.zx`, `expression_table/{decode,encode}/unary_operator.zx`, `error_effects/{const,materialize,expression/intrinsic}.zx` (`WalkDepthExceeded` / `bit_walk_depth_exceeded = 2048`), canonical IR rules (`payloads.zx`, `unary_builtin.zx`), and bumped `core/src/root.zig` `ir_version` `42 -> 43`.
    - Implemented `genz/src/analysis/expressions/evaluate/walk_limit.zx` (dispatched from `unary_result.zx`) emitting cold `@branchHint(.cold)` depth-guard failure blocks returning `error.WalkDepthExceeded` (catchable via `try walk(...)`), mapped 2-arg `CollectionKind.Slice` to `Role.flow` in `uniqueness/order/expression/collections.zx` to keep frame value slices zero-copy/linear, and bumped backend fingerprint (`v106->v107`), uniqueness (`v22->v23`), and disk memo (`v24->v25`) versions.
2. **Analyzer `walk` Lowering (`packages/compiler/src/zx/analysis/analyzer/`)**:
    - Left `walk` and `Walk` non-reserved in the lexer/binding tables; added `Route.Walk` resolution in `expressions/calls/{model,identifier}.zx`, reserved `"walk"` from file-private shadowing in `module/privates/resolve.zx`, wired traversal state-machine transitions (`traversal/{model,initial,restart,complete,calls/enter}.zx`, moving `Selection`/`Template` to `{matching,templates}/frame_model.zx`), and implemented modular lowering under `expressions/traversal/walk/` (`parse_{initial,rules}`, `expected_field`, `infer_done`, `scan_{step,stmt,const}`, `trim_active`, `start_step`, `resume`, `types`, `step_types`, `construct_{list,object}`, `finish`, `lower_{env,limit_init,init,cond,top,pop,branch,frame,captures,slice,visit,visit_frames,visit_guard,done,body,final}`, `build_length`, `project_field`).
    - Reads `top` (`frames[len - 1]`), `values`, and `state` before `Pop(iter.frames)` so `Pop` is the final use of `$walk_iter` (`0` `list_pop` ownership conflicts), slices `frame.values` with `Slice(base, len)` cleanly, truncates/pushes on `Walk.Done` via `Splice(0, base, [])[1].push(done)`, and trims temporary probe symbols from both `local.active` and `local.symbols` in `trim_active.zx`.
3. **Tests (`packages/test/`)**:
    - Added `packages/test/tests/language/walk_test.zig` (`test-walk` registered in `packages/test/build.zig`, `8/8` passing with `0` leaks and `0` ownership conflicts): binary tree sibling-dependent context without external annotation, N-ary post-order aggregation reading `frame.values` & `frame.local`, diamond DAG deduplication in `state`, `limit` exact boundary / `limit: 0` / `WalkDepthExceeded` propagation / `try walk(...)` recovery, optional `Walk.Done(null)` + `Walk.Done(x)` inference (with and without file-private helpers), hand-written stack loop equivalence, and 9 negative compile-error cases.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w271-stage1`)**: `wall=11.25s, max_rss=303MB, bin=11.22MB` (`infer 4996ms, emit 4228ms, write 324ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w271-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `test-walk` (`8/8`) + `test-private-functions` (`7/7`) + full pre-rename 12-suite pass (`test-walk`, `test-private-functions`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-ergonomics`, `test-integer-widening`, `test-ownership-contracts`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app`) -> `exit 0` (`0` failures, `0` leaks, `0` ownership conflicts).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` & `zig build` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Diff & Rule Audits**:
    - `总 Zig 净删行`: `0` net production Zig lines (`+1 / -1` in `packages/core/src/root.zig`; test suite adds `walk_test.zig` + `packages/test/build.zig` `+22`).
    - `单文件最大 Zig 净增`: `0` production lines (`packages/core/src/root.zig` `+1/-1`, `<= 50` cap).
    - `seed Zig 净变`: `0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS`.
