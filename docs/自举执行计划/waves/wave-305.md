# Wave 305: Eliminate All Non-Redundant `std:integer.widen*` Calls in `pkgs`, `lint`, `core`, and `cli`

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Integer widening self-hosted cleanup Part 5 (non-redundant `std:integer.{widen,widenShort,widenByte,widenSigned}` elimination in 4 packages; `87` `.zx` files, `166` calls -> `0`, `70` unused `std:integer` imports pruned; `PROD_ZIG +0/-0 NET=0`, `SEED_NET=0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Per-Package Pilot & Expansion Summary

1. **Pilot (`packages/pkgs/src` & `packages/lint/src`)**:
    - **`packages/pkgs/src`**: `3` files / `3` calls -> **`0`** (`version/parse/component.zx` typed `const`, `lock/{dependency,identity}/claim.zx` hoisted `const entry_index: u64 = entry` before `entry_index - 1`).
    - **`packages/lint/src`**: `8` files / `23` calls -> **`0`** (including multi-line `const edge = integers.widen(...)` in `syntax/{boundaries,shape_edges,style/branch}.zx`).
    - Pilot build (`compiler` `w305-stage1`, `cli`, `pkgs` with `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`) + `smoke_stage1.py` passed (`wall=10.53s max_rss=252MB bin=11.33MB`).
2. **Expansion (`packages/core/src` & `packages/cli/src`)**:
    - **`packages/core/src`**: `37` files / `76` calls -> **`0`** (typed `const x: u64 = ...` initializers + hoisted `u64` operands/match annotations in `bytes/index/{borrowed/{probe,probe_slice},slot}.zx`, `error_effects/block.zx`, `expression_table/decode/u64.zx`, `hash/base36/{from_bytes,from_hex}.zx`).
    - **`packages/cli/src`**: `39` files / `64` calls -> **`0`** (typed `const` initializers + explicit `u64` bindings/annotations preserving arithmetic width and template decimal formatting in `coordinate.zx`, `total.zx`, `lru/manifest.zx`, `quote_header.zx`, `path/root.zx`, `windows/code_point.zx`, `tar/checksum.zx`, `decode/node_at.zx`, `json/{integer/{fraction,whole},uint}.zx`).
    - Pruned **`70`** unused `import ... from "std:integer"` imports across the `87` modified files, formatted all modified files with `zxc fmt --write`, and confirmed `zxc lint` exited `0` and independent `git grep` reports **`ZERO_WIDEN_IN_4_PKGS`**.

## 2. Verification

- **`w305-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.51s, max_rss=251MB, bin=11.33MB`** (`infer=4967ms, emit=4240ms, write=308ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Redundant-Widen Census (`collect_widen_report.py --bin w305-stage1`)**:
    - **`WIDEN_CENSUS_TOTAL: spans=0 files=0`** (`pkgs=0, lint=0, core=0, genz=0, compiler=0, cli=0`).
- **6-Manifest Ownership Audit (`w305-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**:
    - `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w305-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `packages/test` **16 suites** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-semantic-lint`, `test-zx-import-paths`, `test-rx-store-paths`, `test-rx-watch`, `test-package-manifest`, `test-package-archive`, `test-package-lock-graphs`, `test-package-lock-parsing`, `test-json-integer`, `test-app-protocol` in `ReleaseSmall`, plus `test-arena` in `ReleaseSafe`): **`16/16` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `PROD_ZIG NET=0`, `unref_repo=0f/0e`).
