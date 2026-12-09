# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 217 = P0 Step A Pilot 1: Read-only non-escaping function call temporary borrow without `zx_weaken` + complete `writes.zx` soundness tracking: cut `main+execution` `call_arg` `zx_weaken` calls by **-49.8%** [`1,564 -> 785`], total `zx_weaken` calls `2,410 -> 1,633`, defs `1,887 -> 1,285`, inline `.cap = 0` `9,936 -> 7,428`, generated Zig **`-711.8 KB` / `-22,355` lines**, `w217-stage2` binary **`10.94 MB` (`11,470,000 B`, `-65.7 KB`)**, `__TEXT 11,265,385 B` (`-61.3 KB`), `smoke_stage1.py` **`6.20–6.57s / 232 MB / 10.94 MB`** [`-8 MB` RSS], `execution.json` `7.48s / 338.3 MiB`; `sha256(w217-stage2) == sha256(w217-stage3) == 92706ae2...`; promoted **`w217-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + new soundness regression tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w217-stage2/bin/zxc-bootstrap` (`w217-stage2`, `10.94 MB` / `11,470,000 B`, SHA-256 `92706ae22fcdc9f689ff64b3f8f657e9d633df5f0039fccddd1a4f43c71af246`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (`mechanism 1, item 1`)**: Pure read-only non-escaping call parameters (`return_only[callee] && !held[callee][slot] && !written[callee][slot]`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (Wave 217; soundness hardened across `Push`/`Concat`/all `Splice`/`Transform.{Sort,Map,Filter}`).
        - **`[ ]` Remaining P0 Steps**: Step A Pilot 2 (`last-use` automatic field-level Move/Detach for destructuring / spread / RX `.omit([...])`) -> Step A Pilot 3 (loop / `<Loop>` per-iteration non-escaping `scratch` Arena `rewindRetainingCapacity`) -> Step B (`copy(expr)` + snapshot cleanup + hard compile-time error on implicit COW & retire `zx_weaken`).
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 217 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +1 -0 NET=+1` in `visits.zig`, `SEED_NET=+0`, `EFF_RX_ZX=+56`, `DEL_FILES=1` [`prefix.zx`], `unref=0`, `micro_wrap=0`, `ptrCast=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (single atomic Step A sub-capability pilot, 8 compiler files + `returns_test.zig`)**:
    - `packages/genz/src/analysis/uniqueness/flow/body/writes.zx` (marked `Push`, `Concat`, all `Splice`, and `Transform.{Sort,Map,Filter}` as written; `git rm`d unused `prefix.zx`).
    - `packages/genz/src/analysis/uniqueness/function/levels/model.zx` & `packages/genz/src/zx/uniqueness/program/visits.zig` (wired `return_only: bool[]` into `Body`).
    - `packages/genz/src/analysis/uniqueness/function/transfer/{selected,build}.zx` & `plan/{model.zx,visit.rx,finish.rx}` (selected all `Call` nodes regardless of scalar output and set `transfers` for non-held non-written slots of pure `return_only` callees).
    - `packages/test/tests/ownership/returns_test.zig` (3 new codegen + `zig test` runtime tests verifying zero `zx_weaken_`/`.cap = 0` on read-only calls, sibling field isolation, and zero buffer corruption on callee `map`/`filter`/`splice`/`push`/`concat`).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w217-stage2`)**:
    - `w217-stage2` binary: **`11,470,000 B` (`10.94 MB`)**, `__TEXT = 11,265,385 B` (`-61,336 B` vs `w216-stage2`).
    - `zx_weaken` reduction (excluding `original/`): `main` defs `1,283 -> 888`, calls `1,578 -> 1,054` (`call_arg 1,014 -> 488`, `-51.9%`), inline `.cap = 0` `7,196 -> 5,163`; `execution` defs `604 -> 397`, calls `832 -> 579` (`call_arg 550 -> 297`, `-46.0%`), inline `.cap = 0` `2,740 -> 2,265`; total generated Zig `-711,829 B` / `-22,355` lines.
    - `smoke_stage1.py` (`<= 1200 MB / <= 12s / <= 13 MB`): `w217-stage1` `6.69s / 235 MB / 11.00 MB`; `w217-stage2` (2x + `verify_tier1`) **`6.20–6.57s / 232–236 MB / 10.94 MB`** (`-8 MB` RSS vs `w216`, `STAGE1_SMOKE=PASS`).
    - Full `manifests/execution.json` (`ZXC_PROFILE=1` + `/usr/bin/time -l`): **`338.3 MiB`** (`354,746,368 B`) / **`7.48s real`**.
    - Fixpoint: `sha256(w217-stage2) == sha256(w217-stage3) == 92706ae22fcdc9f689ff64b3f8f657e9d633df5f0039fccddd1a4f43c71af246`; promoted **`w217-stage2`** to `.zig-cache/.cleanup-keep` line 1.
    - User `zxc build calc.zx --mode app --optimize small`: warm-toolchain / empty `ZIG_GLOBAL_CACHE_DIR` (`B1`) **`1.38s / 312.14 MiB`** (`167,272 B`, `42`), cache fill `0.69s / 169.3 MiB`, warm rebuild `0.00s / 11.8 MiB`.
    - Tests PASS (`-Dstage0=w217-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` + `[9/12]` Batch A 7/8 (`826/830`; only historical baseline `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating`, `test-filter-traces`, `test-map-traces`) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 218)

1. **P0 Step A Pilot 2 (`docs/todos_self_hosted.md` line 87): `last-use` Automatic Field-Level Move / Detach**:
    - Investigate the remaining **`2,410 -> 1,633` `zx_weaken` calls** (especially the remaining `785 call_arg`, `309 loop_init_state`, and `343 return` + `7,428` inline `.cap = 0` sites!) across `main` + `execution` in `w217-stage2`.
    - Pinpoint and pilot automatic field-level Move / Detach on `last-use` destructuring, object spread (`{ ...state, ... }`), and RX `.omit([...])` (currently major culprits behind remaining `zx_weaken` and loop/return `.cap = 0` bloat and manual single-ZX detach glue).
    - Keep the pilot atomic (single sub-capability), measure `smoke_stage1.py`, `execution.json`, `zx_weaken`/`.cap=0` counts, and end-to-end `zray -> bin` cold wall/RSS + full regression before expanding.
2. **Subsequent P0 Queue (after Step A Pilot 2)**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite real snapshot sites -> upgrade implicit COW intermediate states to hard compile errors with precise live-reference diagnostics & retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly separate from high-risk lifecycle waves)**:
    - `100x` cold build: `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` trivial wrappers across `main+execution`), `packages/cli/src/cli/toolchain.zig` Zig std unpack (`~1.37s`), and `execution` `03d` `prepare_request.rx` transient `~154 MB` RSS.
    - Standalone Zig-deletion self-hosting: `SH4-1`, `SH-0`, etc. (deferred until P0 lifecycle waves settle cleanly or in dedicated isolated waves).
