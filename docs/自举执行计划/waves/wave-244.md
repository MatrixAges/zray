# Wave 244: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3i (Host/Growth/Gateway Stale-State Cleanup, Native Owner Cascade, Roots/Scan & VM Env Loop)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w244-stage1/bin/zxc-bootstrap` (`10.92 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 20 `.zx` files, no `stage0` promotion)

## 1. Scope & Changes (20 `.zx` Files)

1. **Native Publication & Dependency Graph (`3` `.zx` files)**:
    - `packages/compiler/src/zx/modules/native/publication/record.zx` (`->0`): Replaced `owner.namespace.push(name)[0]` with `copyNames(owner.namespace).push(name)[0]`, eliminating the `publish_members.zx` cascade (`1->0`).
    - `packages/compiler/src/rx/dependency_graph/edge/scan.zx` (`->0`): Converted optional `step: TreeStep?` to non-optional `TreeStep`, collapsing split `state.pending` assignments into a single `state.pending = step.pending`.
    - `packages/compiler/src/rx/dependency_graph/reference/scan.zx`: Lowered `parallel`/`module_step` increments and `missing_input` updates to expressions (`arm_frame_budget` cleared; exposes 4 remaining `state.facts`/`state.events` branch-join conflicts for Wave 245).
2. **Compiler Roots, Scans, Analyzer & VM (`6` `.zx` files, all `->0`)**:
    - `packages/compiler/src/zx/modules/artifact/roots/{body_root,function_root,native_root}.zx`: Cleared `state.roots = []` / `row.roots = []` along invalid branches (`valid = false`).
    - `packages/compiler/src/backends/zig/regular_calls/scan.zx`: Inlined fresh `[]` literals instead of reusing `empty_u64`.
    - `packages/compiler/src/zx/analysis/analyzer/iteration/environment.zx`: Replaced reused `empty: Captures` with inline literals.
    - `packages/compiler/src/verification/execution/engine/vm/step_scope.zx`: Replaced `f.saved_env` + `setBinding` across `match` arms with a single `loop` constructing `next_env` from `f.saved_env` elements without weakening `f`.
3. **Genz Host-Node, Allocator, Growth & Gateway (`11` `.zx` files, all `->0`)**:
    - `packages/genz/src/analysis/allocator/wrapped_type.zx`: Replaced shared `values` alias across `match` arms with direct `offset` read and per-arm `state.extra.*` updates.
    - `packages/genz/src/analysis/host/node/task/execute_request.zx`, `self_binding.zx`, `context/cleanup.zx`, `context/close.zx`, `task/complete/{queue,prepare}.zx`, `enqueue/input.zx`, `runner/finalize.zx`, `growth/declarations/slice_type.zx`: Replaced stale `in.*` / `in.ast.*` / `in.tree.*` / `decoded.ast` / `in.extra` reads with the live updated state values (`created.state`, `nullable.state`, `self.state`, `destroyed`, `started.ast`, `release.state`, `read.state`, `data_type.state`, `decoded`, `released.state`, `slice_type.state`).
    - `packages/genz/src/analysis/gateway/http/head_headers.zx`: Replaced stale `state.{whiles,values,types}` reads with `valid_values.*` (hoisting scalar `u32` IDs before spreading `...valid_values`).

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`171 -> 153`, `-18`, `-81.0%` vs `807` Baseline)

| Manifest    | Wave 243 | Wave 244 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |       74 |       59 |     -15 |
| `execution` |       97 |       94 |      -3 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |  **171** |  **153** | **-18** |

- **By Operation**: `mutating call` `136` (`152->136`), `list.push` `8` (`10->8`), `list update` `8` (`8->8`), `list.pop` `1` (`1->1`).
- **By Reason**: `subsequent_ref` `92` (`100->92`), `borrowed_input` `28` (`37->28`), `shared_storage` `28` (`29->28`), `loop_capture` `5` (`5->5`), `alias_binding` `0`.
- **Top 25 Remaining Files**:
    1. `genz/analysis/tasks/parallel/execute/run.rx` (`5`)
    2. `genz/analysis/statements/traversal/execute/next_action.rx` (`5`)
    3. `zx/analysis/analyzer/analyze_module.rx` (`4`)
    4. `rx/dependency_graph/reference/scan.zx` (`4`)
    5. `rx/analysis/program/lower/fulfill_call_body.rx` (`4`)
    6. `genz/analysis/entry/public/arena/parameters.zx` (`4`, deferred OOM SEGV root-cause)
    7. `zx/ownership/runtime/execute/statements.zx` (`3`)
    8. `zx/modules/source_signature/declarations.rx` (`3`)
    9. `zx/analysis/analyzer/expressions/traversal/utilities/finish.rx` (`3`)
    10. `rx/analysis/program/statements/traversal/advance.zx` (`3`)
    11. `rx/analysis/inference/solve/apply_seq.rx` (`3`)
    12. `genz/analysis/iteration/workflow/execute/advance.rx` (`3`)
    13. `backends/hardware/construction/lower/binary.zx` (`3`)
    14. `zx/modules/native/delivery/run.rx` (`2`)
    15. `zx/modules/link/artifact/signature_next.rx` (`2`)
    16. `rx/analysis/project/constraints/infer/flow_expr.rx` (`2`)
    17. `rx/analysis/project/constraints/infer/effect_task.rx` (`2`)
    18. `rx/analysis/inference/assignment/validation/loop_step.rx` (`2`)
    19. `genz/analysis/uniqueness/flow/body/analyze.rx` (`2`)
    20. `genz/analysis/templates/build.rx` (`2`)
    21. `genz/analysis/scope/bindings/prepare_scope.rx` (`2`)
    22. `genz/analysis/collections/workflow/target_result.rx` (`2`)
    23. `zx/modules/semantic_cache/native_artifact/publish_members.zx` (`1`)
    24. `zx/modules/semantic_cache/native_artifact/publish.rx` (`1`)
    25. `zx/modules/semantic_cache/native_artifact/materialize.rx` (`1`)

## 3. Verification Gates (`w244-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`):
    - Run 1: `wall=7.41s`, `max_rss=246MB`, `bin=10.92MB` (`infer 1885ms, emit 3577ms, write 262ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.34s`, `max_rss=246MB`, `bin=10.92MB` (`infer 1893ms, emit 3596ms, write 268ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit 0).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit 0).
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=...` -> passed (exit 0).
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`).
