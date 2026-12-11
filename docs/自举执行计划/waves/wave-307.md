# Wave 307: Final `compiler`/`test`/`replay` Widen Zeroing & Physical Deletion of `std:integer.widen*` (`docs/zx_integer_widening_plan.md` 100% `[x]`)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Integer widening self-hosted closure Part 7 (`compiler` + `test` + final `.rx` callers cleared to `0` + physical deletion of `widen`/`widenShort`/`widenByte`/`widenSigned` from `packages/std`; `PROD_ZIG -16` in `packages/std/src/integer.zig` only, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Final Elimination & Physical Retirement

1. **Pilot (`packages/compiler/src/{rx,backends,verification}`)**:
    - Cleared `394` auto `const` sites across `206` files (`143` unused imports pruned) + `61` expression sites across `44` files (`widen-worker`, killed via `manage_subagents(kill)`).
    - Pilot build & `smoke_stage1.py` passed (`wall=11.19s, max_rss=253MB, bin=11.35MB`).
2. **Expansion (`packages/compiler/src/zx`, `packages/test`, & `genz/.../replay/shortcut/scan`)**:
    - Auto-rewrote `457` `const` sites across `247` files (`162` imports pruned) + 3 parallel disjoint `widen-worker` subagents (`zx/ir/`, `zx/ownership/`, `zx/{analysis,modules}/`, killed via `manage_subagents(kill_all)`) cleared `232` expression sites across `102` files -> total `packages/compiler/src`: **`518` files modified, `1,139` calls eliminated, `424` unused `std:integer` imports pruned**.
    - Converted remaining `packages/test` fixtures (`core/u64_map`, `language/types/tagged_union`, `ownership/lifetimes` — `7` `.zx` files -> `0`).
    - Eliminated the final 3 `.rx` XML callers in `packages/genz/src/analysis/uniqueness/replay/shortcut/scan/`: updated `Resume.row` / `Compare.row` to `u32` (`model.zx`), removed redundant `integers.narrow(in.row)` in `consume_plan.zx`, removed `<Call fn="integer.widen" />` in `initialize.rx` & `next.rx`, replaced `compare.rx` with `compare.zx` (`consume.rx` sole caller), and deleted orphaned `scan/integer.zx` (`export { widen } from "std:integer"`).
    - Cumulative Waves 301–307 cleared `2,801` redundant + `3,166` non-redundant integer `widen*` calls (`5,967` calls across `pkgs`, `lint`, `core`, `cli`, `genz`, `compiler`, and `test`) and pruned `1,500+` unused `std:integer` imports.
3. **Physical Deletion from `packages/std` & Test Alignment**:
    - Physically deleted `widen`, `widenShort`, `widenByte`, and `widenSigned` from [packages/std/interfaces/integer.d.zx](../../../packages/std/interfaces/integer.d.zx), [packages/std/src/integer.zig](../../../packages/std/src/integer.zig), and [packages/std/README.md](../../../packages/std/README.md) (keeping `std:float.widen` and `integers.narrow*` untouched).
    - Replaced obsolete `redundant-widen` std-import positive/negative cases in [packages/test/tests/ergonomics/integer_widening_test.zig](../../../packages/test/tests/ergonomics/integer_widening_test.zig) with regression coverage verifying all 4 retired `std:integer` widening functions are rejected.
4. **Checklist Completion**: Ticked `[x]` on [docs/todos_self_hosted.md](../../todos_self_hosted.md#L120-L125) lines 120 & 125 and [docs/zx_integer_widening_plan.md](../../zx_integer_widening_plan.md) §9 (`100% [x]` complete).

## 2. Verification

- **`w307-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - `compiler`, `cli`, and `pkgs` rebuilt cleanly with `std:integer.{widen,widenShort,widenByte,widenSigned}` deleted; **`wall=10.50s, max_rss=252MB, bin=11.35MB`** (`infer=4983ms, emit=4247ms, write=277ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Redundant-Widen Census (`collect_widen_report.py --bin w307-stage1`)**: **`WIDEN_CENSUS_TOTAL: spans=0 files=0`**.
- **6-Manifest Ownership Audit (`w307-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**: `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w307-stage1 --fail-on-findings`)**: **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12458/12513`**.
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`): **`exit 0`**.
    - `packages/test` **19 targets** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-semantic-lint`, `test-zx-import-paths`, `test-rx-store-paths`, `test-rx-watch`, `test-standard-runtime`, `test-midend-opt`, `test-ergonomics`, `test-rx-union-switch`, `test-literals-patterns`, `test-collections-find-append`, `test-walk`, `test-map-set`, `test-tagged-union` in `ReleaseSmall`, plus `test-arena` in `ReleaseSafe`): **`19/19` passed (`exit 0`; note: `test-standard-fs` has a pre-existing unrelated Zig 0.17.1 `standard_abi.typ_61 !=` error in `metadata_test.zig:21`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `REPO_RULES=PASS` & `AUDIT=PASS` (`PROD_ZIG -16`, `MAX_SINGLE=+0`, `unref_repo=0f/0e`).
