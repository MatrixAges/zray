# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 211 = `genz` uniqueness facade consolidation & `identity.zig`/`row_output.zig` retirement (`SH2-D`/`SH2-A`): `UniquenessBodyVisit` + `UniquenessVisitReuse` unified, 12 `genz_analysis_facade` Ops & 12 `.rx` modules retired, direct `generated_genz_exports` calls with per-body `256 KiB` scratch arena reset resolving `430 MB -> 251–252 MB` RSS; `PROD_ZIG_NET=-175`, `DEL_FILES=2`, `MAX_SINGLE=+40`, `SMOKE`: `5.99s–6.39s / 251–252 MB / 11.35 MB STAGE1_SMOKE=PASS`; empirical ~30,000L thin-host-floor update `--min-zig-cut=150`; `AUDIT=PASS POW=PASS`, `REPO_RULES=PASS`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap` (`w210-stage2`, `11.35 MB`, SHA-256 `59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 211 `SH2-D`/`SH2-A` consolidation (`identity.zig` -113L & `row_output.zig` -56L physically `git rm`d, `driver.zig` -26L, `node/columns.zig` -36L, 12 `genz_analysis_facade` Ops & 12 `.rx` retired) + empirical ~30,000L thin-host-floor audit confirming 97%+ pure logic self-hosted in `cli`/`genz`/`zx/{modules,frontend,analysis}`/`backends/zig`/`rx/analysis/project/{mixed,history,constraints,source_graph}`.

## 2. Wave 211 Summary & Verified Metrics

- `audit_wave.py --base HEAD --wave-gate --check-serve --verbose`: **`AUDIT=PASS POW=PASS`** (`PROD_ZIG: +582 -757 NET=-175`, `DEL_FILES=2` `identity.zig` & `row_output.zig`, `MAX_SINGLE=+40` `basis.zig`, `SEED_NET=+0`, `EFF_RX_ZX=+201`, `unref=0`, `micro_wrap=0`, `DELETED_RX=12`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `smoke_stage1.py --bin w211-trackb-stage1` (vs `w210-stage2` `5.99s–6.02s / 252–253 MB / 11.35 MB`):
    - **`5.99s / 252 MB`**, **`6.00s / 252 MB`**, **`6.39s / 251 MB`**, **`bin=11.35 MB`** (`STAGE1_SMOKE=PASS`).
- Verified Tier 1 suites (`-Dstage0=w211-trackb-stage1 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`):
    - `packages/compiler` (`zig build test` PASS), `packages/pkgs` (`zig build` PASS), `packages/cli` (`zig build` + `zig build test` PASS);
    - `test-arena` (50.7s PASS), `test-verification` (PASS), `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache` (13/13 Zig + 5/5 persistent CLI), `test-persistent-cache`, `test-rx-runtime`, `test-library-link`, `test-reduce-floating` (362/362), `test-filter-traces`, `test-map-traces`, `test-loop-string-copy`, `test-ownership-contracts`, `test-midend-opt`, `test-module-generation`, `test-map-set`, `store_paths_test.ts` (16/16), `watch_test.ts` (1/1): ALL PASS. (Pre-existing `test-rx-task-output` and `test-function-analysis-runtime` cross-checked as identical baseline failures.)

## 3. Next Wave Priority

1. **End-to-End `zray -> bin` `100x` Cold Wall-Time & RSS Optimization (`docs/perf_rss_100x_diagnosis.md`)**:
    - Eliminate remaining codegen/compile bloat with **strict 1-slice pilot verification (`smoke_stage1.py` against `252 MB` baseline)** before widening:
        - Dual `original/` + `part_0..3/` mirror elimination (`66.75 MB` duplicate Zig emitted for `zxc_comptime` -> single-source partitioning or zero-duplication comptime view), AND/OR
        - Eliminating the remaining unused `pub fn call` wrapper emission (`36.3 MB` Zig / `> 2 MB` `__text`), AND/OR
        - `execution_genz_facade`'s `LowerEntryDeclarations` (`json_decode` duplicate `__text`).
2. **Cohesive Whole-File Self-Hosting (`PROD_ZIG_NET <= -150`, `DEL_FILES >= 2`)**:
    - Standalone cohesive targets with real absorbable Zig: `packages/compiler/src/rx/{schema,steps,root,modules}.zig` (`SH4-1` schema unification, `git rm rx/schema.zig` `-264L` + validation trim, decoupling `gateway.zig`/`store.zig` if paired cleanly) or `packages/dsl/src/` once tests decouple.
    - **Hard Discipline**: Always compare `smoke_stage1.py` against `w210-stage2` (`252–253 MB / 6.0s / 11.35 MB`) and abort/redesign immediately on any `RSS > 1.5x` (`> 378 MB`) or `wall > +3s` regression.
