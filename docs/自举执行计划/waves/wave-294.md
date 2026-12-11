# Wave 294: `H1` Part 1 — Prefix-Convention Module Specifier Fallback

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 3 (`docs/zx_low_hanging_cleanup_plan.md` `H1` Part 1 — Compiler Prefix-Convention Support; `SEED_NET=0`, `unref=0`)

## 1. Compiler & Generator Prefix-Convention Resolution

1. **Pure ZX Package Prefix & Convention Helpers**:
    - Added [prefix.zx](../../../packages/compiler/src/zx/modules/project/target/package/prefix.zx) to match bare specifiers (`<prefix>/<subpath>`) against trimmed root prefixes from `alias_roots`.
    - Added [convention.zx](../../../packages/compiler/src/zx/modules/project/target/package/convention.zx) to probe `<root>/<name>.zx` and `<root>/<name>/index.zx` via `selectAlias` against the indexed source table.
2. **ZX Import Delivery & Target Resolution**:
    - Wired `package_prefixes` into [execution/delivery/model.zx](../../../packages/compiler/src/zx/modules/project/execution/delivery/model.zx), [run.rx](../../../packages/compiler/src/zx/modules/project/execution/delivery/run.rx), [target.rx](../../../packages/compiler/src/zx/modules/project/execution/delivery/target.rx), [package.rx](../../../packages/compiler/src/zx/modules/project/execution/delivery/package.rx), and [frame.zig](../../../packages/compiler/src/zx/modules/project/execution/delivery/frame.zig) when `package_scopes` is empty, preserving explicit `packages` precedence and existing diagnostics.
    - Updated [target/host.zig](../../../packages/compiler/src/zx/modules/project/target/host.zig) (`resolveIndexed`, `resolvePackage` via `ProjectPackageSelect`, and `resolveConventionPackage`) to resolve unscoped prefix-convention specifiers before falling through to `ProjectPackageAdmission` error reporting.
3. **RX Source & Dependency Graphs + Parser Request Forwarding**:
    - Wired `package_prefixes` into [source_graph/references/route/model.zx](../../../packages/compiler/src/rx/analysis/project/source_graph/references/route/model.zx), [resolve.zx](../../../packages/compiler/src/rx/analysis/project/source_graph/references/route/resolve.zx), [references/model.zx](../../../packages/compiler/src/rx/analysis/project/source_graph/references/model.zx), [deliver.zx](../../../packages/compiler/src/rx/analysis/project/source_graph/references/deliver.zx), and [collect.zig](../../../packages/compiler/src/rx/analysis/project/source_graph/collect.zig), including `package_fallback` retry to `.zx` / `/index.zx` when `<Call module="..."/>` targets a `.zx` file (while preferring `.rx` when both stems exist).
    - Wired `package_prefixes` into [rx/dependency_graph/edge/{model.zx,scan.zx,advance.rx,resolve.zx}](../../../packages/compiler/src/rx/dependency_graph/edge/resolve.zx), [rx/modules.zig](../../../packages/compiler/src/rx/modules.zig), [rx/analysis/project.zig](../../../packages/compiler/src/rx/analysis/project.zig), [build/generate_parser.zig](../../../packages/compiler/build/generate_parser.zig), and [build/resident/modules.zig](../../../packages/compiler/build/resident/modules.zig).
4. **Tests**:
    - Added prefix-convention, barrel index, explicit `packages` override, scoped-isolation, missing/unknown failure, same-stem `.rx`/`.zx` disambiguation, and `<Call module>` `.zx` fallback tests in [project_test.zig](../../../packages/test/tests/modules/import_paths/project_test.zig) and [rx_root_test.zig](../../../packages/test/tests/modules/import_paths/rx_root_test.zig).
5. **Follow-Up Scope Note (`H1` Part 2)**:
    - Because promoted `stage0` (`w280-stage3`) pre-dates prefix-convention fallback, deleting the `202` identity entries from `source_packages.zig` and `cli`/`pkgs` `source.json` waits until immediately after the next merged Tier 2 `stage0` promotion.

## 2. Verification

- **`w294-stage1` Build & `smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=11.20s, max_rss=253MB, bin=11.31MB`** (`infer=4945ms, emit=4248ms, write=281ms`, **`STAGE1_SMOKE=PASS`**).
- **Real Stripped-Manifest Zero-Diff Proof (`w294-stage1`, `packages` stripped `213 -> 11` keeping only aliases)**:
    - `main.json`: `4,881` generated `.zig` files, **`0` byte diffs**.
    - `execution.json`: `4,423` generated `.zig` files, **`0` byte diffs**.
    - `io.json`: `278` generated `.zig` files, **`0` byte diffs**.
    - `host.json`: `290` generated `.zig` files, **`0` byte diffs**.
    - **`ALL_MANIFESTS_ZERO_DIFF_PROOF=PASS`** (`9,872` generated `.zig` files verified byte-identical).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`): **`exit 0`**.
    - `packages/cli` (`test`, `test-stores`, `install`): **`exit 0`**.
    - `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` (`test-zx-import-paths` [`9/9` `project_test` + `3/3` `rx_root_test` + `resolve_test` + `14/14` CLI], `test-rx-inference`, `test-module-graphs`, `test-ownership-contracts`, `test-rx-state-app`, `test-rx-union-switch`, `test-rx-attribute-runtime`, `test-rx-text`, `test-verification`): **`exit 0`**.
    - `scripts/test_repo_rules.py`, `scripts/check_repo_rules.py` (`REPO_RULES=PASS`), and `skills/codex-executor/scripts/audit_wave.py` (`AUDIT=PASS`): see commit gate checks.
