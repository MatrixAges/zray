# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 231 = P0 Step B Pilot 2 / Mechanism 4: full compile-time ownership-conflict diagnostics across straight-line/branch/mutating-callee/ZX `loop`/RX `<Loop>`, `genz` `analyzeOwnershipConflicts` + `formatConflict`, CLI `--check-ownership` & `.rx` support; `w231-stage2` **`10.94 MB`** [`11,469,968 B`, `__TEXT 11,258,706 B`], `sha256(w231-stage2) == sha256(w231-stage3) == b4f09b61...`; `smoke_stage1.py` **`6.59s / 245 MB`**, cold `main.json` **`6.60s / 298.8 MiB`**, cold `execution.json` **`7.70s / 344.4 MiB`**, `calc.zx` empty-cache **`4.00s / 311.6 MiB`** / `B1` **`1.34s / 309.7 MiB`** / warm reuse **`0.61s / 163.2 MiB`** [`166,248 B`, `'42'`]; promoted **`w231-stage2`** as line 1 default `stage0`; `test-ownership-contracts` **`117/117` PASS** [+7 straight-line/callee/ZX `loop`/RX `<Loop>` conflict tests], `test-loan-lifetime-prototype` PASS, `test-map-set` **`10/10`**, `test-loop-string-copy` **`4/4`**, `compiler` `test-rx` **`380/380`** & `test` **`39/39`** PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w231-stage2/bin/zxc-bootstrap` (`w231-stage2`, `10.94 MB` / `11,469,968 B`, SHA-256 `b4f09b611a0f094c92addac0ddd933223bd0c3a16f2878e749a68cd3b69ae181`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])` live verified in Wave 227)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`; destructuring `Role.part`, `concurrent` external & greatest-fixpoint `return_only`, read-only loop fields, `Role.initial` + `IterationEffects`, CSR `out_held`, per-slot `read[callee][slot]` + memo v21, `sites/exclusive.zx` `borrow_uses`, `function/transfer/build.zx` `call_observed` borrow-view transfer, and last-use `.omit([...])` zero-weaken detachment all implemented and verified (`test-ownership-contracts` `100/100`).
        - **`[ ]` Mechanism 3 (Step A Pilot 3 — Per-Iteration `scratch` Arena Auto-Rewind)**:
            - **`[x]` Pilot 3a (Wave 227)**: Pure/non-Store (`store_count == 0 && !tasks`) loop-iteration `zx_iteration_arena` enabled for non-escaping heap-bearing `Call` sites (`116` `main` + `94` `execution` modules / `430` reset sites, `CountingAllocator <= 32 KiB`).
            - **`[x]` Pilot 3b (Wave 228)**: Replaced `std.heap.ArenaAllocator.reset(.retain_capacity)` with structured `genz`-emitted single-threaded zero-atomic `ZxArena` (`rewindRetainingCapacity`, `min_chunk = 512 B`) in `zxc_abi`, fixed `driver.zig` `ReleaseSafe` self-alias `@memcpy`, proved zero chunk leakage (`101/101`), split `arena_runtime/` into `<= 240`-line modules (`zxc lint` 0 errors).
            - **`[x]` Pilot 3c (Wave 229)**: Routed non-escaping loop `ExpressionKind.Template` (`concat` / `allocPrint`) and non-static `ExpressionKind.List` literals (`duplicate`) to `zx_iteration_allocator` (`CountingAllocator <= 16 KiB`, `105/105`), with `.cap = 0` guard.
            - **`[ ]` Pilot 3d (remaining Mechanism 3 completion)**: Route remaining non-escaping `ListOperation` / collection temporaries inside `loop` / `<Loop>` to `zx_iteration_allocator` to complete Mechanism 3 (`[x]`).
        - **`[ ]` Step B (Mechanisms 2 & 4)**:
            - **`[x]` Pilot 1 (Wave 230, Mechanism 2 part 1)**: Context-sensitive explicit `copy(expr)` syntax, `UnaryOperator.Copy` IR, `@unionInit`, structured `genz` `zxCopy` family, `Knowledge.Unique`/`Use.Read`, and loop non-escaping `zx_iteration_allocator` (`writable = false`) routing (`110/110` ownership tests + fixpoint `f10f5f22...` PASS).
            - **`[x]` Pilot 2 (Wave 231, Mechanism 4 diagnostic infrastructure)**: Compile-time `ownership-conflict` diagnostics across straight-line/branch/mutating-callee/ZX `loop`/RX `<Loop>`, `genz` `analyzeOwnershipConflicts` + `formatConflict`, and CLI `zxc check --check-ownership` + `.rx` support (`117/117` ownership tests + fixpoint `b4f09b61...` PASS).
            - **`[ ]` Pilot 3 (Next — Mechanism 2 completion & compiler hard-error enforcement)**: Audit & migrate real implicit-COW snapshot sites across the repo (`main`: `344` `zx_weaken` calls across `158` files; `execution`: `359` `zx_weaken` calls across `124` files) to explicit `copy(...)` (eliminating false sharing & pinning snapshots), then upgrade implicit COW intermediate states to a compiler hard error and retire `zx_weaken` / implicit COW paths.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 231 Summary & Verified Metrics

