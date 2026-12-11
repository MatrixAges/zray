# Wave 272: Merged Tier 2 Clean-Cache Fixpoint `stage0` Promotion (`w272-stage3`) + 3x Cold `zray -> bin` Benchmark + W263+ RSS Root-Cause Diagnosis + Cache Cleanup

- **Date**: 2026-12-11
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w259-stage3/bin/zxc-bootstrap` (`10.75 MB`, SHA-256 `e134f1d689d614c8c1d7d58fc7d5fbd322a4b71300837331ce87f414c91508d9`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w272-stage3/bin/zxc-bootstrap` (`w272-stage3`, **`11.22 MB`** / `11,765,504 B`, SHA-256 `df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a`, clean-cache 3-stage `stage1 == stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: Pure Tier 2 promotion, cold `zray -> bin` benchmark, RSS root-cause diagnosis & `.zig-cache` cleanup (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, zero source edits under `packages/`)

## 1. Clean-Cache 3-Stage Fixpoint & 5-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w272-stage1` (built from `w259-stage3`): `101.73s real`, `1,026,916,352 B` (`~979.3 MiB`) `max_rss`, `11,765,504 B`, SHA-256 `df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a` (liveness smoke `10.51s / 295MB / 11.22MB`, `STAGE1_SMOKE=PASS`).
    - `w272-stage2` (built from `w272-stage1`): `101.72s real`, `1,023,131,648 B` (`~975.7 MiB`) `max_rss`, `11,765,504 B`, SHA-256 `df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a`.
    - `w272-stage3` (built from `w272-stage2`): **`102.95s real`**, **`1,022,394,368 B` (`~975.0 MiB`) `max_rss`**, `11,765,504 B`, SHA-256 **`df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a`** (`stage1 == stage2 == stage3` exact convergence on first pass).
- **5-Manifest Byte Parity (`w272-stage2 == w272-stage3`, `diff -qr` exit `0`)**:
    - `packages/compiler` `main.json`: `4,108` entries / `4,175` generated (`PARITY=PASS`, `0` diffs)
    - `packages/compiler` `execution.json`: `3,866` entries / `3,977` generated (`PARITY=PASS`, `0` diffs)
    - `packages/compiler` `host.json`: `164` entries / `159` generated (`PARITY=PASS`, `0` diffs)
    - `packages/compiler` `io.json`: `152` entries / `152` generated (`PARITY=PASS`, `0` diffs)
    - `packages/cli` `main.json`: `4,108` entries / `4,175` generated (`PARITY=PASS`, `0` diffs)
    - `ZX_WEAKEN_COUNT=0` across all generated outputs; `0` ownership conflicts (default-on hard check passed on all 5 manifests).

## 2. Benchmarks & W263+ RSS Root-Cause Diagnosis

- **3x Cold `smoke_stage1.py` (`w272-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=10.23s, max_rss=300MB, bin=11.22MB` (`infer 5041ms, emit 4243ms, write 317ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=10.11s, max_rss=302MB, bin=11.22MB` (`infer 4982ms, emit 4233ms, write 315ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=10.10s, max_rss=297MB, bin=11.22MB` (`infer 4956ms, emit 4268ms, write 275ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Cold & Hot Benchmarks**:
    - **Self-hosted cold `zig build bootstrap-stage` (`stage3`, `ReleaseSmall`, `-Dgenerated-partitions=4`, empty caches)**: **`102.95s real` / `1,022,394,368 B` (`~975.0 MiB`) `max_rss`**.
    - **User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`)**:
        - First run (warm bundled Zig toolchain, fresh empty `ZIG_GLOBAL_CACHE_DIR` & `ZXC_TOOLCHAIN_DIR` override dir, `--no-cache`): **`1.56s real` / `326,959,104 B` (`~311.8 MiB`) `max_rss` / `167,272 B`** (`calc_a(10)=42`).
        - 3x B1 (warm toolchain, wiped clean `ZIG_GLOBAL_CACHE_DIR` per run, `--no-cache`): Run 1 **`1.40s / 312.3 MiB`**, Run 2 **`1.38s / 310.5 MiB`**, Run 3 **`1.38s / 311.1 MiB`** (`167,272 B` binary).
        - Hot cached repeat (`.zxc/build` populated): **`0.01s real` / `12,763,136 B` (`~12.2 MiB`) `max_rss`**.
- **W263+ `main.json` RSS Rise (`241 -> 287–302 MB`) Root-Cause Isolation (`ZXC_PROFILE=1` on identical current `main.json`)**:
    - `w259-stage3` (`10.75 MB`) on current `main.json`: `9.81s real` / `310,476,800 B` (`~296.1 MiB`, `peak memory footprint 304,071,832 B`, `infer 5002ms, emit 4194ms, write 271ms`), peaking at Pass-2 `05c1_settle_done` (`cur_rss=+188MB, max_rss=+296MB`).
    - `w272-stage3` (`11.22 MB`) on identical `main.json`: `9.84s real` / `310,591,488 B` (`~296.2 MiB`, `peak memory footprint 303,678,664 B`, `infer 5003ms, emit 4214ms, write 276ms`), peaking at Pass-2 `05c1_settle_done` (`cur_rss=+190MB, max_rss=+296MB`).
    - `w272-stage3` on `execution.json`: `9.90s real` / `315,392,000 B` (`~300.8 MiB`, `peak memory footprint 310,690,728 B`, `infer 4724ms, emit 4571ms, write 289ms`), peaking at `03d_solver_done` (`max_rss=+300MB`).
    - **Conclusion**: `w259-stage3` and `w272-stage3` show virtually identical wall time (`+0.03s`) and peak RSS (`+0.11 MB`) on the same input manifest — proving **zero per-binary RSS/latency regression** across W260–W271. The `241 -> 287–302 MB` step starting in W263 is wholly attributable to source/graph growth in `main.json` (specifically W263 additions to `packages/lint/src/layout/` compiled inside `main.json`'s `lint_facade` entry pushing Pass-2 `uniqueness` `05c1_settle` across a `~296 MB` worker allocation plateau).

## 3. Tier 2 Regression Matrix, Artifact Cleanup & Final Audits

- **Full Tier 2 Regression Matrix (`-Dstage0=w272-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test` (`test-walk`, `test-private-functions`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-ergonomics`, `test-integer-widening`, `test-ownership-contracts`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app`): **`12/12` suites passed (`exit 0`, 0 leaks)**
    - `packages/compiler` (`zig build test-rx test`): **`exit 0`**
    - `packages/cli` (`zig build test test-stores` & `zig build`): **`exit 0`**
    - `packages/pkgs` (`zig build -Dstage0=w272-stage3 ...`): **`exit 0`** (note: building `pkgs` without `-Dstage0=...` uses the legacy pre-`copy()` Zig seed and fails on `graph/walk.zx` `copy()`; `-Dstage0` with promoted `w272-stage3` succeeds cleanly).
- **Artifact Promotion & Cleanup**:
    - Updated `.zig-cache/.cleanup-keep` to retain `.zig-cache/verification-tmp/w272-stage3/bin/zxc-bootstrap` only, removed temporary `w259`–`w271` / `w272-cache-*` scratch artifacts, and ran `python3 scripts/clean_build_artifacts.py --apply` (**`+4.75 GiB`** freed, `793.31 GiB` free; verified `w272-stage3` SHA-256 intact).
    - Completes all diagnostic/housekeeping items from `docs/behavior_health_diagnosis.md` (`2026-12-10 20:14`) and unlocks Ergonomics Wave C + self-hosted adoption waves.
- **Line & Rule Audits**:
    - `PROD_ZIG +0/-0 NET=0` (`MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`).
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`**.
