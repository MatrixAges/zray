# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 206 = `SH4-D` 100% `rx/analysis/inference` Zig elimination + `SH4-F` `project/constraints` end-to-end consolidation: 7 Zig files deleted, `PROD_ZIG NET=-2,360`)
> **Baseline Commit**: pending Wave 206 push on `master` (parent: `0860cc9c7`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap` (`w204-stage2`, `12.47 MB`, SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`), `packages/genz/src/zx/string_append.zig` (`-1,099L`), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is now **100% `.zig`-free** (`types.zig`, `expression.zig`, `nodes.zig`, `scope.zig`, `objects.zig`, `sequences.zig`, `bindings.zig`, `object_closure/replay.zig` all physically deleted).
    - Advanced **`SH4-F`** (`rx/analysis/project/constraints`): deleted `project/constraints/step_scratch.zig` (`-61L`) and absorbed Ports init, module flow/expression constraint collection, solve loop, and publication into `RxExecuteInference`, slimming `constraints.zig` (`-531L` to `525L`), `flow.zig` (`-164L` to `561L`), `contracts.zig` (`-68L` to `150L`), and `signatures.zig` (`-38L` to `140L`).
- **Remaining in `packages/compiler/src/rx/` (`~5.0K` production Zig)**:
    - `rx/modules.zig`, `rx/root.zig`, `rx/schema.zig`, `rx/steps.zig`, `rx/analysis/flow_compile.zig`, `rx/analysis/program.zig`, `rx/analysis/project/{prepare,flow,constraints,mixed,source_graph,contracts,signatures,history}.zig`.
- **Remaining in `packages/genz` (`~6.2K` production Zig)**:
    - `zx/expressions/evaluate.zig`, `zx/uniqueness/{program/{visits,driver},trace,root,memo,summaries}.zig`, `zx/render.zig`, `zx/types.zig`, `zx/modules.zig`, `node/import_payloads.zig`, `zx/module/execution/frame.zig`, `zx/functions/{body,scope,context}.zig`, `zx/construction/publication.zig`.
- **Archived Pilot Note**: Unnecessary `w206-pilot1-green*` / `w204-sh4df-pilot1*` archives in `.zig-cache/verification-tmp/` are obsolete now that `SH4-D` landed; `w204-stage2/` and `w198-stage2/` remain untouched.

## 2. Wave 206 Summary (`SH4-D` + `SH4-F` Inference & Constraints Consolidation)

- **Changes**:
    - Deleted all 6 remaining `inference/*.zig` files (`types.zig`, `expression.zig`, `nodes.zig`, `scope.zig`, `objects.zig`, `sequences.zig`) plus `project/constraints/step_scratch.zig`, completing pure RX/ZX expression evaluation, composite object/sequence/field inference, scope lookup, and project constraint collection under `RxExecuteInference`.
    - Slimmed `project/constraints.zig` (`-531L`), `project/flow.zig` (`-164L`), `project/contracts.zig` (`-68L`), and `project/signatures.zig` (`-38L`).
    - Eliminated a `12,008 MB -> 236 MB` `03d_solver_done` uniqueness/boxing RSS blowup by keeping `ExprResult` (4 fields) and `assignment/registration` / `optional` loop structs `<= 5` fields, removing self-aliasing spreads and post-move `GraphState` reads in `graph/expect`, `assignment/registration/step`, and `optional/{run,advance}`, removing `parse_keep` in `constraints.zig`, and forwarding `solve.outcome.{publication, base_index}` into `InferOutcome` / `collect/finish.zx` / `constraints.zig`.
- **Tier 1 Verification**:
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w206-stage1/bin/zxc-bootstrap`: **`wall=6.67s max_rss=236MB bin=12.33MB STAGE1_SMOKE=PASS`** (`infer 1936ms, emit 2757ms, write 256ms`; down `-5 MB RSS`, `-0.14 MB bin`, `-41ms infer` vs `w204-stage2`).
    - `packages/compiler` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w206-stage1/bin/zxc-bootstrap test`: exit 0 (`test-rx`, `test-frontend`, `zx-integration-tests`).
    - `packages/test` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w206-stage1/bin/zxc-bootstrap test-rx-inference test-rx-text test-rx-cli test-rx-store-paths test-midend-opt test-ownership-contracts`: exit 0 (`test-rx-state-app` 8/8, `RX CLI: 11 scenarios passed`, `test-rx-store-paths` 16/16).
    - `audit_wave.py --base HEAD --wave-gate --check-serve --verbose`: **`AUDIT=PASS POW=PASS`** (`PROD_ZIG: +478 -2838 NET=-2360`, `DEL_FILES=7`, `MAX_SINGLE=-38`, `SEED_NET=+0`, `EFF_RX_ZX=+631`, `unref=0`, `micro_wrap=0`, `ptrCast=-38`, `op_switch=-2`, `REPO_RULES=PASS`).

## 3. Next Wave Candidates (Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap"` until next Tier 2 promotion)

1. **`SH-4` RX Consolidation (`SH4-A` / `SH4-B` / `SH4-C` / remaining `SH4-F`)**:
    - `rx/analysis/flow_compile.zig` (`716L`) + `program.zig`, or `rx/analysis/project/{prepare.zig,flow.zig}` / remaining `constraints.zig` attribute packing + `Signature` glue, or `rx/{modules,root,schema}.zig` + `syntax_adapter`.
2. **`SH-2` `genz` Consolidation**:
    - `zx/functions/{body,scope,context}.zig` (`SH2-B`), `node/{import_payloads,columns}.zig` (`SH2-A`), or `zx/uniqueness/{visits,driver}.zig` (`SH2-D`).
3. **100x Cold `zray -> bin` Performance & RSS Optimization**:
    - Now that `inference/` is 100% RX/ZX and `max_rss=236MB`, inspect hot Zig codegen / cold `zxc build` (`~4.15s / 313 MiB`) and `zxc-bootstrap` compile/link (`~54s / 952 MiB`) paths per `docs/perf_rss_100x_diagnosis.md`.
