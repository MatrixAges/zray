# Wave 336: Clean-Cache 3-Stage Fixpoint `stage0` Promotion (`w336-stage3`) Baking in Full `"$WalkStep"` Support + End-to-End `zray -> bin` Benchmarks + Cache Cleanup

- **Date**: 2026-12-12
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w334-stage3/bin/zxc-bootstrap` (`11.82 MB` / `12,389,328 B`, SHA-256 `21c8df78d483e9af7de8be71fdbd06c71d65130166f5a37ae96ab29d2fddfc7b`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w336-stage3/bin/zxc-bootstrap` (`w336-stage3`, **`11.82 MB`** / `12,389,328 B`, SHA-256 **`bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`**, clean-cache 3-stage `stage1 == stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: Pure Tier 2 promotion (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, zero source edits under `packages/`) baking in Wave 335's complete structural `"$WalkStep"` handling across artifact extraction, type-table normalization, and `genz` Zig codegen naming (unblocking Wave 337 `B-2` `canonical/scopes` `walk` pilot).

## 1. Clean-Cache 3-Stage Fixpoint & 6-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w336-stage1` (built from `w334-stage3`): `105.25s real`, `1,044,430,848 B` (`~996.0 MiB`) `max_rss`, `12,389,328 B` (`11.82 MB`), SHA-256 `bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912` (liveness smoke `10.22s / 247MB / 11.82MB`, `infer 4734ms, emit 4152ms, write 306ms`, `STAGE1_SMOKE=PASS`).
    - `w336-stage2` (built from `w336-stage1`): `104.52s real`, `1,040,482,304 B` (`~992.3 MiB`) `max_rss`, `12,389,328 B` (`11.82 MB`), SHA-256 `bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`.
    - `w336-stage3` (built from `w336-stage2`): **`105.78s real`**, **`1,052,098,560 B` (`~1003.4 MiB`) `max_rss`**, `12,389,328 B` (`11.82 MB`), SHA-256 **`bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`** (`STAGE2_EQ_STAGE3=PASS`, exact `stage1 == stage2 == stage3` convergence on first pass).
    - Hot no-op `bootstrap-stage` incremental rebuild (`w336-stage3` reusing populated `w336-cache-3`): **`0.41s real / 45,744,128 B` (`~43.6 MiB`) `max_rss`**.
- **6-Manifest Byte Parity (`w336-stage2 == w336-stage3`, `diff -rq -x .zxc-inputs` exit `0`) & Shortcut Census (`w336-stage3`)**:
    - `packages/compiler` `main.json`: `15` entries / `9,340` modules / `4,248` generated (`4,899` `.zig` files, `infer 4737ms, emit 4236ms, write 573ms`, `PARITY_main=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `execution.json`: `4` entries / `9,681` modules / `3,946` generated (`4,375` `.zig` files, `infer 4627ms, emit 4365ms, write 517ms`, `PARITY_execution=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `io.json`: `2` entries / `8,725` modules / `139` generated (`266` `.zig` files, `infer 72ms, emit 37ms, write 15ms`, `PARITY_io=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `host.json`: `2` entries / `4,383` modules / `152` generated (`283` `.zig` files, `infer 101ms, emit 99ms, write 17ms`, `PARITY_host=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/cli` `manifest.json`: `150` entries / `1,925` modules / `1,798` generated (`1,949` `.zig` files, `infer 757ms, emit 600ms, write 127ms`, `PARITY_cli=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/pkgs` `manifest.json`: `3` entries / `153` modules / `102` generated (`234` `.zig` files, `infer 55ms, emit 28ms, write 12ms`, `PARITY_pkgs=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - Semantic shortcut census (`w336-stage3`): `byte_magic=0`, `narrow_append=0`, `linear_search=0`, `OWNERSHIP_AUDIT=0` across all 6 manifests.
- **7-Manifest Zero-Unreferenced Proof (`w336-stage3`, `--fail-on-findings` exit `0`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=11941/11996`**

## 2. Smoke & End-to-End `zray -> bin` Cold/Hot Benchmarks (`w336-stage3`)

- **3× Cold `smoke_stage1.py` (`w336-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=10.83s, max_rss=247MB, bin=11.82MB` (`infer 4730ms, emit 4133ms, write 284ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=9.82s, max_rss=247MB, bin=11.82MB` (`infer 4754ms, emit 4120ms, write 296ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=9.75s, max_rss=247MB, bin=11.82MB` (`infer 4718ms, emit 4127ms, write 277ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold & Hot Benchmarks**:
    - **Self-hosted clean-cache `zig build bootstrap-stage` (`ReleaseSmall`, `-Dgenerated-partitions=4`, empty caches)**: `104.52–105.78s real` / `992.3–1003.4 MiB` `max_rss` (hot no-op rebuild **`0.41s real / ~43.6 MiB`**).
    - **User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`, freshly built `cli`)**:
        - 3× `B1` cold (warm bundled Zig toolchain, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `.zxc` per run, `--no-cache`): Run 1 **`1.39s real / 326,369,280 B` (`~311.3 MiB`)**, Run 2 **`1.39s real / 325,844,992 B` (`~310.8 MiB`)**, Run 3 **`1.40s real / 327,352,320 B` (`~312.2 MiB`)** (`167,272 B` binary, stdout `42`).
        - Hot cached repeat (`.zxc` & `ZIG_GLOBAL_CACHE_DIR` populated): **`0.00s real / 12,812,288 B` (`~12.2 MiB`) `max_rss`** (stdout `42`).

## 3. Tier 2 Regression Matrix, Artifact Cleanup & Final Audits

- **Full Tier 2 Regression Matrix (`-Dstage0=w336-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test` **26** clean suites — Batch B (14 suites: `test-arena` [`ReleaseSafe`], `test-verification` [`8/8 + 31 + 74/74`], `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-inference`, `test-rx-text`, `test-rx-union-switch`, `test-literals-patterns`, `test-collections-find-append`, `test-private-functions`, `test-walk`) + Batch C (12 suites: `test-ownership-contracts`, `test-loop-string-copy`, `test-ergonomics`, `test-shortcut-lint`, `test-integer-widening`, `test-map-set`, `test-library-link`, `test-rx-state-app`, `test-contracts`, `test-midend-opt`, `test-rx-cli` [`16 + 9 + 8 + 11 + 1`], `test-xml-expression`): **`26/26` suites passed (`exit 0`, 0 leaks)**.
    - `packages/compiler` (`zig build test-rx test`), `packages/cli` (`zig build test test-stores`, `packages/test/tests/rx/cli/store_paths_test.ts` `16/16`, `packages/test/tests/rx/cli/watch_test.ts` `1/1`), `packages/pkgs` (`zig build`), 6-package default `zxc lint --max-lines 2000` (`core`/`lint`/`pkgs`/`cli`/`genz`/`compiler`, `0` errors), and `scripts/test_repo_rules.py` (`26/26 OK`): all **`exit 0`**.
- **Artifact Promotion, Cache Pruning & Final Audits**:
    - Updated `.zig-cache/.cleanup-keep` to retain `.zig-cache/verification-tmp/w336-stage3/bin/zxc-bootstrap`, removed old `w334-stage3` / `w336-stage{1,2}` / `w336-cache-*` / `w336-calc` / `w336-census.json` artifacts, and ran `python3 scripts/clean_build_artifacts.py --apply` (freed **`+1.84 GiB`**, `773.32 GiB` free; verified `w336-stage3` SHA-256 `bb262ff4...` intact).
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final>` (`AUDIT=PASS`, `PROD_ZIG +0/-0 NET=0`).
