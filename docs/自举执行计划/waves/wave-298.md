# Wave 298: Merged Tier 2 Clean-Cache Fixpoint `stage0` Promotion (`w298-stage3`) + End-to-End `zray -> bin` Benchmarks + Cache Cleanup

- **Date**: 2026-12-11
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`w298-stage3`, **`11.33 MB`** / `11,880,416 B`, SHA-256 **`70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`**, clean-cache `stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: Pure Tier 2 promotion (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, zero source edits under `packages/`) baking in Waves 281–297 (`@/` multi-package rewrite & `rx.TextSource.alias_root`, `std:bytes` `readU16`/`readU*Native`, `G1` `.with`, `F2`/`F3`/`H5` cleanup, `W285` loop-alias soundness & `W289` perf fix, `F1` `Map`/`Set`, `H3` `InternalOverflow`, `H1` Part 1 prefix-convention fallback, and `H4` unreferenced analyzer + `437` dead files & `255` dead exports pruned)

## 1. Clean-Cache 3-Stage Fixpoint & 6-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w298-stage1` (built from `w280-stage3`): `102.21s real`, `1,036,500,992 B` (`~988.5 MiB`) `max_rss`, `11,864,000 B`, SHA-256 `ca6a8ca47fc545467c93de48b889eeddcd600835f240c9ad1678e8151ff27b99` (liveness smoke `10.53s / 253MB / 11.31MB`, `STAGE1_SMOKE=PASS`).
    - `w298-stage2` (built from `w298-stage1`): `101.64s real`, `1,044,119,552 B` (`~995.8 MiB`) `max_rss`, `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`.
    - `w298-stage3` (built from `w298-stage2`): **`102.88s real`**, **`1,037,008,896 B` (`~989.0 MiB`) `max_rss`**, `11,880,416 B`, SHA-256 **`70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`** (`STAGE2_EQ_STAGE3=PASS` bitwise exact convergence).
- **6-Manifest Byte Parity (`w298-stage2 == w298-stage3`, `diff -rq -x .zxc-inputs` exit `0`)**:
    - `packages/compiler` `main.json`: `15` entries / `9,858` modules / `4,258` generated (`PARITY_main=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `execution.json`: `4` entries / `10,192` modules / `3,976` generated (`PARITY_execution=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `io.json`: `2` entries / `9,236` modules / `152` generated (`PARITY_io=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `host.json`: `2` entries / `4,566` modules / `159` generated (`PARITY_host=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/cli` `manifest.json`: `150` entries / `1,926` modules / `1,806` generated (`PARITY_cli=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/pkgs` `manifest.json`: `3` entries / `153` modules / `105` generated (`PARITY_pkgs=PASS`, `0` diffs, `[ownership-audit] total=0`)
- **7-Manifest Zero-Unreferenced Proof (`w298-stage3`, `--fail-on-findings` exit `0`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`**

## 2. Smoke & End-to-End `zray -> bin` Cold/Hot Benchmarks (`w298-stage3`)

- **3× Cold `smoke_stage1.py` (`w298-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=10.09s, max_rss=252MB, bin=11.33MB` (`infer 4996ms, emit 4264ms, write 250ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=10.13s, max_rss=253MB, bin=11.33MB` (`infer 5037ms, emit 4233ms, write 274ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=10.16s, max_rss=253MB, bin=11.33MB` (`infer 5040ms, emit 4267ms, write 268ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold & Hot Benchmarks**:
    - **Self-hosted clean-cache `zig build bootstrap-stage` (`ReleaseSmall`, `-Dgenerated-partitions=4`, empty caches)**: `101.64–102.88s real` / `988.5–995.8 MiB` `max_rss`.
    - **User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`, freshly built `cli`)**:
        - 3× `B1` cold (warm bundled Zig toolchain, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `.zxc` per run, `--no-cache`): Run 1 **`1.42s real / 325,271,552 B` (`~310.2 MiB`)**, Run 2 **`1.41s real / 326,451,200 B` (`~311.3 MiB`)**, Run 3 **`1.42s real / 327,254,016 B` (`~312.1 MiB`)** (`167,264 B` binary, output `42`).
        - Hot cached repeat (`.zxc` & `ZIG_GLOBAL_CACHE_DIR` populated): **`0.00s real / 12,746,752 B` (`~12.2 MiB`) `max_rss`** (output `42`).

## 3. Tier 2 Regression Matrix, Artifact Cleanup & Final Audits

- **Full Tier 2 Regression Matrix (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test` 22 suites (`test-ownership-contracts`, `test-zx-import-paths`, `test-walk`, `test-private-functions`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-ergonomics`, `test-integer-widening`, `test-tagged-union`, `test-rx-attribute-runtime`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app`, `test-module-graphs`, `test-verification`, `test-function-effects`, `test-types-sharding`, `test-bytes-index`, `test-u64-map`, `test-arena` [`ReleaseSafe`]): **`22/22` suites passed (`exit 0`, 0 leaks)**.
    - `packages/compiler` (`zig build test-rx test`), `packages/cli` (`zig build test test-stores install`, `store_paths_test.ts` `16/16`, `watch_test.ts` `1/1`), `packages/pkgs` (`zig build`), `scripts/test_repo_rules.py` (`22/22 OK`): all **`exit 0`**.
- **Artifact Promotion, Cache Pruning & Final Audits**:
    - Updated `.zig-cache/.cleanup-keep` to retain `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap`, removed old `w280`–`w294` / `w298-stage{1,2}` verification outputs, and ran `python3 scripts/clean_build_artifacts.py --apply` (verified `w298-stage3` SHA-256 intact).
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final>` (`AUDIT=PASS`, `unref_repo=0f/0e`).
