# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 214 = ownership uniqueness in-place `splice(0)` `.cap` preservation + loop-driver opaque-call inline guard + empty-list/release-stack decoupling + 256 KiB scratch arena cap: cut isolated `hw_expr` RSS **`353.8 -> 126.1 MiB`** [`2.8x`, `-227.7 MiB`], full `execution.json` RSS **`573 -> 469.5 MiB`** [`-103.5 MiB` / `-18%`, completely eliminating the `03e` spike above `03d`], `apply.zx` `zxRenew` `6 -> 0`, `bind.zx` `zxRenew` `2 -> 0`, and `splice(0)` `.cap`-preserving `main` modules `2 -> 6`; Tier 1 wave keeping promoted `w213-stage2` as default `stage0`; `smoke_stage1.py` `6.57–6.66s / 267 MB / 11.02 MB`, `AUDIT=PASS`, `REPO_RULES=PASS`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w213-stage2/bin/zxc-bootstrap` (`w213-stage2`, `11.02 MB` / `11,552,080 B`, SHA-256 `79680bfcc3003e2909bfb92dc3574fa9a7e0bf507a76fca64c3e6408af63641d`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 211 (`genz` uniqueness facade consolidation + `identity.zig`/`row_output.zig` deletion), Wave 212 (`filter_trivial.zx` + `dedup_imports.zx`), Wave 213 (cross-manifest duplicate elimination across `Cache` facade ops & `execution_frontend_facade`), and Wave 214 (`splice(0)` `.cap` preservation, loop-driver opaque-call inline guard, ownership empty-list/release-stack decoupling, and 256 KiB scratch arena cap).

## 2. Wave 214 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +2 -2 NET=+0`, `SEED_NET=+0`, `EFF_RX_ZX=+51`, `unref=0`, `micro_wrap=0`, `ptrCast=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (7 files)**:
    - Track 1 (Uniqueness & In-Place Capacity Preservation): `packages/genz/src/analysis/collections/splice/removed.zx` (preserve `.cap` on `removed_only && in_place && selected && begin == 0`), `packages/genz/src/analysis/inline/plan.zx` (`items.cost = items.limit + 1` when `items.has_loop && items.calls_opaque`), `packages/compiler/src/zx/ownership/runtime/{initialize.zx,execute.zx,execute/statements.zx}` (distinct empty lists & empty stack literal on `WorkAction.Release` / `Action.ReleaseAllLoans`).
    - Track 2 (Scratch Arena Cap): `packages/compiler/src/rx/analysis/project/mixed/{ahead.zig,../mixed.zig}` (`reset(.{ .retain_with_limit = 256 << 10 })`).
- **Codegen, Smoke & RSS Reductions (`w214-stage1` / `w214-stage2`, vs `w213-stage2` baseline)**:
    - Clean-cache `main.json` codegen (`w214-stage1`): `snapshots/drop.zx` (`zxc_module_32875695f0f4ad75.zig`) preserves `.cap`; `splice(0)` `.cap`-preserving `main.json` modules `2 -> 6`; `apply.zx` `zxRenew` `6 -> 0`; `bind.zx` `zxRenew` `2 -> 0`.
    - `w214-stage2` binary: `__TEXT = 11,349,073 B` (`11.02 MB`, `+544 B` vs `w213-stage2` `11,348,529 B`).
    - `smoke_stage1.py` (`<= 1200 MB / <= 12s / <= 13 MB`): `w214-stage1` `7.51s / 270 MB` (cold AMFI), `6.15s / 267 MB`; `w214-stage2` (post-Track 2 2x) `6.57s / 267 MB`, `6.66s / 267 MB`, `11.02 MB`, `STAGE1_SMOKE=PASS`.
    - Synthetic `Case D` (`30 else if`): 3 arrs + 3 scalars **`61.2 -> 35.3 MiB`** (`03e max_rss`: `+61 -> +25 MB`); 0 arrs **`47.5 -> 38.8 MiB`** (`03e max_rss`: `+47 -> +24 MB`).
    - Isolated `hw_expr` (`backends/hardware/construction/lower/expr.zx`): **`353.8 MiB (+337 MB 03e) -> 126.1 MiB (+126 MB 03e)`** (**`-227.7 MiB` / `2.8x` RSS reduction**, `0.65s`).
    - Full `manifests/execution.json` (`ZXC_PROFILE=1`): **`573 MiB (600.9 MB) -> 469.5 MiB`** (**`-103.5 MiB` / `-18%`**, `8.46s`); `03e_compile_done` no longer spikes above `03d_solver_done` (`03d max_rss=+469 MB`, `03e cur_rss=+264 MB / max_rss=+469 MB`).
