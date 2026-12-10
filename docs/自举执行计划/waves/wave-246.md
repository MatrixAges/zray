# Wave 246: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3k (`copy_names.zx` Cascade Breaker & 12 Analyzer/Genz Fixes)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w246-stage1/bin/zxc-bootstrap` (`10.91 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 13 `.zx` files, no `stage0` promotion)

## 1. Scope & Changes (13 `.zx` Files)

1. **`copy_names.zx` External-Held Cascade Breaker (`1` `.zx` file -> cleared 4 callers + `$in.owner` in `delivery/run.rx`)**:
    - `packages/compiler/src/zx/modules/copy_names.zx`: Replaced `strings.copyList(in)` with an explicit `loop` calling `strings.copy(in[state.index])` into a fresh `string[]`, removing external `held=true` taint on `in` and driving `native/publication/batch.zx` (`1->0`), `semantic_cache/native_artifact/publish_members.zx` (`1->0`), `semantic_cache/native_artifact/materialize.rx` (`1->0`), `native/publication/publish.rx` (`1->0`), and `native/delivery/run.rx`'s `$in.owner` conflict (`2->1`, leaving only `$in.source`).
2. **Compiler Expression Analyzer (`3` `.zx` files)**:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/selection/build.zx` (`1->0`): Passed `evaluation: copy(result.values)` into `finish`.
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/enter.zx`: Inlined `{ ...current, frames, state: result.result.state }` into the two return paths (`1` conflict on `current.source` remains via `dispatch`).
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/pipeline/resume.zx`: Hoisted `result_type` and `input_kind` scalars before `append` (`1` conflict on `work.state.local.expressions` remains because `...work` spreads `work`).
3. **Genz Uniqueness, Host-Node/Codec, Iteration, Switch & Collect (`9` `.zx` files)**:
    - `packages/genz/src/analysis/uniqueness/memo/restore/levels.zx` (`->0`), `uniqueness/function/demand/trace/prepare.zx` (`->0`), `host/node/enqueue/allocate.zx` (`->0`), `host/node/napi/codec/{bytes_fields,member}.zx` (both `->0`), `iteration/types/emit/form.zx` (`->0`), and `transform/collect/append.zx` (`->0`).
    - `packages/genz/src/analysis/iteration/conversion/output/event.zx` (removed `const step`, `1` `source` conflict remains) and `statements/switch/branch.zx` (updated `branches` on `!row.valid`, `1` `list.offsets` conflict remains).

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`136 -> 123`, `-13`, `-84.8%` vs `807` Baseline)

| Manifest    | Wave 245 | Wave 246 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       49 |       38 |     -11 |
| `execution` |       87 |       85 |      -2 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **136** |  **123** | **-13** |

- **By File Extension**: `.zx` **`38`** (`48 -> 38`, `-10`), `.rx` **`85`** (`88 -> 85`, `-3`).
- **By Operation**: `mutating call` `110` (`122->110`), `list update` `7` (`7->7`), `list.push` `5` (`6->5`), `list.pop` `1` (`1->1`).
- **By Reason**: `subsequent_ref` `75` (`79->75`: `main 18`, `execution 57`), `borrowed_input` `25` (`26->25`: `main 10`, `execution 15`), `shared_storage` `20` (`26->20`: `main 9`, `execution 11`), `loop_capture` `3` (`5->3`: `main 1`, `execution 2`), `alias_binding` `0`.
- **Top 25 Remaining Files**:
    1. `genz/analysis/tasks/parallel/execute/run.rx` (`5`)
    2. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    3. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    4. `rx/dependency_graph/reference/scan.zx` (`4`)
    5. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    6. `genz/analysis/entry/public/arena/parameters.zx` (`4`, deferred OOM SEGV root-cause)
    7. `zx/modules/source_signature/declarations.rx` (`3`)
    8. `zx/analysis/analyzer/expressions/traversal/utilities/finish.rx` (`3`)
    9. `rx/analysis/program/statements/traversal/advance.zx` (`3`)
    10. `rx/analysis/inference/solve/apply_seq.rx` (`3`)
    11. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    12. `backends/hardware/construction/lower/binary.zx` (`3`)
    13. `zx/modules/link/artifact/signature_next.rx` (`2`)
    14. `rx/analysis/project/constraints/infer/flow_expr.rx` (`2`)
    15. `rx/analysis/project/constraints/infer/effect_task.rx` (`2`)
    16. `rx/analysis/inference/assignment/validation/loop_step.rx` (`2`)
    17. `genz/analysis/uniqueness/flow/body/analyze.rx` (`2`)
    18. `genz/analysis/templates/build.rx` (`2`)
    19. `genz/analysis/scope/bindings/prepare_scope.rx` (`2`)
    20. `genz/analysis/collections/workflow/target_result.rx` (`2`)
    21. `zx/modules/semantic_cache/native_artifact/publish.rx` (`1`)
    22. `zx/modules/native/interface.rx` (`1`)
    23. `zx/modules/native/delivery/run.rx` (`1`)
    24. `zx/modules/external/signature.rx` (`1`)
    25. `zx/analysis/semantic/resolving/tagged_union.zx` (`1`)

## 3. Verification Gates (`w246-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.36s`, `max_rss=248MB`, `bin=10.91MB` (`infer 1865ms, emit 3589ms, write 255ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.33s`, `max_rss=249MB`, `bin=10.91MB` (`infer 1876ms, emit 3615ms, write 259ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
