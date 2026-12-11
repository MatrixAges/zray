# Wave 306: Eliminate All Non-Redundant `std:integer.widen*` Calls in `packages/genz/src`

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Integer widening self-hosted cleanup Part 6 (non-redundant `std:integer.{widen,widenShort,widenByte,widenSigned}` elimination across `packages/genz/src`: `746` `.zx` files modified, `1,843` calls -> `0`, `572` unused `std:integer` imports pruned; `PROD_ZIG +0/-0 NET=0`, `SEED_NET=0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Pilot & Disjoint Parallel Expansion Summary

1. **Pilot (`packages/genz/src/analysis/control` & `packages/genz/src/analysis/inline`, 43 files)**:
    - Eliminated all `widen*` calls and established two critical golden invariants verified via `smoke_stage1.py`:
        - **Golden Invariant #1**: Never hoist variant-guarded array/slice reads (`control.branch_no[payload]`, `control.selection_first[payload]`, etc.) above their guarding `if`/`match`/`?:` branch (caught cleanly when bisecting an initial `invalid AST fragment publication` panic into `inline/block/{collect,next}.zx`; resolved with guarded `if (kind == StatementKind.Branch)` and file-private `switchCount(control: Control, payload: u64)`).
        - **Golden Invariant #2**: Hoist explicit `const x_u64: u64 = ...` inside the same guarded scope before untyped object literals/spreads/`loop` init fields so field types stay `u64`.
    - Pilot passed `smoke_stage1.py` (`wall=11.33s, max_rss=253MB, bin=11.33MB`).
2. **Expansion Across All Remaining `packages/genz/src` (`703` more files)**:
    - Automated `const` rewriter converted `1,366` standalone `const` initializers across `635` files and pruned `402` unused `std:integer` imports.
    - Three parallel `widen-worker` subagents (`Workspace="inherit"`, killed immediately via `manage_subagents(kill_all)` on completion) converted all remaining `335` expression/index/match/field sites across `195` strictly disjoint files:
        - Bucket A (`packages/genz/src/analysis/uniqueness/`): `73` files / `134` sites -> **`0`**.
        - Bucket B (`packages/genz/src/analysis/{iteration,value,types,loop_copy,state}/`): `60` files / `116` sites -> **`0`** (fixing `Operands` parameter type in `iteration/mutation/execute/prepare.zx:extraSecond`).
        - Bucket C (remaining `packages/genz/src/` dirs): `62` files / `85` sites -> **`0`**.
    - Ran repo-wide `zxc fmt --write`, `zxc lint`, and `git grep` confirming **`ZERO_WIDEN_IN_GENZ`** across all `746` modified files (`1,843` calls eliminated, `572` unused `std:integer` imports pruned).

## 2. Verification

- **`w306-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.60s, max_rss=251MB, bin=11.35MB`** (`infer=4988ms, emit=4272ms, write=287ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Redundant-Widen Census (`collect_widen_report.py --bin w306-stage1`)**:
    - **`WIDEN_CENSUS_TOTAL: spans=0 files=0`** (`pkgs=0, lint=0, core=0, genz=0, compiler=0, cli=0`).
- **6-Manifest Ownership Audit (`w306-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**:
    - `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w306-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `packages/test` **18 suites** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-semantic-lint`, `test-zx-import-paths`, `test-rx-store-paths`, `test-rx-watch`, `test-midend-opt`, `test-loop-string-copy`, `test-ergonomics`, `test-rx-union-switch`, `test-literals-patterns`, `test-collections-find-append`, `test-walk`, `test-map-set` in `ReleaseSmall`, plus `test-arena` in `ReleaseSafe`): **`18/18` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `PROD_ZIG NET=0`, `unref_repo=0f/0e`).