- **User `zxc build calc.zx --mode app --optimize small`** (`packages/cli/zig-out/bin/zxc`):
    - Cold (`--no-cache`, empty caches): `4.53s real` / `311.36 MiB` (`326,483,968 B`) max RSS / `167,280 B` bin, outputs `42`.
    - Cache fill: `0.69s real` / `168.69 MiB` (`176,881,664 B`) max RSS; Warm rebuild to fresh `--out`: `0.70s real` / `168.31 MiB` (`176,488,448 B`) max RSS.
- **All Tests PASS** (`-Dstage0=w214-stage2 -Dgenerated-partitions=4`):
    - `packages/compiler` (`zig build test -Doptimize=ReleaseSmall`), `packages/cli` (`zig build` + `zig build test -Doptimize=ReleaseSmall`), `packages/test` `test-arena` (`ReleaseSafe`) + all 13 `-Doptimize=ReleaseSmall` targets (`test-ownership-contracts`, `test-loop-string-copy`, `test-midend-opt`, `test-filter-traces`, `test-map-traces`, `test-tagged-union`, `test-rx-runtime`, `test-expression-bindings`, `test-map-set`, `test-reduce-floating` 362/362, `test-verification` 74 Node + 31 CLI, `test-semantic-cache`, `test-module-generation`).
    - Promoted `stage0` stays `w213-stage2` in `.zig-cache/.cleanup-keep` (Tier 1 fast wave).

## 3. Next Wave Priority (Wave 215)

1. **`execution.json` `03d_solver_done` (`+254 MB` Transient RSS Spike: `215 -> 469 MB` in `461 ms`) & Analyzer `Local` Weakening**:
    - Now the sole peak-RSS ceiling of `execution.json` (`cur_rss` drops right back from `469 -> 217 MB` after `03d_solver_done`, and `03e` stays `<= 264 MB`). Lives inside `packages/compiler/src/rx/analysis/project/constraints.zig` -> `RxExecuteInference` (`packages/compiler/src/rx/analysis/inference/solve/`). Eliminating it drops `execution.json` from `469.5 MiB` toward `~270 MiB`.
    - Also inspect analyzer `statements/blocks/enter.zx` + `statements/scopes/enter.zx` where passing the entire 40-array `Local` struct to read 2 scalars (`active.length` and `factsMark(refinement.facts)`) triggers 40-field `zx_weaken` at every `if`/`else if`/`switch`/`initial`.
2. **End-to-End `zray -> bin` Cold Wall-Time & RSS Cuts (100x Mandate) + Tier 2 Promotion Gate**:
    - Cut end-to-end `zray -> bin` cold wall-time & RSS for both `bin/zxc-bootstrap` (`68.7s / 906 MiB` baseline) and user `zxc build calc.zx` (`4.53s / 311 MiB`).
    - Run Tier 2 milestone clean-cache fixpoint promotion once end-to-end bootstrap cold metrics jump significantly (e.g., after crushing `03d_solver_done`).
3. **Cohesive Whole-File Self-Hosting (`PROD_ZIG_NET <= -150`, `DEL_FILES >= 2`)**:
    - Standalone self-hosting queue: `SH4-1` (`packages/compiler/src/rx/{schema,steps,root,modules}.zig` once `dsl.schemaWith` replacement is scoped cleanly in its own dedicated wave, kept strictly separate from perf/RSS waves).
