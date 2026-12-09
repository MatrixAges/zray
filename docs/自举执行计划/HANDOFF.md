# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 213 = cross-manifest duplicate elimination: moved 6 `Cache` ops from `execution_compiler_facade` into `compiler_facade` + moved `execution_frontend_facade` into `entries.main`, cutting `execution` function files `4,977 -> 3,833` [`-1,144`], total generated files `10,048 -> 9,735` [`-313`], `__TEXT -341,621 B` [`11.35 -> 11.02 MB`], and full-cold `N=4` `zxc-bootstrap` peak RSS **`981.5 -> 898.3–906.3 MiB`** [`-75.2 to -83.2 MiB`] at `68.68s–68.77s`; Tier 2 clean-cache `stage2 == stage3` bitwise fixpoint verified `79680bfc...`; promoted `w213-stage2` to default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w213-stage2/bin/zxc-bootstrap` (`w213-stage2`, `11.02 MB` / `11,552,080 B`, SHA-256 `79680bfcc3003e2909bfb92dc3574fa9a7e0bf507a76fca64c3e6408af63641d`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 211 (`genz` uniqueness facade consolidation + `identity.zig`/`row_output.zig` deletion), Wave 212 (`filter_trivial.zx` + `dedup_imports.zx`), and Wave 213 (cross-manifest duplicate elimination across `Cache` facade ops & `execution_frontend_facade`).

## 2. Wave 213 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG: +7 -8 NET=-1`, `SEED_NET=+0`, `EFF_RX_ZX=+37`, `unref=0`, `micro_wrap=0`, `DELETED_RX(1)`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Pilot 1 Lesson (Reverted cleanly)**: Moving all of `execution_compiler_facade` into `main` cut `__TEXT -481.5 KB` (`10.88 MB`) but pulled in 151 heavy `Hardware`/`VerifySymbolicProgram` modules, spiking `smoke_stage1.py` `max_rss` to `486 MB` (`1.93x > 1.5x`). Immediately aborted & split cleanly into Pilot A + Pilot B:
    - **Pilot A** (`w213-pilotA-stage1`): moved 6 `Cache` ops into `compiler_facade` (`model.zx`, `operation.zx`, `request.zx`, `group.zx`, `dispatch_{cache,library,inputs}.rx`) & deleted 14 dead files under `execution_facade/` -> `11.11 MB` (`__TEXT -251 KB`), `253 MB` RSS / `5.92s` wall.
    - **Pilot B** (`w213-pilotB-stage1`): also moved `execution_frontend_facade` into `entries.main` -> `11.00 MB` (`__TEXT -364 KB`), `266–267 MB` RSS / `6.25s` wall, `execution` function files `4,977 -> 3,833` (`-1,144`).
- **Tier 2 Bitwise Fixpoint & Full-Cold `N=4` `zxc-bootstrap`** (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`):
    - `w213-stage2`: **`68.68s real`** (`202.39s user`) / **`906.3 MiB`** RSS (`-75.2 MiB` vs `w210-stage2` `981.5 MiB`) / **`11.02 MB`** bin (`__TEXT 11,348,529 B`, `-341.6 KB`).
    - `w213-stage3`: **`68.77s real`** (`202.62s user`) / **`898.3 MiB`** RSS (`-83.2 MiB` vs `w210-stage2`).
    - `sha256(w213-stage2) == sha256(w213-stage3) == 79680bfcc3003e2909bfb92dc3574fa9a7e0bf507a76fca64c3e6408af63641d`; **0 diffs** across all 9,735 generated files (`main` 4,703, `execution` 4,462, `io` 279, `host` 291).
- **`smoke_stage1.py --bin w213-stage2` (3x)**: `6.24s / 266 MB`, `6.22s / 267 MB`, `6.27s / 266 MB` (`11.02 MB`, `STAGE1_SMOKE=PASS`).
- **User `zxc build calc.zx --mode app --optimize small`** (`packages/cli/zig-out/bin/zxc`):
    - Cold (`--no-cache`, empty caches): `4.30s` / `311.95 MiB` (`327,106,560 B`) / `167,312 B` bin, outputs `42`.
    - Cache fill (`--out calc-fill.bin`): `3.97s` / `243.23 MiB`; Warm rebuild to fresh output (`--out calc-warm.bin`): `0.69s` / `168.73 MiB`.
- **All Tests PASS** (`-Dstage0=w213-stage2 -Dgenerated-partitions=4`):
    - `packages/compiler` (`zig build test`), `packages/pkgs` (`zig build`), `packages/cli` (`zig build` + `zig build test`), `test-arena` (`ReleaseSafe`), `test-verification`, `test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-runtime`, `test-library-link`, `test-reduce-floating`, `test-filter-traces`, `test-map-traces`, `test-loop-string-copy`, `test-ownership-contracts`, `test-midend-opt`, `test-module-generation`, `test-map-set`, `test-rx-store-paths`, `test-rx-watch`.

## 3. Next Wave Priority (Wave 214)

1. **`execution.json` `585 MB` Transient RSS Spike & End-to-End `zray -> bin` Cold Wall/RSS Cut (100x Mandate)**:
    - Prior `ZXC_PROFILE=1` profiling on `execution.json` showed live `cur_rss` is only `224–274 MB`, yet transient RSS spikes to **`498 MB` (`03d_solver_done`, `+271 MB` in `constraints.zig`)** and **`585 MB` (`03e_compile_done`, `+311 MB` in `mixed/ahead.zig` & `mixed.zig`)** (e.g. `state.scratch.reset(.retain_capacity)` instead of `.{ .retain_with_limit = 256 << 10 }`, and `ahead.arenas` running 96 concurrent modules).
    - Also target remaining end-to-end `zray -> bin` LLVM IR / `__TEXT` cuts (e.g. extending `zxConvert` to eliminate remaining `fromSlice` sites, and cutting dead/redundant generated helpers across `main`/`execution`).
    - Measure BOTH `bin/zxc-bootstrap` (`N=4` full-cold) AND user `zxc build calc.zx` (cold/fill/warm) before promoting any `stage0`.
2. **Cohesive Whole-File Self-Hosting (`PROD_ZIG_NET <= -150`, `DEL_FILES >= 2`)**:
    - Standalone self-hosting queue: `SH4-1` (`packages/compiler/src/rx/{schema,steps,root,modules}.zig` once `dsl.schemaWith` replacement is scoped cleanly in its own dedicated wave, never mixed with perf/RSS waves).
