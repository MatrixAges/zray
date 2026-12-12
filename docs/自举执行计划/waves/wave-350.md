# Wave 350: Clean-Cache 3-Stage Fixpoint `stage0` Promotion (`w350-stage3`) Baking in Full G1 `Seq<T>` Generators + Honest Floor `zray -> bin` Benchmarks + Cache Cleanup

- **Date**: 2026-12-12
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w336-stage3/bin/zxc-bootstrap` (`11.82 MB` / `12,389,328 B`, SHA-256 `bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`w350-stage3`, **`12.19 MB`** / `12,783,312 B`, SHA-256 **`211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`**, clean-cache 3-stage `stage1 == stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: Pure Tier 2 promotion (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, zero source edits under `packages/`) baking in G1a/G1b-1/G1b-2/G1b-3 (`function (...): Seq<T>`, `yield`, `yield ...expr` push-fusion across private, cross-module ZX, and RX mixed projects) and checking `G1 [x]` in `docs/todos_self_hosted.md`.

## 1. Clean-Cache 3-Stage Fixpoint & 6-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w350-stage1` (built from `w336-stage3`): `107.76s real`, `1,050,411,008 B` (`~1,001.8 MiB`) `max_rss`, `12,783,312 B` (`12.19 MB`), SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57` (liveness smoke `11.02s / 264MB / 12.19MB`, `infer 4955ms, emit 4702ms, write 268ms`, `STAGE1_SMOKE=PASS`).
    - `w350-stage2` (built from `w350-stage1`): `107.99s real`, `1,055,277,056 B` (`~1,006.4 MiB`) `max_rss`, `12,783,312 B` (`12.19 MB`), SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`.
    - `w350-stage3` (built from `w350-stage2`): **`109.27s real`**, **`1,056,210,944 B` (`~1,007.3 MiB`) `max_rss`**, `12,783,312 B` (`12.19 MB`), SHA-256 **`211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`** (`STAGE2_EQ_STAGE3=PASS`, exact `stage1 == stage2 == stage3` bit-identical convergence on first pass).
    - Hot no-op `bootstrap-stage` incremental rebuild (`w350-stage3` reusing populated `w350-cache-3`): **`0.44s real / 46,333,952 B` (`~44.2 MiB`) `max_rss`**.
- **6-Manifest Byte Parity (`w350-stage2 == w350-stage3`, `diff -rq -x .zxc-inputs` exit `0`)**:
    - `packages/compiler` `main.json`: `15` entries / `9,417` modules / `4,392` generated (`5,050` `.zig` files, `infer 4935ms, emit 4807ms, write 582ms`, `PARITY_main=PASS`, `0` diffs)
    - `packages/compiler` `execution.json`: `4` entries / `9,757` modules / `3,950` generated (`4,379` `.zig` files, `infer 4653ms, emit 4323ms, write 500ms`, `PARITY_execution=PASS`, `0` diffs)
    - `packages/compiler` `io.json`: `2` entries / `8,801` modules / `139` generated (`266` `.zig` files, `infer 76ms, emit 36ms, write 15ms`, `PARITY_io=PASS`, `0` diffs)
    - `packages/compiler` `host.json`: `2` entries / `4,381` modules / `152` generated (`283` `.zig` files, `infer 104ms, emit 99ms, write 16ms`, `PARITY_host=PASS`, `0` diffs)
    - `packages/cli` `manifest.json`: `150` entries / `1,925` modules / `1,798` generated (`1,949` `.zig` files, `infer 801ms, emit 583ms, write 119ms`, `PARITY_cli=PASS`, `0` diffs)
    - `packages/pkgs` `manifest.json`: `3` entries / `153` modules / `102` generated (`234` `.zig` files, `infer 58ms, emit 28ms, write 13ms`, `PARITY_pkgs=PASS`, `0` diffs)
