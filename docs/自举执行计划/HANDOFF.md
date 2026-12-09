# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 215 = single-ZX ownership detachment on inference `expr/stack/pop_top.zx` + `flow/prepare_step.zx` + `apply_pre.zx` `watch_update: null` + analyzer `blocks/enter.zx` & `scopes/enter.zx` scalar `active_mark`/`facts_mark` params: cut `w215-stage2` `__TEXT` to **`11,327,017 B` (`11.00 MB`, `-21,512 B` vs `w213-stage2`)**, `smoke_stage1.py` `main.json` RSS **`267 -> 253–254 MB`** (`6.19–6.57s`), and full `execution.json` peak RSS **`469.5 -> 426.8 MiB`** [`-42.7 MiB`, `-146.2 MiB` / `-25.5%` vs Wave 213] at **`7.58s`** [`-0.88s` vs Wave 214]; Tier 1 wave keeping promoted `w213-stage2` as default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/14-suite `packages/test` matrix & `calc.zx` PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w213-stage2/bin/zxc-bootstrap` (`w213-stage2`, `11.02 MB` / `11,552,080 B`, SHA-256 `79680bfcc3003e2909bfb92dc3574fa9a7e0bf507a76fca64c3e6408af63641d`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 211 (`genz` uniqueness facade consolidation + `identity.zig`/`row_output.zig` deletion), Wave 212 (`filter_trivial.zx` + `dedup_imports.zx`), Wave 213 (cross-manifest duplicate elimination across `Cache` facade ops & `execution_frontend_facade`), Wave 214 (`splice(0)` `.cap` preservation, loop-driver opaque-call inline guard, ownership empty-list/release-stack decoupling, and 256 KiB scratch arena cap), and Wave 215 (single-ZX ownership detach for `expr/stack` & `flow/walk`, `watch_update` detach, and analyzer `enter` scalar params).

## 2. Wave 215 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +0 -0 NET=+0`, `SEED_NET=+0`, `EFF_RX_ZX=+32`, `new_files=1`, `unref=0`, `micro_wrap=0`, `ptrCast=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (16 files)**:
    - Track 1 (`03d_solver_done` & `main.json` Frame/Walk/Watch Uniqueness):
        - `packages/compiler/src/rx/analysis/inference/expr/stack/pop_top.zx` + `expr/step.rx`: single-ZX consumption of `LoopState`, popping `stack` uniquely via `in.stack.pop()` and detaching `loop.stack: empty` before `eval_node` / `eval_comp`.
        - `packages/compiler/src/rx/analysis/project/constraints/infer/flow/prepare_step.zx` + `mod_step.rx`: single-ZX detach of `flow.walk.frames` before `flow/traversal/run`, forwarding detached `flow` to `flow_effect`.
        - `packages/compiler/src/rx/analysis/inference/solve/apply_pre.zx`: return `watch_update: null` on `outcome` after consuming it in `applyWatch`.
    - Track 2 (Analyzer `Local` Scalarization):
        - `packages/compiler/src/zx/analysis/analyzer/statements/{blocks,scopes}/enter.zx` + 9 caller files (11 call sites): replace 40-array `local: Local` with `active_mark: u64` and `facts_mark: Mark`.
