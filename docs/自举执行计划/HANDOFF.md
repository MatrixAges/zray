# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 216 = RX expression `fast_path` expansion [`46.3% -> 90.17%` value attrs + compact 1-2 node atom allocs] + direct-push `inference/expr` `Frame[]` stack [deleting `finish_state.zx`/`push_all.zx`] + 5 in-place prefix truncations: cut `w216-stage2` `__TEXT` to **`11,326,721 B` (`11.00 MB`, `-21,808 B` vs `w213-stage2`)**, `smoke_stage1.py` `main.json` RSS **`253–254 -> 240 MB`** (`6.17–6.53s`), and full `execution.json` peak RSS **`426.8 -> 337.8 MiB`** [`-89.0 MiB` / `-20.9%`, **`-235.2 MiB` / `-41.0%`** vs `w213-stage2` `573 MiB`] at **`7.44s`**; `calc.zx` cold **`3.93s / 311.03 MiB`**; Tier 2 verified `stage2 == stage3 == cold_stage3` SHA-256 `8834b2ad...` + 5-manifest `8,579`-file `PARITY_EXACT`; promoted **`w216-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` regression matrix PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w216-stage2/bin/zxc-bootstrap` (`w216-stage2`, `11.00 MB` / `11,535,664 B`, SHA-256 `8834b2ad3efafd5193b9b4c97a32e35206442448cba20fd522c95d305f1a71f9`, Tier 2 bitwise fixpoint & 5-manifest `8,579`-file parity verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 211 (`genz` uniqueness facade consolidation + `identity.zig`/`row_output.zig` deletion), Wave 212 (`filter_trivial.zx` + `dedup_imports.zx`), Wave 213 (cross-manifest duplicate elimination across `Cache` facade ops & `execution_frontend_facade`), Wave 214 (`splice(0)` `.cap` preservation, loop-driver opaque-call inline guard, ownership empty-list/release-stack decoupling, and 256 KiB scratch arena cap), Wave 215 (single-ZX ownership detach for `expr/stack` & `flow/walk`, `watch_update` detach, and analyzer `enter` scalar params), and Wave 216 (RX expression `fast_path` expansion + direct-push `inference/expr` `Frame[]` stack + 5 in-place prefix truncations).

## 2. Wave 216 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +0 -0 NET=+0`, `SEED_NET=+0`, `EFF_RX_ZX=+1139`, `new_files=14`, `unref=0`, `micro_wrap=0`, `ptrCast=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (2 orthogonal tracks, 43 changed/added/deleted files)**:
    - Track 1 (`packages/compiler/src/rx/analysis/expression/fast_path/`): expanded fast-path parser to handle `!` unary chains, decimal numbers, simple ASCII double-quoted strings, comparisons (`==`, `!=`, `<`, `<=`, `>`, `>=`), `??` chains, homogeneous `&&`/`||` chains (`<= 3` terms), `[]`, nested `[...]`/`{ k: v, ...spread }` containers with iterative stack & contiguous `flushExtra`, and compact `[n]`/`[n0, n1]` single-atom slices (raising static `.rx` value attr coverage `46.3% -> 90.17%`).
    - Track 2 (`packages/compiler/src/rx/analysis/inference/expr/` & `constraints/infer/`): added `stack/finish_direct.zx`, migrated 15 `Frame[]` builders (`head/push_post.zx`, `comp/*`, `leaf/*`, `stack/*`) and 6 `.rx` evaluators to push frames directly onto `stack`, removed unused `stack/{finish_state,push_all}.zx`, and replaced 5 `.slice(0, ...)` prefix truncations (`pop_facts.zx`, `finish_case.zx`, `truncate_bindings.zx`, `pop_selection.zx`, `init_merge.zx`) with in-place `.cap`-preserving `splice`/`pop`.
