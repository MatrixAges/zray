# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 212 = end-to-end `zray -> bin` codegen slimming: `filter_trivial.zx` + `type_shards/render/dedup_imports.zx`; `-9.08 MB` generated `.zig` [`main+execution` `99.61 -> 90.53 MB`], `-59,342 const operand_N`, types/`*_abi.zig` `@import` `~95,000 -> 11,476`; Tier 2 clean-cache `stage2 == stage3` bitwise fixpoint verified `5b10ca04...` with 0 diffs across 10,048 files; `SMOKE`: `5.92s–5.95s` warm / `252 MB` / `11.39 MB`; `calc` cold `4.21s / 310.5 MiB / 166,248 B` [`0.60s` fill, `0.00s / 10.4 MiB` warm]; `AUDIT=PASS`, `REPO_RULES=PASS`; keep `w210-stage2` as promoted `stage0` since syntax-level Zig slimming does not reduce LLVM `~70s / ~990 MiB` cold backend cost)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap` (`w210-stage2`, `11.35 MB`, SHA-256 `59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 211 (`genz` uniqueness facade consolidation + `identity.zig`/`row_output.zig` deletion) and Wave 212 (`filter_trivial.zx` + `dedup_imports.zx` cutting `-9.08 MB` generated `.zig` and `~88%` type-shard `@import`s).

## 2. Wave 212 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve --verbose`: **`AUDIT=PASS`** (`PROD_ZIG: +0 -0`, `SEED_NET=+0`, `EFF_RX_ZX=+231`, `unref=0`, `micro_wrap=0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Generated `.zig` Slimming** (`w212-cold-cache-2` vs `c5987121d`):
    - `main`: `45.85 MB -> 42.03 MB` (`-3.82 MB`), `operand_N` `150,335 -> 128,455` (`-21,880`), `fromSlice` `12,756 -> 12,743`.
    - `execution`: `53.76 MB -> 48.50 MB` (`-5.26 MB`), `operand_N` `191,126 -> 153,664` (`-37,462`), `fromSlice` `20,452 -> 20,464`.
    - Combined `main + execution`: **`-9.08 MB`**; `types/` + `*_abi.zig` `@import`s: **`~95,000 -> 11,476`**.
- **Tier 2 Bitwise Fixpoint & Full-Cold `N=4` `zxc-bootstrap`** (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`):
    - `w212-stage2`: `70.85s real` / `989.3 MiB` RSS / `11.39 MB` bin; `w212-stage3`: `70.97s real` / `992.2 MiB` RSS.
    - `sha256(stage2) == sha256(stage3) == 5b10ca04217e3c699b84dedb1d0da05fad7c2b22ff807adef3e3022542bd3276`; **0 diffs** across all 10,048 generated files (`main`/`execution`/`io`/`host`).
- **`smoke_stage1.py --bin w212-stage2`**: `7.02s` (cold AMFI scan), **`5.95s`**, **`5.92s`** / `252 MB` / `11.39 MB` (`STAGE1_SMOKE=PASS`).
- **User `zxc build calc.zx --out calc.bin --mode app --optimize small`**:
    - Cold (`--no-cache`, empty caches): `4.21s` / `310.5 MiB` / **`166,248 B`** (`-1,056 B` vs W210), outputs `42`.
    - Cache fill: **`0.60s` / `163.1 MiB`**; Warm no-change: **`0.00s` / `10.4 MiB`**.
- **All Tests PASS** (`-Dstage0=w212-stage2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`):
    - `packages/compiler` (`zig build test`), `packages/pkgs` (`zig build`), `packages/cli` (`zig build` + `zig build test`), `test-arena`, `test-verification`, `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-runtime`, `test-library-link`, `test-reduce-floating` (362/362), `test-filter-traces`, `test-map-traces`, `test-loop-string-copy`, `test-ownership-contracts`, `test-midend-opt`, `test-module-generation`, `test-map-set`, `store_paths_test.ts` (16/16), `watch_test.ts` (1/1).

## 3. Next Wave Priority

1. **Cohesive Whole-File Self-Hosting (`PROD_ZIG_NET <= -150`, `DEL_FILES >= 2`)**:
    - Standalone cohesive targets with substantial absorbable Zig (per repo-wide saturation audit): `packages/compiler/src/rx/{schema,steps,root,modules}.zig` (`SH4-1`, `git rm rx/schema.zig` `-264L` + DSL validation consolidation & `gateway.zig`/`store.zig` decoupling).
2. **True LLVM IR / `__TEXT` 100x Cold `zray -> bin` Targets**:
    - Empirical finding from Wave 212: Zig syntax-level reductions (`-9.08 MB`, `-90%` `@import`s) do not materially reduce LLVM backend cold time/RSS (`~70s / ~990 MiB`), whereas extending `zxConvert` (`33,200+` remaining `fromSlice`s) or eliminating the `1,075` shared `zxc_module_*` files compiled in BOTH `main` and `execution` directly cuts LLVM machine code & compile units.
    - **Hard Discipline**: Always compare `smoke_stage1.py` against `w210-stage2` (`252–253 MB / 6.0s / 11.35 MB`) and keep cold `N=4` `zxc-bootstrap` `<= 68s / <= 981 MiB` before promoting any new `stage0`.
