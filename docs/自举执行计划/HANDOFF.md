# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 227 = P0 Step A Mechanism 1 closure + Mechanism 3 Pilot 3a: enable `zx_iteration_arena` `reset(.retain_capacity)` for pure/non-Store `store_count == 0 && !tasks` loops containing non-escaping heap-bearing `Call` sites [`116` `main` + `94` `execution` modules / `430` reset sites, `bad_ctx = 0`], zero Zig compiler changes, checked off Mechanism 1 [docs/todos_self_hosted.md](../../todos_self_hosted.md#L85-L87); `w227-stage2` **`10.89 MB`** [`11,420,752 B`, `__TEXT 11,208,401 B`], `smoke_stage1.py` **`6.52s / 249 MB`**, `calc` `B1` **`1.30s / 309.7 MiB / 166,248 B`**, `execution.json` cold **`7.60s / 335.9 MiB`**, `main.json` cold **`6.23–6.26s / 252.5–260.9 MiB`**, `sha256(w227-stage2) == sha256(w227-stage3) == 574597d7...`; promoted **`w227-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, **`test-ownership-contracts` `100/100` PASS** + `test-loan-lifetime-prototype` `10/10` + `verify_tier1`/Batch B/CLI TS PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w227-stage2/bin/zxc-bootstrap` (`w227-stage2`, `10.89 MB` / `11,420,752 B`, SHA-256 `574597d7c5f41392db8f778436b04f6a1441e40888d73da2980f67f3ef090442`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])` live verified in Wave 227)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`; destructuring `Role.part`, `concurrent` external & greatest-fixpoint `return_only`, read-only loop fields, `Role.initial` + `IterationEffects`, CSR `out_held`, per-slot `read[callee][slot]` + memo v21, `sites/exclusive.zx` `borrow_uses`, `function/transfer/build.zx` `call_observed` borrow-view transfer, and last-use `.omit([...])` zero-weaken detachment all implemented and verified (`test-ownership-contracts` `100/100`).
        - **`[ ]` Mechanism 3 (Step A Pilot 3 — Per-Iteration `scratch` Arena Auto-Rewind)**:
            - **`[x]` Pilot 3a (Wave 227)**: Pure/non-Store (`store_count == 0 && !tasks`) loop-iteration `zx_iteration_arena` enabled for non-escaping heap-bearing `Call` sites via `placement.rx` / `placement_prefilter.zx` / `placement_candidate.zx` / `safety.zx` / `scratch_scope.zx` (lighting up `116` `main` + `94` `execution` modules / `430` reset sites, `CountingAllocator` <= 32 KiB over 200 iters, 0 leaks).
            - **`[ ]` Pilot 3b (Wave 228 Next)**: Switch single-threaded loop scratch arena from atomic `std.heap.ArenaAllocator.reset(.retain_capacity)` (which leaks old chunks into bump parent arenas when merging multiple nodes, explaining `+9–17 MiB` on `main.json`) to zero-atomic `memory.Arena.rewindRetainingCapacity` (`packages/core/src/memory/arena.zig`) / `initSmall`, and extend loop scratch routing to inline lowered `.map`/`.filter`/`ListOperation.Push` (`zxReserveExclusive`) & string concat/`Template` temporaries.
        - **`[ ]` Step B (Mechanisms 2 & 4)**: Explicit `copy(expr)` syntax -> snapshot cleanup -> hard compile-time error on implicit COW & retire `zx_weaken` + precise conflict diagnostics (`loop` & `<Loop>`).
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 227 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (zero Zig compiler/runtime changes; `zero violations`, `zero serve/zig/worktree leftovers`).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/{functions/body/execute/{placement.rx,ordered_placement.zx},functions/prelude/{safety.zx,scratch.zx},allocator/scratch_scope.zx,uniqueness/order/{placement.zx,placement_candidate.zx,placement_model.zx,placement_prefilter.zx}}` + `packages/test/tests/ownership/returns_test.zig`)**:
    - Opened loop-iteration scratch arena to `store_count == 0 && !tasks` functions for non-escaping `!storageFree` `Call` / `Transform(Map)` inside `ExpressionKind.Iteration`, omitting `zxc_context` and `zx_scratch_arena`.
    - Added 5 live compiled + allocation-counted/soundness tests in `returns_test.zig` covering `.omit([...])` detachment (`203`), 200-iteration O(1) `CountingAllocator` memory reuse (`<= 32 KiB`, `45500` & `90800`, 0 leaks), escaping durable allocation (`3342`), and nested-loop suspension (`12170`).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w227-stage2`)**:
    - `w227-stage2`: `11,420,752 B` (`10.89 MB`), `__TEXT = 11,208,401 B`; `sha256(w227-stage2) == sha256(w227-stage3) == 574597d7c5f41392db8f778436b04f6a1441e40888d73da2980f67f3ef090442`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig: `main` **`116`** `zx_iteration_arena` modules (`236` `.reset(.retain_capacity)` sites, `bad_ctx = 0`); `execution` **`94`** `zx_iteration_arena` modules (`194` `.reset(.retain_capacity)` sites, `bad_ctx = 0`).
    - `smoke_stage1.py`: `w227-stage1` `7.47s / 240 MB / 10.78 MB`; `w227-stage2` **`6.52s / 249 MB / 10.89 MB`**, `verify_tier1` `[2/12]` **`6.96s / 249 MB`** (`STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`6.23–6.26s / 252.5–260.9 MiB`** (`peak 246.2–254.7 MiB`, `infer 1,940–1,959 ms`); `execution.json` **`7.60s / 335.9 MiB`** (`peak 331.5 MiB`, `infer 2,633 ms`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill): **`1.30s / 309.7 MiB`** (`-0.07s / -1.5 MiB` vs `w226`), **`0.64s / 163.4 MiB`** (`166,248 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w227-stage2 -Dgenerated-partitions=4`): `test-ownership-contracts` **`All 100 tests passed.`** + `test-loan-lifetime-prototype` **`10/10` Zig + `6/6` Node** + `verify_tier1.py` `[1/12]`–`[8/12]` + Batch A `826/830` (only historical `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 362+381, `test-filter-traces`, `test-map-traces`) + CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`).

## 3. Next Wave Priority (Wave 228)

1. **P0 Step A Pilot 3b (Zero-Atomic `memory.Arena` `rewindRetainingCapacity` + Inline Loop Collection/String Temporaries)**:
    - Replace `std.heap.ArenaAllocator.reset(.retain_capacity)` on single-threaded non-Store `zx_iteration_arena` with `packages/core/src/memory/arena.zig` (`rewindRetainingCapacity`) so chunk merges never re-allocate/leak into bump parent arenas and inner iterations drop atomic RMW overhead — verify negative cold RSS delta on `main.json` & `execution.json` before routing inline lowered `.map`/`ListOperation.Push` (`zxReserveExclusive`) and `Template`/string-concat temporaries inside `loop` / `<Loop>`.
2. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), remaining consolidated suites in `packages/test/build/consolidate.zig`, CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
