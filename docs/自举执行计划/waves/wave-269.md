# Wave 269: Collection `.find`/`.findIndex`/`.indexOf`/`.includes` & `xs.append(v) -> [T[], u32]` + `TableFull` (`docs/zx_union_switch_literals_find_plan.md` Part C3)

- **Date**: 2026-12-11
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w269-stage1` (`10.94 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **Part C3** of `docs/zx_union_switch_literals_find_plan.md`:
    - Lowered `.find(x => pred)` (`T?`), `.findIndex(x => pred)` (`u64?`), `.indexOf(v)` (`u64?`), `.includes(v)` (`bool`), and byte-level `string.indexOf`/`string.includes` **100% inside the analyzer** to existing `Scope` + `Iteration` IR with early exit and zero heap allocations (zero new `core` `TransformKind`/`CollectionKind` variants and zero `genz` changes for find/search).
    - Added `CollectionKind.Append` (`ListOperation.append`) returning `[T[], u32]` with pre-allocation `TableFull` runtime error checking (`error_effects` bit `1024`, catchable via `try`, never remapped to `OutOfMemory`) across both standard `collections/append` and buffered loop `iteration/mutation` (`ZxArena` scratch + in-place parity with `Push`) while preserving `stage0` compatibility across all self-hosted sources.

## 1. Key Changes

1. **Zero-IR `.find` / `.findIndex` / `.indexOf` / `.includes` (`packages/compiler/src/zx/analysis/analyzer/`)**:
    - Introduced analyzer-internal `TransformOp` (`collections/model.zx`) across 16 dispatch files (`collections/*`, `traversal/transforms/{enter,prepare}.zx`, `traversal/calls/target.zx`, `utilities/aggregate_plan.zx`), keeping `core/expression_table/kinds.TransformKind` untouched (`collections/sorting/finish.zx`).
    - Extended `collections/{hints,callback/finish,lowering/{condition,initial_result},step.rx,step/result}.zx` and `traversal/calls/target.zx` so `.find` (`T?`) & `.findIndex` (`u64?`) wrap results with `ValueKind.Some`/`None` and stop early on `result == null`.
    - Added `calls/list/{const,plan,finish,finish_search,search_step,search_init,search_cond}.zx`, `traversal/{model,calls/map_target,lists/next}.zx` for comparable `T[]` & `type_id_u8` `string` `.indexOf`/`.includes` (`Scope` + `Iteration`, early termination, outer `$search_source`/`$search_needle` single evaluation).
2. **`core` `CollectionKind.Append` & `TableFull` (`packages/core/`)**:
    - Added `CollectionKind.Append` (`ListOperation.append`) in `function_descriptors.d.zx`, `ir.zig`, `expression_table/{model.zig,decode/collection_kind.zx,encode/collection_kind.zx}`, and bumped `ir_version` `41 -> 42`.
    - Added `TableFull` (`bit_table_full = 1024`) to `error_effects/{const.zx,materialize.zx,expression/intrinsic.zx}` (`bit_out_of_memory + bit_overflow + bit_table_full`, alphabetical `materialize` order).
3. **Compiler & `genz` `xs.append(v)` Lowering + `loop_copy` Parity (`packages/{compiler,genz}/`)**:
    - Wired `method_append` -> `[T[], u32]` in `calls/list/{plan,finish}.zx` and updated `canonical/expressions/{validation/ranges.zx,rules/operation.zx}` (`< 15`).
    - Mirrored `CollectionKind.Push` across `capability/growth`, `uniqueness/*`, `loop_copy/{classify_expr,model,format}.zx` + `render.zig:11`, `state/{nested_append,shared}.zx`, `iteration/fields/capacity/append.zx`, and `collections/workflow/*`; guarded `tasks/parallel/execute/map/check.zx` (`raw_op > 13`) so `CollectionKind.Append` (`14`) never falls into `MapOp.SetDelete`.
    - Added `collections/append/table_full.zx` (`if (len > max_u32) <failure("TableFull")>`), `build.rx`, `count.zx` (`copy(in.outer)`), `publish.zx` (`@as(u32, @intCast(source.length))`), plus `iteration/{buffers/{mutation,operation},mutation/{model,prepare,execute/prepare,table_full,operation.rx,append}}` (binding immutable `pre_len` before detach/reserve/append).
    - Bumped `fingerprint v105 -> v106`, uniqueness `v21 -> v22`, memo `v23 -> v24`.
4. **Tests & Design Docs**:
    - Added `packages/test/tests/collections/find_append_test.zig` (`test-collections-find-append` in `packages/test/build.zig`).
    - Updated `docs/zx_union_switch_literals_find_plan.md` (§C3.2 & §7), `docs/zx_design_doc.md` §8, `docs/todos_self_hosted.md`, `docs/perf_rss_100x_diagnosis.md`, and `docs/自举执行计划/HANDOFF.md`.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w269-stage1`)**: `wall=10.72s, max_rss=288MB, bin=10.94MB` (`infer 4848ms, emit 3968ms, write 274ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w269-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-collections-find-append test-literals-patterns test-rx-union-switch test-rx-inference test-ergonomics test-integer-widening test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`0` failures, `0` leaks, `0` ownership conflicts).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` & `zig build` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Diff & Rule Audits**:
    - `总 Zig 净删行`: `+2` net production Zig lines (`+5 / -3`; test suite adds `find_append_test.zig` + `build.zig` step).
    - `单文件最大 Zig 净增`: `+1` line (`packages/core/src/expression_table/model.zig` & `packages/core/src/ir.zig`, `<= 50` cap).
    - `seed Zig 净变`: `0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS`.
