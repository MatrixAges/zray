# Wave 247: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3l (RX `declarations`/`finish`/`apply_seq`/`templates`/`scope`/`resolve` Decoupling & `copy(u8[][])` SEGV Isolation)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w247-stage1/bin/zxc-bootstrap` (`10.88 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 10 `.rx`/`.zx` files, no `stage0` promotion)

## 1. Scope & Changes (10 `.rx`/`.zx` Files)

1. **`finish.rx`, `apply_seq.rx`, & `templates/build.rx` (`8 -> 0`)**:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/utilities/request.zx`: Wrapped `values: copy(frame.values)` (`finish.rx 3->0`).
    - `packages/compiler/src/rx/analysis/inference/solve/seq_in.zx`: Wrapped `values: copy(in.state.pending.sequences.elements[row])` (`apply_seq.rx 3->0`).
    - `packages/genz/src/analysis/templates/{literal.zx, build.rx}`: Evaluated `literal` on `$in` before `initialize` in `build.rx`, allocating AST context inside `literal.zx` only after the two early `null` guards (`templates/build.rx 2->0`).
2. **`source_signature/declarations.rx` (`3 -> 2`) & `scope/bindings/alias_borrowed.zx` (`prepare_scope.rx 2 -> 1`)**:
    - `packages/compiler/src/zx/modules/source_signature/declarations.rx`: Deferred `initial` to the declaration-diagnostic failure `<Else>` branch and constructed fields directly in success/exports/signature returns (`$ctx.initial` eliminated; `list.bytes` and `$in.declarations` remain at 2).
    - `packages/genz/src/analysis/scope/bindings/alias_borrowed.zx`: Replaced shared `empty_updates` / `empty_borrowed` / `empty_sources` aliases, copied `source.borrowed_symbols`, and isolated & replaced `copy(source.names)` (`u8[][]`) with an explicit outer-slice `u8[][]` loop after confirming `copy(source.names)` triggered an `exit=245` (`SIGSEGV`) in `smoke_stage1.py` (matching the Wave 240 `arena/parameters.zx` `copy(u8[][])` SEGV). (`prepare_scope.rx` dropped `2->1`; `alias_borrowed.zx` retains 1 inner-slice element update conflict because outer-slice copy preserves shared `u8[]` elements.)
3. **Inference Resolve Loops (`resolve/{model, apply_resolve}.zx`, `{validation, signatures}/loop_step.rx`)**:
    - `packages/compiler/src/rx/analysis/inference/resolve/{model.zx, apply_resolve.zx}`: Narrowed `ApplyInput.outcome` to `Outcome.Omit("state")` and returned `{ resolver, index_changed }` from `apply_resolve`.
    - `packages/compiler/src/rx/analysis/inference/assignment/validation/loop_step.rx` (`2->1`) & `project/signatures/loop_step.rx` (`1->1`): Omitted replaced `resolve_state`/`resolve`/`resolver`/`resolved_nodes` across `$in.omit([...])` and moved post-resolve `advance` into `<If>`, eliminating `$in.resolve_state` (`$in.resolver` shared between `resolve/run` and `apply_resolve` remains 1 each).

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`123 -> 112`, `-11`, `-86.1%` vs `807` Baseline)

| Manifest    | Wave 246 | Wave 247 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       38 |       34 |      -4 |
| `execution` |       85 |       78 |      -7 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **123** |  **112** | **-11** |

- **By File Extension**: `.zx` **`38`** (`38 -> 38`), `.rx` **`74`** (`85 -> 74`, `-11`).
- **By Operation**: `mutating call` `99` (`110->99`), `list update` `7` (`7->7`), `list.push` `5` (`5->5`), `list.pop` `1` (`1->1`).
- **By Reason**: `subsequent_ref` `67` (`75->67`: `main 16`, `execution 51`), `borrowed_input` `24` (`25->24`: `main 9`, `execution 15`), `shared_storage` `18` (`20->18`: `main 8`, `execution 10`), `loop_capture` `3` (`3->3`: `main 1`, `execution 2`), `alias_binding` `0`.
- **Top 25 Remaining Files**:
    1. `genz/analysis/tasks/parallel/execute/run.rx` (`5`)
    2. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    3. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    4. `rx/dependency_graph/reference/scan.zx` (`4`)
    5. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    6. `genz/analysis/entry/public/arena/parameters.zx` (`4`, deferred `copy(u8[][])` SEGV fix)
    7. `rx/analysis/program/statements/traversal/advance.zx` (`3`)
    8. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    9. `backends/hardware/construction/lower/binary.zx` (`3`)
    10. `zx/modules/source_signature/declarations.rx` (`2`)
    11. `zx/modules/link/artifact/signature_next.rx` (`2`)
    12. `rx/analysis/project/constraints/infer/flow_expr.rx` (`2`)
    13. `rx/analysis/project/constraints/infer/effect_task.rx` (`2`)
    14. `genz/analysis/uniqueness/flow/body/analyze.rx` (`2`)
    15. `genz/analysis/collections/workflow/target_result.rx` (`2`)
    16. `zx/modules/semantic_cache/native_artifact/publish.rx` (`1`)
    17. `zx/modules/native/interface.rx` (`1`)
    18. `zx/modules/native/delivery/run.rx` (`1`)
    19. `zx/modules/external/signature.rx` (`1`)
    20. `zx/analysis/semantic/resolving/tagged_union.zx` (`1`)
    21. `zx/analysis/semantic/resolving/select.zx` (`1`)
    22. `zx/analysis/semantic/resolving/object.zx` (`1`)
    23. `zx/analysis/semantic/resolving/intersect.zx` (`1`)
    24. `zx/analysis/semantic/merging/append_recursive.zx` (`1`)
    25. `zx/analysis/semantic/merging/append.zx` (`1`)

## 3. Verification Gates (`w247-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.40s`, `max_rss=248MB`, `bin=10.88MB` (`infer 1868ms, emit 3575ms, write 272ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.29s`, `max_rss=248MB`, `bin=10.88MB` (`infer 1856ms, emit 3598ms, write 265ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit `0`).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
