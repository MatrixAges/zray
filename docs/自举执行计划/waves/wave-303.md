# Wave 303: Full `packages/compiler/src` Redundant-Widen Zeroing (`558` Files / `1,232` Spans)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Integer widening self-hosted cleanup Part 3 (`packages/compiler/src`; `PROD_ZIG +0/-0 NET=0`, `SEED_NET=+0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Pilot, Full Unwrap & 6-Package Census

1. **`verification` + `library` Pilot (`w303-pilot`)**:
    - Structurally unwrapped `62` redundant `integers.widen*` spans across `28` `.zx` files in `packages/compiler/src/{verification,library}` (`7` unused `std:integer` imports pruned), formatted cleanly, and passed `smoke_stage1.py` (`11.22s / 252MB / 11.31MB`).
2. **Full `packages/compiler/src` Expansion**:
    - Unwrapped **`1,232`** redundant `integers.widen*` spans across **`558`** `.zx` files under `packages/compiler/src` (`verification 57` + `library 5` + `backends 102` + `rx 245` + `zx 823`), pruned **`287`** unused `std:integer` imports while keeping all width-changing arithmetic calls intact, and swapped `3` captured-left additions ([members.zx](../../../packages/compiler/src/zx/modules/compiled/loading/interface/members.zx), [initializers.zx](../../../packages/compiler/src/zx/modules/compiled/loading/interface/initializers.zx), [task_types.zx](../../../packages/compiler/src/rx/analysis/project/signatures/task_types.zx)) for compatibility with the frozen `w298-stage3` bootstrapper.
3. **Post-Wave 6-Manifest Census (`collect_widen_report.py` with `w303-stage1`)**:
    - **`pkgs`**: `0` files / `0` spans (`0`)
    - **`lint`**: `0` files / `0` spans (`0`)
    - **`core`**: `0` files / `0` spans (`0`)
    - **`genz`**: `0` files / `0` spans (`0`)
    - **`compiler`**: `558` files / `1,232` spans -> **`0` files / `0` spans** (`-558` files, `-1,232` spans!)
    - **`cli`**: `23` files / `31` spans (final remaining self-hosted package, queued for Wave 304)
    - **Total**: `581` files / `1,263` spans -> **`23` files / `31` spans**.

## 2. Verification

- **`w303-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.13s, max_rss=252MB, bin=11.33MB`** (`infer=4971ms, emit=4243ms, write=304ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Ownership Audit (`w303-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**:
    - `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w303-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`, `install`), `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` **13 suites** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-rx-inference`, `test-rx-union-switch`, `test-rx-state-app`, `test-module-graphs`, `test-verification`, `test-hardware-resources`, `test-types-sharding`, `test-ergonomics`, `test-zx-import-paths`, and `test-arena` [`ReleaseSafe`]): **`13/13` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `PROD_ZIG NET=0`, `unref_repo=0f/0e`).