- **7-Manifest Zero-Unreferenced Proof (`w350-stage3`, `--fail-on-findings` exit `0`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12018/12073`**

## 2. Smoke & End-to-End `zray -> bin` Cold/Hot Benchmarks (`w350-stage3`)

- **3× Cold `smoke_stage1.py` (`w350-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=10.58s, max_rss=264MB, bin=12.19MB` (`infer 4945ms, emit 4728ms, write 287ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=10.56s, max_rss=264MB, bin=12.19MB` (`infer 4957ms, emit 4696ms, write 289ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=10.61s, max_rss=265MB, bin=12.19MB` (`infer 4981ms, emit 4726ms, write 290ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold & Hot Benchmarks**:
    - **Self-hosted clean-cache `zig build bootstrap-stage` (`ReleaseSmall`, `-Dgenerated-partitions=4`, empty caches)**: `107.76–109.27s real` / `1,001.8–1,007.3 MiB` `max_rss` (hot no-op rebuild **`0.44s real / ~44.2 MiB`**).
    - **User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`, freshly built `cli`)**:
        - 3× `B1` cold (warm bundled Zig toolchain, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `.zxc` per run, `--no-cache`): Run 1 **`1.52s real / 324,042,752 B` (`~309.0 MiB`)**, Run 2 **`1.35s real / 326,336,512 B` (`~311.2 MiB`)**, Run 3 **`1.35s real / 326,074,368 B` (`~311.0 MiB`)** (`166,248 B` binary, stdout `42`).
        - Hot cached repeat (`.zxc` & `ZIG_GLOBAL_CACHE_DIR` populated): **`0.00s real / 10,797,056 B` (`~10.3 MiB`) `max_rss`** (stdout `42`).

## 3. Tier 2 Regression Matrix, Artifact Promotion & Final Audits

- **Full Tier 2 Regression Matrix (`-Dstage0=w350-stage3`, `-Dgenerated-partitions=4`)**:
    - `packages/test` **27** clean suites — `test-arena` (`ReleaseSafe`), Batch B (14 suites `ReleaseSmall`: `test-verification` [`8/8 + 31 + 74/74`], `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache` [`5/5`], `test-rx-inference`, `test-rx-text`, `test-rx-union-switch`, `test-literals-patterns`, `test-collections-find-append`, `test-private-functions`, `test-walk`, `test-generators` [`20/20`]) + Batch C (12 suites `ReleaseSmall`: `test-ownership-contracts`, `test-loop-string-copy`, `test-ergonomics`, `test-shortcut-lint`, `test-integer-widening`, `test-map-set`, `test-library-link`, `test-rx-state-app`, `test-contracts`, `test-midend-opt`, `test-rx-cli` [`16 + 9 + 8 + 11 + 1`], `test-xml-expression`): **`27/27` suites passed (`exit 0`, 0 leaks)**.
    - `packages/compiler` (`zig build test-rx test`), `packages/cli` (`zig build test test-stores`, `store_paths_test.ts` `16/16`, `watch_test.ts` `1/1`), `packages/pkgs` (`zig build`), 6-package default `zxc lint --max-lines 2000` (`core`/`lint`/`pkgs`/`cli`/`genz`/`compiler`, `0` errors), and `scripts/test_repo_rules.py` (`26/26 OK`): all **`exit 0`**.
- **Artifact Promotion, Cache Pruning & Final Audits**:
    - Updated `.zig-cache/.cleanup-keep` to retain `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap`, removed `w336-stage3`, `w350-stage{1,2}`, `w350-cache-*`, `w350-gcache-*`, `w350-parity-*`, and `w350-calc`, ran `python3 scripts/clean_build_artifacts.py --apply`, and verified `w350-stage3` SHA-256 `211d9643...` intact.
    - Final audits (`check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json ...` and `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json ...`): **`REPO_RULES=PASS`**, **`AUDIT=PASS`** (`PROD_ZIG +0/-0 NET=0`).
