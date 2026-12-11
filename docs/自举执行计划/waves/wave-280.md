# Wave 280: Merged Tier 2 Clean-Cache Fixpoint `stage0` Promotion (`w280-stage3`) + Cold/Hot `zray -> bin` Benchmarks + Cache Cleanup

- **Date**: 2026-12-11
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w272-stage3/bin/zxc-bootstrap` (`11.22 MB`, SHA-256 `df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`w280-stage3`, **`11.27 MB`** / `11,814,752 B`, SHA-256 **`6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`**, clean-cache 3-stage `stage1 == stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: Pure Tier 2 promotion (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, zero source edits under `packages/`) baking in Wave 276 (`StringBytes`), Wave 278 (`@/` multi-package package-root imports + `resolveFile` arena fix), and Wave 279 (`<= 250 MB` `uniqueness.prebuild` topological site reduction + `s4_flat` `loop_capture` peeling)

## 1. Clean-Cache 3-Stage Fixpoint & 6-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w280-stage1` (built from `w272-stage3`): `101.76s real`, `1,029,734,400 B` (`~982.0 MiB`) `max_rss`, `11,814,752 B`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a` (liveness smoke `10.50s / 250MB / 11.27MB`, `STAGE1_SMOKE=PASS`).
    - `w280-stage2` (built from `w280-stage1`): `101.04s real`, `1,029,652,480 B` (`~981.9 MiB`) `max_rss`, `11,814,752 B`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`.
    - `w280-stage3` (built from `w280-stage2`): **`102.51s real`**, **`1,033,109,504 B` (`~985.2 MiB`) `max_rss`**, `11,814,752 B`, SHA-256 **`6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`** (`stage1 == stage2 == stage3` exact convergence on first pass).
- **6-Manifest Byte Parity (`w280-stage2 == w280-stage3`, `diff -rq -x .zxc-inputs` exit `0`)**:
    - `packages/compiler` `main.json`: `15` entries / `10,156` modules / `4,242` generated (`PARITY_main=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `execution.json`: `4` entries / `10,491` modules / `3,979` generated (`PARITY_execution=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `io.json`: `2` entries / `9,535` modules / `152` generated (`PARITY_io=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `host.json`: `2` entries / `4,704` modules / `159` generated (`PARITY_host=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/cli` `manifest.json`: `150` entries / `1,948` modules / `1,808` generated (`PARITY_cli=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/pkgs` `manifest.json`: `3` entries / `163` modules / `105` generated (`PARITY_pkgs=PASS`, `0` diffs, `[ownership-audit] total=0`)

## 2. Smoke & End-to-End `zray -> bin` Cold/Hot Benchmarks (`w280-stage3`)

- **3x Cold `smoke_stage1.py` (`w280-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=10.10s, max_rss=250MB, bin=11.27MB` (`infer 5041ms, emit 4198ms, write 266ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=10.10s, max_rss=249MB, bin=11.27MB` (`infer 5020ms, emit 4187ms, write 256ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=10.10s, max_rss=250MB, bin=11.27MB` (`infer 5016ms, emit 4214ms, write 288ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold & Hot Benchmarks**:
    - **Self-hosted clean-cache `zig build bootstrap-stage` (`ReleaseSmall`, `-Dgenerated-partitions=4`, empty caches)**: `101.04–102.51s real` / `981.9–985.2 MiB` `max_rss`.
    - **User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`, freshly built `cli`)**:
        - 3x `B1` cold (warm bundled Zig toolchain, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `.zxc` per run, `--no-cache`): Run 1 **`1.35s real / 311.7 MiB`**, Run 2 **`1.34s real / 310.8 MiB`**, Run 3 **`1.33s real / 310.4 MiB`** (`166,248 B` binary, output `42`).
        - Hot cached repeat (`.zxc` & `ZIG_GLOBAL_CACHE_DIR` populated): **`0.00s real / 10,633,216 B` (`~10.1 MiB`) `max_rss`**.

## 3. Tier 2 Regression Matrix, Artifact Cleanup & Final Audits

- **Full Tier 2 Regression Matrix (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test` 18 suites (`test-ownership-contracts`, `test-zx-import-paths`, `test-walk`, `test-private-functions`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-ergonomics`, `test-integer-widening`, `test-tagged-union`, `test-rx-attribute-runtime`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app`, `test-module-graphs`, `test-verification`, `test-arena` [`ReleaseSafe`]): **`18/18` suites passed (`exit 0`, 0 leaks)**
    - `packages/compiler` (`zig build test-rx test`), `packages/cli` (`zig build test test-stores`, `store_paths_test.ts` `16/16`, `watch_test.ts` `1/1`), `packages/pkgs` (`zig build`): all **`exit 0`**.
- **Artifact Promotion, Todo Update & Audits**:
    - Updated `.zig-cache/.cleanup-keep` to retain `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` only, removed temporary `w272`–`w279` / `w280-cache-*` / `w280-stage{1,2}` / `.abi.zig` artifacts, and ran `python3 scripts/clean_build_artifacts.py --apply` (verified `w280-stage3` SHA-256 intact).
    - Checked `[x]` on multi-package `@/` compiler support in `docs/todos_self_hosted.md` (`genz -> compiler -> cli -> lint` rewrite now unblocked).
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`).
