# Wave 343: `zx_pipeline_lint_plan.md` P1 — Semantic Pipeline Lint Rules (`R1`–`R3`) & Workspace Census

- **Date**: 2026-12-12
- **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w336-stage3/bin/zxc-bootstrap` (`11.82 MB` / `12,389,328 B`, SHA-256 `bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`)
- **Wave Type**: Semantic Pipeline Lint & Census Integration (`PROD_ZIG: +32 -1 NET=+31`, `MAX_SINGLE: +26`, `SEED_NET: +0`)

## 1. Implementation Summary

1. **`packages/lint/src/semantic/pipeline/` (13 new pure `.zx` modules)**:
    - Shared model & formatting budget helpers: `model.zx`, `valid_span.zx`, `rewrite_stage.zx` (enforces `indent + 7 + stage.length <= 90` and `prefix + text.length <= 90`).
    - **R1 `prefer-pipeline-nested-call`** (`nested/{step.zx,inspect.zx}`, `nested_calls.zx`): detects `>= 3` nested call stages without type widening, mixed side effects, branch-sensitive ops, or multi-line spans.
    - **R2 `prefer-pipeline-const-chain`** (`chain/{eligible.zx,forbidden.zx,rewrite.zx,scan.zx}`, `const_chains.zx`): detects `>= 3` single-use `const` chain stages (excluding effectful callees, control flow, explicit type annotations, and >90-col rewrites), extending into terminal `return` when unique.
    - **R3 `pipeline-redundant-stage`** (`redundant_stage.zx`) + entry collector `collect.zx`.
2. **Facade & Workspace Census Wiring**:
    - `packages/lint/src/facade/model.zx` & `packages/lint/src/facade/facade.rx`: added `Op.LintPipeline` dispatching to `../semantic/pipeline/collect` (`EFF_RX_ZX: +13/-0`).
    - `packages/lint/src/source.zig` (`+26`): added `pipeline_op`, `isEffectfulCallee`, and `pub fn collectPipelineHints`.
    - `packages/compiler/build/shared_generation.zig` (`+6/-1`): added `CensusKind.pipeline` and `ZXC_REPORT_PIPELINE_HINTS` census support.
3. **E2E Tests (`packages/test/tests/language/pipeline_test.zig`)**:
    - Added 3 test blocks covering R1 (`prefer-pipeline-nested-call`), R2 (`prefer-pipeline-const-chain`), and R3 (`pipeline-redundant-stage`), plus anti-rule exclusions (multi-use intermediates, explicit types, conditionals, >90-col lines, effectful callees).

## 2. Verification & Gate Audits

| Check                           | Command / Scope                                                                                                                                   | Observed Result                                                                                         |
| :------------------------------ | :------------------------------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------ |
| Stage1 Smoke (`w343-stage1`)    | `scripts/smoke_stage1.py --bin w343-stage1/bin/zxc-bootstrap`                                                                                     | **`wall=10.27s`, `max_rss=249MB`, `bin=11.85MB` (`STAGE1_SMOKE=PASS`)**                                 |
| Workspace Pipeline Census       | 6-manifest `ZXC_REPORT_PIPELINE_HINTS` (`main`, `execution`, `io`, `host`, `cli`, `pkgs`)                                                         | **`findings=3 files=3` (`0` false positives): `cli` x2 (`R1`), `compiler` x1 (`R2`)**                   |
| Ownership & Shortcut Census     | 6-manifest `census_semantic_shortcuts.py` on `w343-stage1`                                                                                        | **`OWNERSHIP_AUDIT=0`**, `findings=124 files=48` (`narrow_append=0`, `linear_search=0`, `byte_magic=0`) |
| Unreferenced Reachability       | 7-manifest `scripts/report_unreferenced.py --fail-on-findings`                                                                                    | **`manifests=7 files=0 exports=0 reachable=11947/12002`**                                               |
| Core Packages & Lint            | `compiler` (`test-rx test`), `cli` (`build`, `test`, `test-stores`, `store_paths_test 16/16`, `watch_test 1/1`), `pkgs` `build`, 6-pkg `zxc lint` | **All passed (`0` lint errors, exit `0`)**                                                              |
| Tier 1 Suites (`packages/test`) | Batch B (`15` suites incl. `ReleaseSafe test-arena` + `test-pipeline`) + Batch C (`12` suites) under `-Dstage0=w336-stage3`                       | **`27/27` suites passed (`ALL_TIER1_SUITES=PASS`)**                                                     |
| Repo Rules & Wave Audit         | `test_repo_rules` (`26/26 OK`), `check_repo_rules.py --files --base HEAD --check-serve`, `audit_wave.py --diagnosis-gate --check-serve`           | **`REPO_RULES=PASS` · `AUDIT=PASS`** (`PROD_ZIG: +32 -1 NET=+31`, `MAX_SINGLE=+26`, `SEED_NET=+0`)      |

## 3. Workspace Pipeline Census Findings (`ZXC_REPORT_PIPELINE_HINTS`)

1. `[R1_nested_call]` `packages/cli/src/cli/build/workspace/modules_fingerprint.zx:59`: `chunks -> bytes.concatAll(_) -> crypto.blake3(_) -> encoding.encodeHex(_)`
2. `[R1_nested_call]` `packages/cli/src/package/store/cache/stamp/finish.zx:32`: `in.chunks -> bytes.concatAll(_) -> crypto.blake3(_) -> encoding.encodeHex(_)`
3. `[R2_const_chain]` `packages/compiler/src/zx/frontend/resources/expansion/replace.zx:56`: `state.segments.push(prefix).value -> _.push(delimiter).value -> _.push(content).value -> _.push(delimiter).value`
