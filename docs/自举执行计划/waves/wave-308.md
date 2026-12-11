# Wave 308: Ergonomics Wave D1-a — Zeroing `packages/core/src` & `packages/lint/src` Builtin Shortcut Warnings + E5 Formatting

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Builtin shortcut property & E5 flexible wrapping migration Part 1 (`packages/core/src` + `packages/lint/src` cleared `891 -> 0`; `PROD_ZIG NET=0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Shortcut Migration & Flow-Narrowing Cleanup

1. **Pilot (`packages/core/src`, `257` files)**:
    - Migrated **`123`** `.zx` files in `packages/core/src` (`375 -> 0` `--warn-shortcuts` warnings) to zero-cost builtin properties (`.value`/`.part`, `.isNull`/`.isNotNull`, `.isZero`/`.isNotZero`/`.isPositive`, `.isEmpty`/`.isNotEmpty`, `.orEmpty`/`.orZero`, `.bytes`, `.bits`, `.isEven`).
    - Replaced multi-line ternary in `packages/core/src/error_effects/expression/intrinsic.zx` with `match`, hoisted typed `zero` constants for `.map(... => zero).value` in `packages/core/src/error_effects/functions/initial.zx`, and converted `% 2 == 0` to `.isEven` in `packages/core/src/expression_table/child.zx`.
    - Pilot build & `smoke_stage1.py` passed (`wall=11.14s, max_rss=253MB, bin=11.35MB, STAGE1_SMOKE=PASS`).
2. **Expansion (`packages/lint/src`, `151` files)**:
    - Cleared all **`516 -> 0`** `--warn-shortcuts` warnings across **`91`** modified files (`86` `.zx` rewritten automatically + `5` `.rx` files migrated manually: [entry.rx](../../../packages/lint/src/configuration/entry.rx), [facade.rx](../../../packages/lint/src/facade/facade.rx), [layout.rx](../../../packages/lint/src/rx/layout.rx), [entry.rx](../../../packages/lint/src/source/entry.rx), and [parsed_view.rx](../../../packages/lint/src/syntax/parsed_view.rx)), bringing cumulative `core` + `lint` modifications to **`214`** files, `891 -> 0` shortcut warnings, and `1` pruned `std:` import.
    - Removed redundant `.isNotNull`/`.orEmpty` checks exposed by stricter flow narrowing in `w298-stage3` across [measure.zx](../../../packages/lint/src/layout/measure.zx), [scan.zx](../../../packages/lint/src/layout/scan.zx), [breaks.zx](../../../packages/lint/src/layout/breaks.zx), and [binding.zx](../../../packages/lint/src/syntax/style/binding.zx).
    - Ran `zxc fmt --write` (E5 flexible wrapping) and verified `fmt --check` & `--warn-shortcuts` = `0` shortcut warnings across all `408` `.zx`/`.rx` files in `packages/core/src` and `packages/lint/src`.

## 2. Verification

- **`w308-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - `compiler`, `cli`, and `pkgs` built cleanly; **`wall=10.53s, max_rss=252MB, bin=11.35MB`** (`infer=4995ms, emit=4248ms, write=286ms`, `9,857` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Ownership Audit (`w308-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**: `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w308-stage1 --fail-on-findings`)**: **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12458/12513`**.
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `packages/test` **20 targets** (`test-ergonomics`, `test-shortcut-lint`, `test-integer-widening`, `test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-semantic-lint`, `test-zx-import-paths`, `test-rx-store-paths`, `test-rx-watch`, `test-standard-runtime`, `test-midend-opt`, `test-loop-string-copy`, `test-rx-union-switch`, `test-literals-patterns`, `test-collections-find-append`, `test-walk`, `test-map-set`, `test-tagged-union` in `ReleaseSmall`, plus `test-arena` in `ReleaseSafe`): **`20/20` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `REPO_RULES=PASS` & `AUDIT=PASS` (`PROD_ZIG NET=0`, `MAX_SINGLE=+0`, `unref_repo=0f/0e`).
