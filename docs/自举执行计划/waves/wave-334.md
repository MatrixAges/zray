# Wave 334: Merged Tier 2 Clean-Cache Fixpoint `stage0` Promotion (`w334-stage3`) + End-to-End `zray -> bin` Benchmarks + Cache Cleanup

- **Date**: 2026-12-12
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w314-stage3/bin/zxc-bootstrap` (`11.39 MB`, SHA-256 `c901f0569928ad7b03fbafc60c656a063c3a134731e386b267fb4133fc9edd35`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w334-stage3/bin/zxc-bootstrap` (`w334-stage3`, **`11.82 MB`** / `12,389,328 B`, SHA-256 **`21c8df78d483e9af7de8be71fdbd06c71d65130166f5a37ae96ab29d2fddfc7b`**, clean-cache 3-stage `stage1 == stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: Pure Tier 2 promotion (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, zero source edits under `packages/`) baking in Waves 315–333 (`rx_union_switch_literals_find_plan` Part C1–C3 + Part D-1/D-2 across `genz`/`backends`/`compiler`/`cli`/`pkgs`/`core`/`lint`, `A-2` single-consumer private helper pilot absorption in `rx/analysis/program/statements/traversal`, and Wave 333 structural merging & deduplication for synthesized `"$WalkStep"` tagged unions).

## 1. Clean-Cache 3-Stage Fixpoint & 6-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w334-stage1` (built from `w314-stage3`): `103.69s real`, `1,038,712,832 B` (`~990.6 MiB`) `max_rss`, `12,389,328 B` (`11.82 MB`), SHA-256 `21c8df78d483e9af7de8be71fdbd06c71d65130166f5a37ae96ab29d2fddfc7b` (liveness smoke `10.23s / 247MB / 11.82MB`, `infer 4760ms, emit 4152ms, write 293ms`, `STAGE1_SMOKE=PASS`).
    - `w334-stage2` (built from `w334-stage1`): `104.13s real`, `1,048,510,464 B` (`~999.9 MiB`) `max_rss`, `12,389,328 B` (`11.82 MB`), SHA-256 `21c8df78d483e9af7de8be71fdbd06c71d65130166f5a37ae96ab29d2fddfc7b`.
    - `w334-stage3` (built from `w334-stage2`): **`105.40s real`**, **`1,042,481,152 B` (`~994.2 MiB`) `max_rss`**, `12,389,328 B` (`11.82 MB`), SHA-256 **`21c8df78d483e9af7de8be71fdbd06c71d65130166f5a37ae96ab29d2fddfc7b`** (`STAGE2_EQ_STAGE3=PASS`, exact `stage1 == stage2 == stage3` convergence on first pass).
    - Hot no-op `bootstrap-stage` incremental rebuild (`w334-stage3` reusing populated `w334-cache-3`): **`0.40s real / 45,760,512 B` (`~43.6 MiB`) `max_rss`**.
- **6-Manifest Byte Parity (`w334-stage2 == w334-stage3`, `diff -rq -x .zxc-inputs` exit `0`) & Shortcut Census (`w334-stage3`)**:
    - `packages/compiler` `main.json`: `15` entries / `9,340` modules / `4,248` generated (`4,900` `.zig` files, `infer 4735ms, emit 4234ms, write 552ms`, `PARITY_main=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `execution.json`: `4` entries / `9,681` modules / `3,946` generated (`4,375` `.zig` files, `infer 4652ms, emit 4370ms, write 499ms`, `PARITY_execution=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `io.json`: `2` entries / `8,725` modules / `139` generated (`266` `.zig` files, `infer 70ms, emit 37ms, write 15ms`, `PARITY_io=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `host.json`: `2` entries / `4,383` modules / `152` generated (`283` `.zig` files, `infer 101ms, emit 98ms, write 17ms`, `PARITY_host=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/cli` `manifest.json`: `150` entries / `1,925` modules / `1,798` generated (`1,949` `.zig` files, `infer 757ms, emit 581ms, write 96ms`, `PARITY_cli=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/pkgs` `manifest.json`: `3` entries / `153` modules / `102` generated (`234` `.zig` files, `infer 55ms, emit 28ms, write 12ms`, `PARITY_pkgs=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - Semantic shortcut census (`w334-stage3`): `byte_magic=0`, `narrow_append=0`, `linear_search=0`, `OWNERSHIP_AUDIT=0` across all 6 manifests.
- **7-Manifest Zero-Unreferenced Proof (`w334-stage3`, `--fail-on-findings` exit `0`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=11941/11996`**

## 2. Smoke & End-to-End `zray -> bin` Cold/Hot Benchmarks (`w334-stage3`)

- **3× Cold `smoke_stage1.py` (`w334-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=10.84s, max_rss=247MB, bin=11.82MB` (`infer 4744ms, emit 4142ms, write 296ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=9.74s, max_rss=249MB, bin=11.82MB` (`infer 4750ms, emit 4120ms, write 280ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=9.74s, max_rss=246MB, bin=11.82MB` (`infer 4734ms, emit 4148ms, write 275ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold & Hot Benchmarks**:
    - **Self-hosted clean-cache `zig build bootstrap-stage` (`ReleaseSmall`, `-Dgenerated-partitions=4`, empty caches)**: `103.69–105.40s real` / `990.6–999.9 MiB` `max_rss` (hot no-op rebuild **`0.40s real / ~43.6 MiB`**).
    - **User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`, freshly built `cli`)**:
        - 3× `B1` cold (warm bundled Zig toolchain, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `.zxc` per run, `--no-cache`): Run 1 **`1.36s real / 326,828,032 B` (`~311.7 MiB`)**, Run 2 **`1.36s real / 326,090,752 B` (`~311.0 MiB`)**, Run 3 **`1.38s real / 325,746,688 B` (`~310.7 MiB`)** (`167,272 B` binary, output `42`).
        - Warm global cache / empty `.zxc`: `0.66s real / 177,045,504 B` (`~168.8 MiB`).
        - Hot cached repeat (`.zxc` & `ZIG_GLOBAL_CACHE_DIR` populated): **`0.01s real / 12,730,368 B` (`~12.1 MiB`) `max_rss`** (output `42`).

## 3. Tier 2 Regression Matrix, Artifact Cleanup & Final Audits

- **Full Tier 2 Regression Matrix (`-Dstage0=w334-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test` **26** clean suites — Batch B (14 suites: `test-arena` [`ReleaseSafe`], `test-verification` [`8/8 + 31 + 74/74`], `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-inference`, `test-rx-text`, `test-rx-union-switch`, `test-literals-patterns`, `test-collections-find-append`, `test-private-functions`, `test-walk`) + Batch C (12 suites: `test-ownership-contracts`, `test-loop-string-copy`, `test-ergonomics`, `test-shortcut-lint`, `test-integer-widening`, `test-map-set`, `test-library-link`, `test-rx-state-app`, `test-contracts`, `test-midend-opt`, `test-rx-cli` [`11 + 16 + 1 + 8`], `test-xml-expression`): **`26/26` suites passed (`exit 0`, 0 leaks)**.
    - `packages/compiler` (`zig build test-rx test`), `packages/cli` (`zig build test test-stores install`, `packages/test/tests/rx/cli/store_paths_test.ts` `16/16`, `packages/test/tests/rx/cli/watch_test.ts` `1/1`), `packages/pkgs` (`zig build`), 6-package default `zxc lint --max-lines 2000` (`core`/`lint`/`pkgs`/`cli`/`genz`/`compiler`, `0` errors), and `scripts/test_repo_rules.py` (`26/26 OK`): all **`exit 0`**.
- **Artifact Promotion, Cache Pruning & Final Audits**:
    - Updated `.zig-cache/.cleanup-keep` to retain `.zig-cache/verification-tmp/w334-stage3/bin/zxc-bootstrap`, removed old `w314-stage3` / `w334-stage{1,2}` / `w334-cache-*` / `w334-calc` / `w334-census.json` artifacts, and ran `python3 scripts/clean_build_artifacts.py --apply` (freed **`+45.25 GiB`**, `776.54 GiB` free; verified `w334-stage3` SHA-256 `21c8df78...` intact).
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final>` (`AUDIT=PASS`, `PROD_ZIG +0/-0 NET=0`).