- **Verified Smoke, RSS, Tier 2 Fixpoint & End-to-End Benchmarks (`w216-stage2`)**:
    - `w216-stage2` binary: **`11,535,664 B` (`11.00 MB`)**, `__TEXT = 11,326,721 B` (**`-296 B`** vs Wave 215, **`-21,808 B`** vs `w213-stage2`).
    - `smoke_stage1.py` (`<= 1200 MB / <= 12s / <= 13 MB`): `w216-stage1` `8.05s / 234 MB`; `w216-stage2` (2x) **`6.53s / 240 MB / 11.00 MB`**, **`6.17s / 240 MB / 11.00 MB`** (`-13 to -14 MB` vs `w215`, `STAGE1_SMOKE=PASS`).
    - Full `manifests/execution.json` (`ZXC_PROFILE=1` + `/usr/bin/time -l`): **`354,238,464 B` (`337.8 MiB`)** max RSS (**`-89.0 MiB` / `-20.9%`** vs Wave 215 `426.8 MiB`, **`-235.2 MiB` / `-41.0%`** vs `w213-stage2` `573 MiB`), **`7.44s real`** (`03d_solver_done max_rss=+337 MB cur_rss=+183 MB`; `03e_compile_done max_rss=+337 MB cur_rss=+229 MB` — zero spike).
    - Tier 2 Fixpoint & Full-Cold `N=4`: `sha256(w216-stage2) == sha256(w216-stage3) == sha256(cold_stage3) == 8834b2ad3efafd5193b9b4c97a32e35206442448cba20fd522c95d305f1a71f9`; 5-manifest `8,579`-file byte parity `PARITY_EXACT`; full-empty `--cache-dir` + `ZIG_GLOBAL_CACHE_DIR` `N=4` `bootstrap-stage` **`98.39s real / 900.47 MiB`** (`944,209,920 B`); promoted **`w216-stage2`** to `.zig-cache/.cleanup-keep` line 1.
    - User `zxc build calc.zx --mode app --optimize small`: cold `--no-cache` **`3.93s / 311.03 MiB`** (`167,272 B`, `42`); cache fill **`4.06s / 311.53 MiB`**; warm rebuild **`0.68s / 168.41 MiB`**.
    - Tests PASS (`-Dstage0=w216-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` + `[9/12]` Batch A 7/8 (`826/830`; only historical baseline `test-rx-task-output` 32/36 matching `2620ea2cb`/`w204-stage2`/`w211`) + Batch B (`test-reduce-floating` 381/381, `test-filter-traces`, `test-map-traces` 156+42) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 217)

1. **Strict Annotation-Free Ownership & Lifecycle Model (Top User Priority, see `docs/todos_self_hosted.md` P0 section)**:
    - Enforce **default read-only borrow, explicit `copy(expr)` for duplication, `<Store>` for memory-level sharing, and hard compile-time error on any implicit COW intermediate state** — rolled out in two staged pilots (`Step A -> Step B`), measuring `smoke_stage1.py`, `execution.json`, and cold `zray -> bin` at every slice:
        1. **Step A — Eliminate False Sharing & Iteration Garbage**:
            - Pass read-only non-escaping params/struct fields via `*const` temporary borrow during calls without emitting `zx_weaken` (caller retains `.cap > 0` on return), and auto-emit field-level Move/Detach on `last-use` destructuring / spread / RX `.omit([...])`.
            - Route non-escaping single-iteration temporaries in `loop` / `<Loop>` (arrays, string concats, intermediate collections, and loop-local `copy(...)` temporaries) into a loop-local `scratch` Arena with automatic `rewindRetainingCapacity` at each iteration end.
        2. **Step B — Explicit `copy(expr)` + Hard Compile Error on Implicit COW + Precise Diagnostics**:
            - Introduce explicit `copy(expr)` syntax for non-scalar duplication (scalars remain implicit by-value; memory-level sharing uses `<Store>`).
            - Rewrite the remaining true snapshot sites across the repo to `copy(...)`, then **turn any implicit COW intermediate state into a hard compile-time error** (retiring `zx_weaken` / implicit COW) with exact diagnostics pinpointing the live reference blocking unique consumption across both ZX `loop` and RX `<Loop>`.
2. **End-to-End `zray -> bin` Cold Wall/RSS & Remaining `03d` Transient (`100x` Mandate)**:
    - Audit `w216-stage2`-generated `main` / `execution` Zig outputs (`types.zig`, `types/*.zig`, `part_0..3/*.zig`, remaining `fromSlice` / `zx_weaken` / duplicate ops) to cut downstream Zig/LLVM compile RSS (`900.5 MiB`) & wall time (`~68.7s+`), AND/OR inspect the remaining `~154 MB` transient in `03d_solver_done` (`prepare_request.rx` keeping all ~1,000 module `ExprTree`s simultaneously vs streaming/scoping or `execution` graph allocs).
    - Also track `calc.zx` cold wall/RSS (`3.93s / 311.03 MiB`) bottlenecks.
3. **Cohesive Whole-File Self-Hosting (`PROD_ZIG_NET <= -150`, `DEL_FILES >= 2`)**:
    - Standalone self-hosting queue: `SH4-1` (`packages/compiler/src/rx/{schema,steps,root,modules}.zig` once `dsl.schemaWith` replacement is scoped cleanly in its own dedicated wave, kept strictly separate from perf/RSS waves).
