# Wave 297: `H4` Part 2B — Unreferenced Export Pruning (`211 -> 0`) & Hard-Gate Promotion (`H4 [x]`)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 3 (`docs/zx_low_hanging_cleanup_plan.md` `H4` Final Closure; `SEED_NET=0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Iterative Unreferenced Export Pruning (`211 -> 0`)

1. **Structured Export & Cascading Dead-Module Cleanup**:
    - **Pass 1**: Pruned all `211` baseline unreferenced exports (`69` constants, `142` types) across `108` `.zx` files in `compiler`, `core`, `genz`, `lint`, `cli`, and `pkgs`, plus unused `import` / `import type` bindings left behind by removed declarations, formatted with `zxc fmt --write`.
    - **Pass 2**: Deleted `3` newly unreferenced modules (`packages/genz/src/analysis/state/ownership/const.zx`, `packages/genz/src/analysis/state/ownership/helper/declare.zx`, `packages/compiler/src/zx/ir/compare/model.zx`) and pruned `26` cascading unreferenced exports across `19` `.zx` files (`type`, `enum`, `constant`).
    - **Pass 3**: Deleted `1` newly unreferenced module (`packages/compiler/src/verification/graph/selection/model.zx`) and pruned `15` cascading unreferenced exports across `9` `.zx` files.
    - **Pass 4**: Pruned the final `3` cascading exports in [block/effect/model.zx](../../../packages/compiler/src/verification/execution/block/effect/model.zx) and [block/model.zx](../../../packages/compiler/src/verification/execution/block/model.zx), reaching **`unreferenced_files=0, unreferenced_exports=0`** across all 7 workspace manifests (`12,459 / 12,514` reachable).

## 2. Hard-Gate Promotion

1. **[check_repo_rules.py](../../../scripts/check_repo_rules.py)**:
    - Promoted `--report-unreferenced-json <path...>` to a fatal hard gate (`check_unreferenced_reports`, exiting `1` / `REPO_RULES=FAIL` on any unreferenced file or export), added `--report-unreferenced-bin <zxc-bootstrap>` to execute `report_unreferenced.py` directly, and added `--unreferenced-warn-only` for non-fatal exploration (preserving `summarize_unreferenced_reports`).
2. **[audit_wave.py](../../../skills/codex-executor/scripts/audit_wave.py)**:
    - Added `--unreferenced-json` and `--unreferenced-bin` full-repo compiler module-graph checks that append `unref_repo(<f>f/<e>e)` to `hard_fails` and report `unref_repo=<f>f/<e>e` on the `EFF_RX_ZX` summary line.
3. **[test_repo_rules.py](../../../scripts/test_repo_rules.py)**:
    - Extended `test_report_unreferenced_merge_and_warning_hook` to assert both `check_repo_rules.py --report-unreferenced-json` (`FAIL` vs `PASS`) and `audit_wave.py --diagnosis-gate --unreferenced-json` (`FAIL` vs `PASS`).
4. **Rule Checklists Closed (`H4 [x]`)**:
    - Marked **`[x]`** on `H4` in [docs/zx_low_hanging_cleanup_plan.md](../../zx_low_hanging_cleanup_plan.md) and [docs/todos_self_hosted.md](../../todos_self_hosted.md).

## 3. Verification

- **`w297-stage1` Build & `smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.50s, max_rss=252MB, bin=11.31MB`** (`infer=4981ms, emit=4255ms, write=294ms`, `9,858` modules analyzed, **`STAGE1_SMOKE=PASS`**).
- **7-Manifest Zero-Unreferenced Proof (`scripts/report_unreferenced.py --bin w297-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Live Hard-Gate Proofs**:
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>`: **`AUDIT=PASS`** (`EFF_RX_ZX: raw +38/-1418 net -1380, ..., unref=0, unref_repo=0f/0e`).
- **Regression Suites**:
    - `packages/cli` (`test`, `test-stores`, `install`) + `store_paths_test.ts` (`16/16`) + `watch_test.ts` (`1/1`): **`exit 0`**.
    - `packages/pkgs` (`zig build`), `packages/compiler` (`test-rx`, `test`): **`exit 0`**.
    - `packages/test` (`test-zx-import-paths`, `test-rx-inference`, `test-module-graphs`, `test-ownership-contracts`, `test-rx-state-app`, `test-rx-union-switch`, `test-verification`, `test-function-effects`, `test-types-sharding`, `test-bytes-index`, `test-u64-map`, `test-map-set`, `test-arena`): **`exit 0`**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
