# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 209 = 6 historical `packages/test` failures cleared + `library/root.zig` `-192L` + `cli/cache.zig` deleted `-185L` / `cli/compilation/cache/*` + `verification/solver/session.zig` `-26L` + `rx/analysis`: `contracts.zig` deleted `-150L`, `constraints.zig` `-134L`, `expression.zig` `-104L`, `prepare.zig` `-94L`, `types/resolve.zig` `-88L`, `history.zig` `-42L`, `flow_compile.zig` `-25L`, `signatures.zig` `-24L`, `collect.zig` `-19L`, `flow.zig` `-16L`, `initializer.zig` `-5L`, `RxParseExpressionAttr` unified & 11 dead/redundant `rx_analysis_facade` ops retired: `PROD_ZIG NET=-1,087`, `DEL_FILES=2`, `AUDIT=PASS POW=PASS`, `REPO_RULES=PASS`, `STAGE1_SMOKE=PASS` `7.28s / 252MB / 12.63MB`, `compiler`/`cli`/21 `packages/test` suites ALL PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap` (`w204-stage2`, `12.47 MB`, SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Advanced `SH3-C`, `SH5-D`, `SH4-F`, `SH4-B`, `SH3-B` in Wave 209:
        - Cleared all 6 historical `packages/test` failures without relaxing assertions (`test-toolchain`, `test-backend-publish`, `test-scanner-metadata`, `test-expression-preparation`, `test-template-preparation`, `test-type-parser`).
        - Physically `git rm`'d `packages/cli/src/cli/cache.zig` (`-185L`) -> `cli/compilation/cache/*` and `packages/compiler/src/rx/analysis/project/contracts.zig` (`-150L`) -> `rx/analysis/project/contracts/*`.
        - Added `rx/analysis/store/type/resolve_fields.rx`, `rx/analysis/project/constraints/infer/prepare/*`, `rx/analysis/expression/parse_attr/*` (`RxParseExpressionAttr` on `zxc_abi0`), `verification/solver/session/*`; retired 11 dead/redundant ops from `rx/analysis/facade` (`RxFastPathExpression`, `RxValuePolicy`, `RxResultName`, `RxArgsSource`, `RxArgsLocation`, `RxArgsValidate`, `RxStoreTypeDiagnostic`, `RxNamedPosition`, `RxCompiledAdmission`, `RxForestRoot`, `RxTaskCaptureInit`, `RxTaskCaptureMark`).
        - Strict discipline kept: `packages/core/` untouched, zero worktrees, zero `--serve`/`zig` leaks, `.zig-cache/verification-tmp/w209-pilot-stage1` cleaned (retaining `w204-stage2` and `w198-stage2`).

## 2. Wave 209 Summary & Verified Metrics

- `audit_wave.py --base HEAD --wave-gate --check-serve --verbose`: **`AUDIT=PASS POW=PASS`** (`PROD_ZIG: +492 -1579 NET=-1087`, `DEL_FILES=2`, `MAX_SINGLE=+41 (packages/cli/src/cli/compilation/state.zig)`, `SEED_NET=+0`, `EFF_RX_ZX=+1159`, `unref=0`, `micro_wrap=0`, `ptrCast=+0`, `op_switch=-1`, `entries=+0`).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `smoke_stage1.py --bin .zig-cache/verification-tmp/w209-pilot-stage1/bin/zxc-bootstrap`: **`wall=7.28s max_rss=252MB bin=12.63MB STAGE1_SMOKE=PASS`**.
- `packages/compiler` (`zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w209-pilot-stage1`): `COMPILER_TEST=PASS`.
- `packages/cli` (`zig build` + `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w209-pilot-stage1`): `CLI_BUILD_TEST=PASS`.
- `packages/test` (all 21 suites across Batch 1–3 passed with `-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w209-pilot-stage1`):
    - Batch 1: `test-toolchain` (8/8), `test-expression-preparation`, `test-type-parser`, `test-template-preparation`, `test-scanner-metadata`, `test-backend-publish` (`BATCH1=PASS`).
    - Batch 2: `test-library-codec`, `test-semantic-cache`, `test-persistent-cache` (5/5), `test-verification` (8/8 + 31 scenarios), `test-enum-verification` (74/74), `test-verification-resources` (`BATCH2=PASS`).
    - Batch 3: `test-rx-inference`, `test-rx-cli` (11/11), `test-rx-project-cli` (9/9), `test-rx-store-paths` (16/16), `test-rx-state-app` (8/8), `test-watch-recovery`, `test-rx-watch`, `test-loop-string-copy`, `test-ownership-contracts` (`BATCH3=PASS`).

## 3. Next Wave Priority (Per `docs/behavior_health_diagnosis.md` §2.3 & User `100x` Mandate)

1. **Immediate Priority — End-to-End `zray -> bin` Cold Measurement & `bin` Headroom Slimming**:
    - Per `docs/behavior_health_diagnosis.md`, `zxc-bootstrap` `bin` size is at **`12.63 MB`** (only `0.37 MB` below the `13.00 MB` redline), and end-to-end `zray -> bin` cold wall-time & RSS have not been re-measured since Wave 193 (`54.65s / 952.1 MiB` bootstrap cold, `4.31s / 312.6 MiB` `zxc build` cold).
    - Measure current `master` end-to-end `zray -> bin` cold wall-time & peak RSS + audit why `bin` grew from `11.86 MB -> 12.63 MB`, then execute a pure `100x` / generated-bloat slimming wave (e.g., trim unused generated facades / split oversized value-passed facade structs / compress generated tables) to widen `bin` headroom well below `13.00 MB` before resuming heavy self-hosting deletions.
2. **Subsequent Self-Hosting Candidates**:
    - `cli/compilation/{state,emit}.zig` (retire `state.zig`'s `+41L` bridge & absorb `cli/compilation`) or `compiler/rx/{modules,root,schema}.zig` (`SH4-A`) / `rx/analysis/project/constraints.zig` remaining glue (`SH4-F`).
