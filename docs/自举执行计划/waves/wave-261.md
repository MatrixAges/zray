# Wave 261: P0 Strict Annotation-Free Lifecycle Model — Mechanism 3 Pilot 3d Closure (`ListOperation` & `TransformKind.Filter` -> `ZxArena` + `.cap = 0` Guard)

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w261-stage1` (`10.80 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Closed **P0 Mechanism 3** (`[x]` in `docs/todos_self_hosted.md`, marking **100% of top-level P0 complete**): routed non-escaping loop `ListOperation` (`Push`, `Concat`, `Sort`, `Reverse`, `Splice`) and `TransformKind.Filter` / SIMD temporaries to `zx_iteration_allocator` (`ZxArena` + `rewindRetainingCapacity`), enforcing `.cap = 0` (`owned: false`) across scratch collection outputs.

## 1. Key Changes

1. **Placement Eligibility & Loop Observation (`packages/genz/src/analysis/uniqueness/order/`)**:
    - `placement_prefilter.zx`, `placement_candidate.zx`: added `TransformKind.Filter` alongside `TransformKind.Map`, and enabled `ExpressionKind.ListOperation` (`Push`, `Concat`, `Sort`, `Reverse`, `Splice`) inside non-concurrent `ExpressionKind.Iteration` loops (`repetition != max_u32`).
    - `placement_observes.zx`: classified `ExpressionKind.ListOperation` target and argument edges inside loops (`region != max_u32`) as `Use.Borrow` so chained loop operations and splice replacement literals stay on `zx_iteration_allocator` when unescaped, while propagating `retained = true` if the operation result escapes.
2. **Thread `scratch?: bool` & `.cap = 0` Guard Through `Transform` / `SIMD` & `ListOperation`**:
    - `packages/genz/src/zx/expressions/evaluate.zig`: extended `input.scratch` propagation at line 576 to `row.value == .list_operation` under `!mode.collection_removed` (covering `LowerTerm.CollectionLayout` used by all tuple-returning list operations; `PROD_ZIG +1/-1 NET=0`, `SEED_NET=0`).
    - `packages/genz/src/analysis/{state/list/emit_owned,transform/{collect/model,collect/append,execute/collect_input,execute/finish_collection,execute/finish_collect.rx},simd/execute/finish.rx}`: propagated `scratch` to `resultOwner(source.scratch)` in `transform/collect/append.zx` and passed `owned: scratch == null` (`.cap = 0`) to `emitOwned`.
    - `packages/genz/src/analysis/tasks/parallel/execute/run.rx`, `collections/workflow/{model,operation.rx,publish_rows.rx,emission,emit.rx}`, `growth/{model,arguments}`, `collections/{append,reorder,splice}/**`: propagated `scratch` across the full `ListOperation` pipeline (`growth/arguments.zx`, `reorder/{allocate,grow,in_place}`, `splice/{allocate,preserve_removed}`), forced `Operation.Reserve` when `scratch != null` (`append/request.zx`, `append/memory.rx`), and enforced `.cap = 0` (`owned: false` via `construct` / `owned` / `result.zx`) so durable `allocator.free` never touches arena buffers.
3. **Tests**:
    - `packages/test/tests/ownership/returns_test.zig`: added 5 tests covering `CountingAllocator` (`<= 16 KiB` `peak_live_bytes` & `total_alloc_bytes` with 0 leaks) for non-escaping `push`/`concat`, `reverse`/`sort`/`splice`, `.filter` helper reuse, mutating-callee `.cap = 0` borrow guard across `push`/`reverse`/`filter`, and durable-vs-scratch split for escaping `push`/`filter`.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w261-stage1`)**: `wall=10.26s, max_rss=238MB, bin=10.80MB` (`infer 4606ms, emit 3733ms, write 279ms`), `STAGE1_SMOKE=PASS`.
- **Full Targeted Regression Matrix (`-Dstage0=w261-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`test-ownership-contracts` `139/139`, `test-rx-state-app` `8/8`, zero leaks).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0` (`main.json` & `execution.json` `total=0`).
    - `packages/cli`: `zig build` & `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Line & Rule Audits**:
    - `总非测试 Zig 净增行数` (`evaluate.zig`): `+1/-1 NET=0` (`单文件最大 Zig 净增 = 0 <= 50`); `seed Zig 净变 = 0`.
    - `scripts/check_repo_rules.py` & `skills/codex-executor/scripts/audit_wave.py`: verified after doc edits (`REPO_RULES=PASS`, `AUDIT=PASS`).
