# Wave 301: `ZXC_REPORT_REDUNDANT_WIDEN` Reporter & Structured `core` / `lint` / `pkgs` `integers.widen*` Cleanup

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Integer widening self-hosted cleanup Part 1 (`docs/zx_integer_widening_plan.md` §5–§6 / `docs/todos_self_hosted.md` line 125; `PROD_ZIG +27/-0 NET=+27` [`MAX_SINGLE=+26 <= 50`], `SEED_NET=+0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Type-Driven Manifest Reporter & 6-Package Baseline Census

1. **`ZXC_REPORT_REDUNDANT_WIDEN` Reporter**:
    - Imported `lint` into `bootstrap_tool` ([packages/compiler/build.zig](../../../packages/compiler/build.zig)) and added `reportRedundantWidens` in [packages/compiler/build/shared_generation.zig](../../../packages/compiler/build/shared_generation.zig) (`+26` net lines). When `ZXC_REPORT_REDUNDANT_WIDEN=<path>` is set, `zxc-bootstrap` invokes `lint.source.collectRedundantWidens` across analyzed `.zx` function tables and dumps exact JSON byte spans `[start, end)`.
2. **6-Manifest Baseline vs Post-Wave Census (`collect_widen_report.py` across `main`, `execution`, `io`, `host`, `cli`, `pkgs`)**:
    - **`pkgs`**: `0` files / `0` spans -> **`0` / `0`**
    - **`lint`**: `1` file / `2` spans -> **`0` / `0`** (`-1` file, `-2` spans)
    - **`core`**: `42` files / `135` spans -> **`0` / `0`** (`-42` files, `-135` spans)
    - **`genz`**: `677` files / `1,401` spans (deferred to Wave 302)
    - **`compiler`**: `558` files / `1,232` spans (deferred to Wave 303)
    - **`cli`**: `23` files / `31` spans (deferred to Wave 304)
    - **Total**: `1,301` files / `2,801` spans -> **`1,258` files / `2,664` spans** (`-43` files, `-137` spans; `0` cascading findings in `pkgs`/`lint`/`core`).

## 2. Pilot & Expansion (`lint`, `pkgs`, `core`)

1. **`lint` + `pkgs` Pilot (`w301-pilot`)**:
    - Structurally unwrapped `2` redundant `integers.widen*` spans in [packages/lint/src/syntax/style/statement.zx](../../../packages/lint/src/syntax/style/statement.zx) and pruned `1` unused `std:integer` import; verified `zxc fmt --check`, `w301-pilot` + `packages/pkgs` build, `smoke_stage1.py` (`10.51s / 254MB / 11.38MB`), and `PILOT_LINT_REMAINING=0`.
2. **`packages/core/src` Expansion**:
    - Structurally unwrapped `135` redundant `integers.widen*` spans across **`42`** `.zx` files in `packages/core/src/` (preserving all width-changing arithmetic calls such as `integers.widen(entry) - 1`), pruned **`12`** unused `std:integer` imports (`13` total across `lint` + `core`), formatted with `zxc fmt --write`, and confirmed `zxc fmt --check` exited `0`.

## 3. Verification

- **`w301-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.15s, max_rss=253MB, bin=11.38MB`** (`infer=5018ms, emit=4259ms, write=287ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Ownership Audit (`w301-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**:
    - `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w301-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`, `install`), `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` **11 suites** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-bytes-index`, `test-u64-map`, `test-types-sharding`, `test-rx-inference`, `test-module-graphs`, `test-verification`, `test-hardware-resources`, and `test-arena` [`ReleaseSafe`]): **`11/11` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `PROD_ZIG NET=+27`, `MAX_SINGLE=+26`, `unref_repo=0f/0e`).
