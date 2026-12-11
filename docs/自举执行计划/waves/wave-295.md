# Wave 295: `H4` Part 1 — Compiler Module-Graph Unreferenced File & Export Report

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 3 (`docs/zx_low_hanging_cleanup_plan.md` `H4` Part 1 — Module-Graph Unused Symbol Report & Tooling; `SEED_NET=0`, `unref=0`)

## 1. Compiler, CLI, & Workspace Reporting Tooling

1. **Compiler Module-Graph Unreferenced Analyzer**:
    - Added [unreferenced.zig](../../../packages/compiler/src/zx/modules/unreferenced.zig) (`ExportKind`, `DeclaredExport`, `Finding`, `scanZxExports`, `Collector`, `analyzeZxProject`) and re-exported `pub const unreferenced` from [project.zig](../../../packages/compiler/src/zx/modules/project.zig) and [root.zig](../../../packages/compiler/src/root.zig).
    - Tracks entry roots (`entry_files`), reachable modules, star re-export wildcard targets, `export default` `Input`/`Output` exemptions, intra-file `self_used` references, braced vs default ZX imports (`importSourceAt`), RX `<Type from as>` / `<Call fn>` / expression `Alias.Member` references, and JSON payload serialization (`Collector.writeJson`).
    - Wired `unreferenced_sink: ?*frontend.project.unreferenced.Collector` into [rx/analysis/project.zig](../../../packages/compiler/src/rx/analysis/project.zig) inside `Derivation.graph` before `compactReachableRx`, and added `ZXC_REPORT_UNREFERENCED` output in [shared_generation.zig](../../../packages/compiler/build/shared_generation.zig).
2. **CLI `zxc check --report-unreferenced` & Ownership Fix**:
    - Wired `--report-unreferenced` across `packages/cli/src/arguments/{const,model,initial,scan,lint_options,options}.zx`, [package/command/const.zx](../../../packages/cli/src/package/command/const.zx), [cli/rx/preparation/project.zig](../../../packages/cli/src/cli/rx/preparation/project.zig), and [cli/loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig) (`collectProjectSourceFiles`, `runCheck`, `inspectFile`).
    - Added `copy(explicit)` in [cli/abi/plan/resolve.zx](../../../packages/cli/src/cli/abi/plan/resolve.zx) to resolve a latent `shared_storage` ownership conflict exposed when running `w295-stage1` over the `cli` manifest.
3. **Cross-Manifest Aggregation & Warning Hook**:
    - Added [report_unreferenced.py](../../../scripts/report_unreferenced.py) to run `zxc-bootstrap` with `ZXC_REPORT_UNREFERENCED` across the 4 compiler manifests (`main`, `execution`, `io`, `host`) plus auto-discovered `cli` and `pkgs` manifests (`normalize_payload` remapping copied `compiler_rules/*`, `compiler_path/*`, `lint_rules/*`, and `package_rules/*` paths into canonical workspace coordinates) and merge reachability/references.
    - Added warning hook `summarize_unreferenced_reports` / `--report-unreferenced-json` in [check_repo_rules.py](../../../scripts/check_repo_rules.py).
4. **Tests**:
    - Added unit test in [unreferenced.zig](../../../packages/compiler/src/zx/modules/unreferenced.zig), module link check in [project_test.zig](../../../packages/compiler/tests/modules/project_test.zig), RX sink integration test in [rx_root_test.zig](../../../packages/test/tests/modules/import_paths/rx_root_test.zig), and Python unit + live CLI E2E tests (`test_report_unreferenced_merge_and_warning_hook`, `test_zxc_check_report_unreferenced_zx_and_rx`) in [test_repo_rules.py](../../../scripts/test_repo_rules.py).

## 2. Verification & 6-Manifest Workspace Baseline

- **`w295-stage1` Build & `smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=11.18s, max_rss=251MB, bin=11.31MB`** (`infer=4962ms, emit=4198ms, write=295ms`, **`STAGE1_SMOKE=PASS`**).
- **Full 6-Manifest Workspace Baseline (`scripts/report_unreferenced.py --bin w295-stage1`)**:
    - `manifests=6` (`main`, `execution`, `io`, `host`, `cli`, `pkgs`), `reachable=12,439 / 12,951`, `exports=11,124`.
    - **`unreferenced_files=457`**, **`unreferenced_exports=211`** (manual audit confirmed zero false positives inside `unreferenced.zig`; remaining `457` files break down into `genz/analysis` 137, `verification/execution` 99, `zx/frontend` 26, `core/integer` 19, `zx/modules` 18, `zx/ir` 16, `inputs/collection` 14, `rx/analysis` 12, `zx/analysis` 12, `core/bytes_index` 11 [test-only core lib], `verification/call_cache` 11, `cli/library` 10, `core/u64_map` 9 [test-only core lib], `pkgs/install` 8, `core/bytes` 7, `verification/contracts` 7, `backends/zig` 4, `core/error_effects` 4, `genz/ast` 4, `library/initializers` 3, `verification/{graph,memo}` 3+3, `zx/ownership` 3, `core/column_{lengths,set}` 2+2, `rx/{schema,syntax}` 2+2, `verification/predicate` 2, and singletons in `cli/package`, `cli/workspace_files`, `inputs/snapshot`, `library/admission`, `pkgs/registry`, `verification/{returns,scalar}`).
    - **Wave 296 (`H4` Part 2) Follow-Up Note**: Respect `packages/test` core libraries (`core/bytes_index/*` and `core/u64_map/*`) either by adding `packages/test` core library entries or confirming before deletion, then prune verified dead `.zx`/`.rx` files and unused exports across compiler/core/genz/cli/pkgs and promote `check_repo_rules.py` + `audit_wave.py` to hard gates.
- **Regression Suites & Repo Gates**:
    - `packages/cli` (`test`, `test-stores`, `install`): **`exit 0`**.
    - `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test`): **`exit 0`**.
    - `packages/test` (`test-zx-import-paths`, `test-rx-inference`, `test-module-graphs`, `test-ownership-contracts`, `test-rx-state-app`, `test-rx-union-switch`): **`exit 0`**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - `scripts/check_repo_rules.py` (`REPO_RULES=PASS`) & `skills/codex-executor/scripts/audit_wave.py` (`AUDIT=PASS`): see commit gate checks.
