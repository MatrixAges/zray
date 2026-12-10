# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 229 = P0 Step A Mechanism 3 Pilot 3c: route non-escaping loop `ExpressionKind.Template` and dynamic non-static `ExpressionKind.List` literals to `ZxArena` [`zx_iteration_allocator`] with `owned: $in.source.scratch == null` [`.cap = 0`] soundness guard preventing durable `allocator.free()` on scratch slices; `w229-stage2` **`10.91 MB`** [`11,437,168 B`, `__TEXT 11,236,602 B`], `sha256(w229-stage2) == sha256(w229-stage3) == d5086a88...`; `smoke_stage1.py` **`6.41s / 245 MB`**, cold `main.json` **`6.56s / 296.6 MiB`** [`117` files, `238` rewinds], cold `execution.json` **`7.77s / 334.45 MiB`**, `calc.zx` empty-cache **`4.61s / 309.5 MiB`** / `B1` **`1.50s / 310.6 MiB`** / warm **`0.00s / 9.9 MiB`** [`166,296 B`, `'42'`]; promoted **`w229-stage2`** as line 1 default `stage0`; `test-ownership-contracts` **`105/105` PASS** [+4 Template/List `CountingAllocator <= 16 KiB` & borrow-guard tests], `test-loan-lifetime-prototype` PASS, `compiler` `test-rx` & `test` PASS, `AUDIT=PASS` [`PROD_ZIG NET=0`], `REPO_RULES=PASS`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w229-stage2/bin/zxc-bootstrap` (`w229-stage2`, `10.91 MB` / `11,437,168 B`, SHA-256 `d5086a88bf0a001dec095ec548b99e1fbcff90a37bcfebe198b3fafc6d56b202`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])` live verified in Wave 227)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`; destructuring `Role.part`, `concurrent` external & greatest-fixpoint `return_only`, read-only loop fields, `Role.initial` + `IterationEffects`, CSR `out_held`, per-slot `read[callee][slot]` + memo v21, `sites/exclusive.zx` `borrow_uses`, `function/transfer/build.zx` `call_observed` borrow-view transfer, and last-use `.omit([...])` zero-weaken detachment all implemented and verified (`test-ownership-contracts` `100/100`).
        - **`[ ]` Mechanism 3 (Step A Pilot 3 — Per-Iteration `scratch` Arena Auto-Rewind)**:
            - **`[x]` Pilot 3a (Wave 227)**: Pure/non-Store (`store_count == 0 && !tasks`) loop-iteration `zx_iteration_arena` enabled for non-escaping heap-bearing `Call` sites via `placement.rx` / `placement_prefilter.zx` / `placement_candidate.zx` / `safety.zx` / `scratch_scope.zx` (lighting up `116` `main` + `94` `execution` modules / `430` reset sites, `CountingAllocator` <= 32 KiB over 200 iters, 0 leaks).
            - **`[x]` Pilot 3b (Wave 228)**: Replaced `std.heap.ArenaAllocator.reset(.retain_capacity)` with structured `genz`-emitted single-threaded zero-atomic `ZxArena` (`rewindRetainingCapacity`, `min_chunk = 512 B`) in `zxc_abi`, fixed `driver.zig` `ReleaseSafe` self-alias `@memcpy`, proved zero bump-parent chunk leakage via `CountingAllocator` (`101/101`), and split `arena_runtime/` into `<= 240`-line modules (`zxc lint` 0 errors).
            - **`[x]` Pilot 3c (Wave 229)**: Routed non-escaping loop `ExpressionKind.Template` (`concat` / `allocPrint`) and non-static `ExpressionKind.List` literals (`duplicate`) to `zx_iteration_allocator` (`CountingAllocator <= 16 KiB` over 200/1000 iters, `105/105`), with `owned: $in.source.scratch == null` (`.cap = 0`) guard so mutating callees never `free()` scratch slices on durable `allocator`.
            - **`[ ]` Pilot 3d / Step B (Wave 230 Next)**: Route remaining non-escaping `ListOperation` / collection temporaries inside `loop` / `<Loop>` to complete Mechanism 3 (`[x]`), then begin Step B (`copy(expr)` syntax -> snapshot cleanup -> hard error on implicit COW & retire `zx_weaken`).
        - **`[ ]` Step B (Mechanisms 2 & 4)**: Explicit `copy(expr)` syntax -> snapshot cleanup -> hard compile-time error on implicit COW & retire `zx_weaken` + precise conflict diagnostics (`loop` & `<Loop>`).
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 229 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +1 -1 NET=+0`, `EFF_RX_ZX: +40`, `SEED_NET=+0`, `unref=0`, `micro_wrap=0`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `diff_check=ok`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/{uniqueness/order/{placement_prefilter,placement_candidate}.zx,tasks/parallel/execute/run.rx,expressions/aggregate/execute/{sequence_source.zx,sequence_template_input.zx,sequence_list.rx},templates/{model,concat,float,format}.zx,aggregate/list/{model.zx,build.rx,duplicate.zx}}` + `packages/genz/src/zx/expressions/evaluate.zig` + `packages/test/tests/ownership/returns_test.zig`)**:
    - Extended loop scratch placement & codegen threading to non-escaping non-literal `ExpressionKind.Template` (`std.mem.concat` & `std.fmt.allocPrint`) and non-static `ExpressionKind.List` literals (`dupe`), setting `owned: $in.source.scratch == null` (`.cap = 0`) in `sequence_list.rx` so mutating callees never `free()` scratch slices on durable `allocator`.
    - Added 4 compiled + `CountingAllocator` contract tests (`2290` / `<= 16 KiB`, `1006000` / `<= 16 KiB`, `60400` mutating-callee `.cap = 0` safety, `3349` escaping-vs-scratch split).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w229-stage2`)**:
    - `w229-stage2`: `11,437,168 B` (`10.91 MB`), `__TEXT = 11,236,602 B`; `sha256(w229-stage2) == sha256(w229-stage3) == d5086a88bf0a001dec095ec548b99e1fbcff90a37bcfebe198b3fafc6d56b202`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig: `main` **`117`** `zx_iteration_arena` modules (`+1`, `238` `.rewindRetainingCapacity()` `+2`); `execution` **`94`** modules (`194` rewinds).
    - `smoke_stage1.py` (`main.json`): `w229-stage1` `6.81s / 253 MB / 10.91 MB`; `w229-stage2` **`6.41s / 245 MB / 10.91 MB`** (`infer 1885ms, emit 3751ms, write 225ms`, `STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs (`--partitions 4`, empty `fn_cache`): `main.json` **`6.56s real / 296.6 MiB`** (`infer 1861ms, emit 3899ms, write 543ms`); `execution.json` **`7.77s real / 334.45 MiB`** (`infer 2463ms, emit 4498ms, write 552ms`).
    - `calc.zx` (`--mode app --optimize small`, 2-file `calc.zx` + `helper.zx`, `166,296 B`, `'42'`): empty `ZXC_CACHE_DIR` `--no-cache` **`4.61s / 309.5 MiB`**; `B1` `--no-cache` **`1.50s / 310.6 MiB`**; warm fill **`0.67s / 237.0 MiB`**; warm reuse **`0.00s / 9.9 MiB`**.
    - Tests PASS (`-Dstage0=w229-stage2 -Dgenerated-partitions=4`): `test-ownership-contracts` (`ReleaseSafe`) **`All 105 tests passed.`** + `test-loan-lifetime-prototype` PASS (`6/6` Node, `416710` comparisons) + `packages/compiler` `test-rx` & `test` PASS.

## 3. Next Wave Priority (Wave 230)

1. **P0 Step A Pilot 3d (Non-Escaping `ListOperation` / Collection Temporaries inside Loops -> Close Mechanism 3) -> Then Step B (`copy(expr)`)**:
    - Investigate & route remaining safe non-escaping `ListOperation` (`Push` / `Concat` / slice/update temporaries inside `loop` / `<Loop>`, ensuring `zxReserveExclusive` scratch allocator safety) to complete Mechanism 3 (`[x]`), then begin **Step B**: explicit `copy(expr)` syntax -> clean up remaining real snapshot copies -> hard compile-time error on implicit COW & retire `zx_weaken`.
2. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), remaining consolidated suites in `packages/test/build/consolidate.zig`, CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
