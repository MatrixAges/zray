# Wave 248: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3m (Zero-Copy `candidate` / `bounds` / `binary` / `advance` / `claim_scope` / `target_result` / `branch` / `exit` Decoupling)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w248-stage1/bin/zxc-bootstrap` (`10.88 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 10 `.zx`/`.rx` files — 9 modified + 1 new helper, zero added copies, no `stage0` promotion)

## 1. Scope & Changes (10 `.zx`/`.rx` Files)

1. **Compiler Semantic Merging, Slice Bounds & Hardware Lowering (`6 -> 0`)**:
    - `packages/compiler/src/zx/analysis/semantic/merging/candidate.zx`: Replaced read-only `field_names.splice(first, count, [])[1]` and `names.splice(first, count, [])[1]` with zero-copy `.slice(first, first + count)` (`append.zx:82` and `append_recursive.zx:171` `2 -> 0`).
    - `packages/compiler/src/zx/analysis/analyzer/expressions/utilities/slice/bounds.zx`: Hoisted `result_type = in.state.local.expressions.types[integers.widen(source)]` before mutating `in.state` in `value(...)` (`1 -> 0`).
    - `packages/compiler/src/backends/hardware/construction/lower/binary.zx`: Destructured the 6 fields of `State` (`builder`, `values`, `children`, `env`, `valid`, `message`) inside the `LogicalAnd || LogicalOr` and post-`Coalesce` arithmetic/comparison paths, nested the trailing path in `else` after `Equal || NotEqual`, and checked `BinaryOperator.Coalesce` before calling `binary({ builder, ... })` (`3 -> 0`).
2. **Compiler Statement Traversal (`3 -> 2`, `list.pop 1 -> 0`)**:
    - `packages/compiler/src/rx/analysis/program/statements/traversal/{update_saved.zx, advance.zx}`: Extracted `update_saved.zx` to isolate `saved.push` / `saved.pop` across mutually-exclusive `scope != null` / `closing` arms (eliminating `list.pop` completely) and removed `...scan` / `match` aliasing over `table`/`cursors` across `applyEffect` (`3 -> 2`; outer `scan` `shared_storage` across the early-return `step.open_case != null` path and `else` `cursors` live span remain).
3. **Genz Store Claim, Collection Spans, Switch & Row Exit (`5 -> 0`)**:
    - `packages/genz/src/analysis/store/request/execute/claim_scope.zx`: Passed `types: []` to `claimType({ ..., address: false })` because `claim/type.zx` never reads `in.types` on the non-address path, decoupling `state.extra.optional_type` (`1 -> 0`).
    - `packages/genz/src/analysis/collections/workflow/{run_model.zx, target_result.rx}`: Introduced `BoundOperation = Bound.Omit("spans")` on `ArgumentsCursor.operation` and `Emission.bound` and omitted `"spans"` from `...$ctx.target` in `target_result.rx` (`2 -> 0`).
    - `packages/genz/src/analysis/statements/switch/branch.zx`: Handled the outer-branch case (`!source.selected && in.index == 0`) with a direct `max_u32` bounds check prior to `header(...)` and destructured `state.branches` fields explicitly, eliminating `table.tags`/`table.offsets` rollback aliasing after `header(...)` (`1 -> 0`).
    - `packages/genz/src/analysis/state/conversion/emit/rows/exit.zx`: Destructured `frame` fields cleanly before `forLoop` and reset `filled: { tags: [], offsets: [] }` on the returned `Frame` without `...frame` (`1 -> 0`).

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`112 -> 100`, `-12`, `-87.6%` vs `807` Baseline)

| Manifest    | Wave 247 | Wave 248 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       34 |       31 |      -3 |
| `execution` |       78 |       69 |      -9 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **112** |  **100** | **-12** |

- **By File Extension**: `.zx` **`28`** (`38 -> 28`, `-10`), `.rx` **`72`** (`74 -> 72`, `-2`).
- **By Operation**: `mutating call` `89` (`99->89`), `list update` `7` (`7->7`), `list.push` `4` (`5->4`), `list.pop` `0` (`1->0`).
- **By Reason**: `subsequent_ref` `59` (`67->59`: `main 16`, `execution 43`), `borrowed_input` `23` (`24->23`: `main 8`, `execution 15`), `shared_storage` `16` (`18->16`: `main 7`, `execution 9`), `loop_capture` `2` (`3->2`: `main 0`, `execution 2`), `alias_binding` `0`.
- **Top 25 Remaining Files**:
    1. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    2. `genz/analysis/tasks/parallel/execute/run.rx` (`5`)
    3. `rx/dependency_graph/reference/scan.zx` (`4`)
    4. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    5. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    6. `genz/analysis/entry/public/arena/parameters.zx` (`4`, blocked on `copy(u8[][])` SEGV fix)
    7. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    8. `zx/modules/link/artifact/signature_next.rx` (`2`)
    9. `zx/modules/source_signature/declarations.rx` (`2`)
    10. `rx/analysis/program/statements/traversal/advance.zx` (`2`)
    11. `rx/analysis/project/constraints/infer/effect_task.rx` (`2`)
    12. `rx/analysis/project/constraints/infer/flow_expr.rx` (`2`)
    13. `genz/analysis/uniqueness/flow/body/analyze.rx` (`2`)
    14. `genz/analysis/host/cli/input/stdin_mode.zx` (`1`)
    15. `zx/analysis/semantic/resolving/tagged_union.zx` (`1`)
    16. `zx/analysis/semantic/resolving/intersect.zx` (`1`)
    17. `zx/analysis/semantic/resolving/object.zx` (`1`)
    18. `zx/analysis/semantic/resolving/select.zx` (`1`)
    19. `backends/zig/function_files/register.rx` (`1`)
    20. `zx/analysis/analyzer/expressions/traversal/pipeline/resume.zx` (`1`)
    21. `zx/analysis/analyzer/expressions/selection/lower.zx` (`1`)
    22. `zx/analysis/analyzer/expressions/traversal/transforms/complete.rx` (`1`)
    23. `genz/analysis/inline/apply.zx` (`1`)
    24. `zx/modules/external/signature.rx` (`1`)
    25. `zx/modules/native/interface.rx` (`1`)

## 3. Verification Gates (`w248-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.49s`, `max_rss=247MB`, `bin=10.88MB` (`infer 1883ms, emit 3593ms, write 253ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.33s`, `max_rss=248MB`, `bin=10.88MB` (`infer 1895ms, emit 3617ms, write 257ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