- **Scope**:
    - `packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx`: Exclusive `UnaryOperator.Copy` transfer qualification.
    - `packages/genz/src/analysis/loop_copy/`: Modularized pure-ZX conflict detector (`model.zx`, `is_transferred.zx`, `seed_frames.zx`, `expr_mask.zx`, `control_bindings.zx`, `local_bindings.zx`, `aliases_related.zx`, `bound_in_loop.zx`, `find_subsequent_ref.zx`, `subsequent_witness.zx`, `inspect_call.zx`, `inspect_expr.zx`, `collect_body.zx`, `analyze.zx`, `format.zx`), all `<= 240L`, `zxc fmt --write && zxc lint` 0 errors.
    - `packages/genz/src/zx/render.zig`: Exposed `mutating_call`, `Reason`, `analyzeOwnershipConflicts`, and `formatConflict`.
    - `packages/cli/src/`: Wired `--check-ownership` CLI option and `.rx` `<Loop>` diagnostics in `arguments/*`, `cli/loop_copy/{classify_inputs,walk_step}.zx`, `cli/loop_copy.zig`, and `main.zig`.
    - `packages/test/`: Linked `rx` & `rx_analysis` into `ownership_mod` in `build.zig`; added 7 tests in `tests/ownership/returns_test.zig`.
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w231-stage2`)**:
    - `w231-stage2`: `11,469,968 B` (`10.94 MB`), `__TEXT = 11,258,706 B`; `sha256(w231-stage2) == sha256(w231-stage3) == b4f09b611a0f094c92addac0ddd933223bd0c3a16f2878e749a68cd3b69ae181`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - `smoke_stage1.py` (`main.json`): `w231-stage1` `7.68s / 253 MB / 10.94 MB`; `w231-stage2` **`6.59s / 245 MB / 10.94 MB`** (`infer 1883ms, emit 3849ms, write 274ms`, `STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs (`--partitions 4`, empty `fn_cache`): `main.json` **`6.60s real / 298.8 MiB`** (`infer 1867ms, emit 3935ms, write 549ms`); `execution.json` **`7.70s real / 344.4 MiB`** (`infer 2430ms, emit 4484ms, write 543ms`).
    - Implicit-COW baseline (`w231-stage2` output): `main` `weaken_calls=344 (158 files), cap=0=5117, zxReserve=81, zxRenew=127, zxReserveExclusive(true)=3607`; `execution` `weaken_calls=359 (124 files), cap=0=3544, zxReserve=369, zxRenew=164, zxReserveExclusive(true)=3212`.
    - `calc.zx` (`--mode app --optimize small`, `w231-stage2` `packages/cli/zig-out/bin/zxc`, `166,248 B`, `'42'`): empty-cache `--no-cache` **`4.00s / 311.6 MiB`**; `B1` `--no-cache` **`1.34s / 309.7 MiB`**; warm fill **`4.06s / 312.6 MiB`**; warm reuse **`0.61s / 163.2 MiB`**.
    - Tests PASS (`-Dstage0=w231-stage2 -Dgenerated-partitions=4`): `test-ownership-contracts` (`ReleaseSafe`) **`117/117` PASS**, `test-loan-lifetime-prototype` PASS (`6/6` Node `416710` comparisons + `10/10` Zig), `test-map-set` **`10/10`**, `test-loop-string-copy` **`4/4`**, `packages/compiler` `test-rx` **`380/380`** & `test` **`39/39`**.

## 3. Next Wave Priority (Wave 232)

1. **P0 Step B Pilot 3 (Repository Implicit-COW Audit -> Explicit `copy(...)` Migration -> Hard Compile Error & `zx_weaken` Retirement)**:
    - Run `--check-ownership` across `packages/{compiler,genz,cli,std}` and classify the remaining `344` (`main`) + `359` (`execution`) `zx_weaken` sites into: (a) true snapshot points to explicitly rewrite as `copy(...)` (starting with small representative modules verified end-to-end), vs (b) false-positive borrow/alias patterns to tighten in `uniqueness`/`loop_copy` before flipping implicit COW intermediate states to a compiler hard error and retiring `zx_weaken`.
2. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - Mechanism 3 Pilot 3d (remaining `ListOperation` loop temporaries in `ZxArena`), `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), remaining consolidated suites in `packages/test/build/consolidate.zig`, CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` transient, and `SH4-1`/`SH0`.
