# Wave 245: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3j (Work/Rows/Write/Analyzer/Runtime Cleanup & RSS Culprit Bisection)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w245-stage1/bin/zxc-bootstrap` (`10.91 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 16 `.zx` files, no `stage0` promotion)

## 1. Scope & Changes (16 `.zx` Files, All Remaining Targets -> `0` Except `batch.zx` Owner Loop Capture)

1. **Compiler Ownership Runtime, Publication & Library Members (`3` `.zx` files)**:
    - `packages/compiler/src/zx/ownership/runtime/execute/statements.zx` (`3->0`): Assigned empty `Work` on the `scheduled == null` failure branch (`current.complete = false`), clearing all 3 `current.work` conflicts.
    - `packages/compiler/src/library/members/reexports.zx` (`1->0`): Cleared `state.rows = []` on the `result == null` invalid branch.
    - `packages/compiler/src/zx/modules/native/publication/record.zx` (`0->0`): Switched `file: strings.copy(owner.path)` (keeping scalar `native_module: owner.module`). (`batch.zx` still captures `owner` across its loop at line 17; left for Wave 246 loop-state refactor.)
2. **Compiler Inference Graph, Lowering, Analyzer & VM (`6` `.zx` files, all `->0`)**:
    - `packages/compiler/src/rx/analysis/inference/graph/field_add.zx`: Removed shared `empty_u32` and wrapped `copy(core.members[root_idx])` for `Kind.Object`.
    - `packages/compiler/src/rx/analysis/program/lower/apply_write.zx`: Computed `bindings` and early-returned when `emit == null`, eliminating the 5 `emit != null` `match` arms and nullable `next_syms`.
    - `packages/compiler/src/zx/analysis/analyzer/expressions/calls/identifier.zx`: Replaced stale `in.state` with `capture.state` in all 4 post-`capture` returns.
    - `packages/compiler/src/zx/analysis/analyzer/iteration/callback.zx`: Hoisted scalar `active`/`scope_floor`/`lambda_depth`/`current_captures` before `enter(in.state.local)` and threaded `local: entered.local` into both early diagnostic returns.
    - `packages/compiler/src/zx/analysis/analyzer/stores/read.zx`: Hoisted `span` before `slot(in)` and replaced stale `in.state` reads with `resolved.state`.
    - `packages/compiler/src/verification/execution/engine/vm/step_switch.zx`: Passed `violations: copy(f.violations)` into `guardPath`.
3. **Genz Flow, Ownership, Arena/Map Runtime & Sorting (`7` `.zx` files, all `->0`)**:
    - `packages/genz/src/analysis/uniqueness/flow/body/slot_flat.zx`: Passed `own: []` (unused when `tracking: true`).
    - `packages/genz/src/analysis/state/ownership/clear/reference.zx`: Hoisted `current_value = in.state.values[in.node]` before `dereference`.
    - `packages/genz/src/analysis/arena_runtime/declarations/methods/lifecycle/rewind_allocator.zx`, `resize/emit_remap.zx`, & `map_runtime/declarations/table/has.zx`: Moved `stmtPos(...)` before the context-consuming expression calls.
    - `packages/genz/src/analysis/collections/append/count.zx`: Passed `body: copy(in.body)` into `bind`.
    - `packages/genz/src/analysis/sorting/worker/context.zx`: Replaced `match` with explicit `if`/`return`, setting `discard: []` cleanly in both returns.
4. **Bisected & Reverted / Deferred to Wave 246**:
    - `packages/compiler/src/rx/analysis/inference/resolve/apply_index.zx` (`1` conflict): Binary-search bisection isolated this single edit (`prev_head = started.buckets[insertion.slot]` hoisted before `.buckets.with(...)`) as causing a reproducible **`+141 MB` (`247 -> 388 MB`)** peak RSS jump in `smoke_stage1.py` (exceeding the `> 1.5x` RSS regression redline); reverted cleanly and deferred for root-cause redesign in Wave 246.
    - `packages/compiler/src/zx/analysis/analyzer/expressions/selection/lower.zx` (`1` conflict): Stayed `1 -> 1` in initial census (`in` at line 24 -> 27); reverted cleanly.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`153 -> 136`, `-17`, `-83.1%` vs `807` Baseline)

| Manifest    | Wave 244 | Wave 245 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       59 |       49 |     -10 |
| `execution` |       94 |       87 |      -7 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **153** |  **136** | **-17** |

- **By File Extension**: `.zx` **`48`** (`65 -> 48`, `-17`), `.rx` **`88`** (`88 -> 88`).
- **By Operation**: `mutating call` `122` (`136->122`), `list update` `7` (`8->7`), `list.push` `6` (`8->6`), `list.pop` `1` (`1->1`).
- **By Reason**: `subsequent_ref` `79` (`92->79`), `borrowed_input` `26` (`28->26`), `shared_storage` `26` (`28->26`), `loop_capture` `5` (`5->5`), `alias_binding` `0`.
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
    13. `zx/modules/native/delivery/run.rx` (`2`)
    14. `zx/modules/link/artifact/signature_next.rx` (`2`)
    15. `rx/analysis/project/constraints/infer/flow_expr.rx` (`2`)
    16. `rx/analysis/project/constraints/infer/effect_task.rx` (`2`)
    17. `rx/analysis/inference/assignment/validation/loop_step.rx` (`2`)
    18. `genz/analysis/uniqueness/flow/body/analyze.rx` (`2`)
    19. `genz/analysis/templates/build.rx` (`2`)
    20. `genz/analysis/scope/bindings/prepare_scope.rx` (`2`)
    21. `genz/analysis/collections/workflow/target_result.rx` (`2`)
    22. `zx/modules/semantic_cache/native_artifact/publish_members.zx` (`1`)
    23. `zx/modules/semantic_cache/native_artifact/publish.rx` (`1`)
    24. `zx/modules/semantic_cache/native_artifact/materialize.rx` (`1`)
    25. `zx/modules/native/publication/publish.rx` (`1`)

## 3. Verification Gates (`w245-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.36s`, `max_rss=248MB`, `bin=10.91MB` (`infer 1879ms, emit 3591ms, write 248ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.30s`, `max_rss=247MB`, `bin=10.91MB` (`infer 1888ms, emit 3596ms, write 255ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