- **Verified Smoke, RSS & End-to-End Benchmarks (`w215-stage2`, vs Wave 214 & `w213-stage2` baselines)**:
    - `w215-stage2` binary: **`11,535,664 B` (`11.00 MB`)**, `__TEXT = 11,327,017 B` (**`-22,056 B`** vs Wave 214, **`-21,512 B`** vs `w213-stage2`).
    - `smoke_stage1.py` (`<= 1200 MB / <= 12s / <= 13 MB`): `w215-stage1` `7.19s / 253 MB`; `w215-stage2` (2x) **`6.57s / 253 MB / 11.00 MB`**, **`6.19s / 254 MB / 11.00 MB`** (`-13 MB` vs `w213`/`w214`, `STAGE1_SMOKE=PASS`).
    - Full `manifests/execution.json` (`ZXC_PROFILE=1` + `/usr/bin/time -l`): **`447,528,960 B` (`426.8 MiB`)** max RSS (**`-42.7 MiB`** vs Wave 214 `469.5 MiB`, **`-146.2 MiB` / `-25.5%`** vs Wave 213 `573 MiB`), **`7.58s real`** (**`-0.88s`** vs Wave 214 `8.46s`); `03d_solver_done max_rss=+426 MB` (`-43 MB`), `03e_compile_done cur_rss=+263 MB max_rss=+426 MB`.
- **User `zxc build calc.zx --mode app --optimize small`** (`packages/cli/zig-out/bin/zxc`):
    - Cold (`--no-cache`, empty toolchain/zig/zxc caches): `4.32s real` / `325,550,080 B` (`310.47 MiB`) max RSS / `77,365,728 B` footprint / `167,280 B` bin, outputs `42`.
    - Cache fill (empty zig/zxc caches): `4.47s real` / `324,698,112 B` (`309.66 MiB`) max RSS / outputs `42`.
    - Warm rebuild to fresh `--out`: `0.71s real` / `176,406,528 B` (`168.23 MiB`) max RSS / `5,767,576 B` footprint / outputs `42`.
- **All Tests PASS** (`-Dstage0=w215-stage2 -Dgenerated-partitions=4`):
    - `packages/compiler` (`zig build test -Doptimize=ReleaseSmall`), `packages/cli` (`zig build` + `zig build test -Doptimize=ReleaseSmall`), `packages/test` `test-arena` (`ReleaseSafe`) + all 13 `-Doptimize=ReleaseSmall` targets (`test-ownership-contracts`, `test-loop-string-copy`, `test-midend-opt`, `test-filter-traces`, `test-map-traces`, `test-tagged-union`, `test-rx-runtime`, `test-expression-bindings`, `test-map-set`, `test-reduce-floating` 381/381, `test-verification` 74+8 & 31 CLI, `test-semantic-cache`, `test-module-generation`).
    - Promoted `stage0` stays `w213-stage2` in `.zig-cache/.cleanup-keep` (Tier 1 fast wave).

## 3. Next Wave Priority (Wave 216)

1. **Remaining `03d_solver_done` `~210 MB` Transient Gap (`213 -> 426 MB`) & End-to-End `zray -> bin` Cold Wall/RSS Cuts (100x Mandate)**:
    - Isolate where the remaining `~200 MB` in `RxExecuteInference` (`constraints/infer/run.rx`) comes from (`init_ports` vs `collect` vs `defaults` vs `solve/run` vs `collect_signatures`) — e.g. `expr/run.rx` & `flow/traversal/run.rx` loop temporaries accumulating in the single un-reset `Solver.run()` arena `temp`, or remaining `.cap = 0` clones (`expr/stack/pop_facts.zx`, `flow/finish_case.zx`, `flow/pop_selection.zx`, `flow/truncate_bindings.zx`, `bind/init_merge.zx`, now safe to verify individually).
    - Also target end-to-end `zray -> bin` cold wall-time & RSS for both `bin/zxc-bootstrap` (`68.7s / 906 MiB`) and user `zxc build calc.zx` (`4.32s / 310 MiB`), and run a Tier 2 clean-cache bitwise fixpoint promotion once end-to-end cold bootstrap metrics show a major jump.
2. **Cohesive Whole-File Self-Hosting (`PROD_ZIG_NET <= -150`, `DEL_FILES >= 2`)**:
    - Standalone self-hosting queue: `SH4-1` (`packages/compiler/src/rx/{schema,steps,root,modules}.zig` once `dsl.schemaWith` replacement is scoped cleanly in its own dedicated wave, kept strictly separate from perf/RSS waves).
