# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 220 = P0 Step A Pilot 2c: eliminate false weakening & full-struct copies on read-only and already-clipped borrowed loop fields via `guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx` [`PROD_ZIG = 0`]: `zx_weaken_` `1,523 -> 1,302` [`-14.5%`], `inline .cap = 0` `4,562 -> 3,570` [`-21.7%`], total `.cap = 0` `24,595 -> 22,221` [`-2,374`], `-9,323 L` / `-397.2 KB` generated Zig; `w220-stage2` **`10.89 MB`** [`11,420,752 B`, **`__TEXT 11,208,921 B`**, `-57.4 KB`], `smoke_stage1.py` **`6.28–6.32s / 244 MB`** [`infer 1,850 ms` `-9.5%`], `execution.json` **`7.20s / 340.2 MiB`** [`infer -11.1%`], `sha256(w220-stage2) == sha256(w220-stage3) == 0a7e1317...`; promoted **`w220-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + 5 new borrowed-loop soundness tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w220-stage2/bin/zxc-bootstrap` (`w220-stage2`, `10.89 MB` / `11,420,752 B`, SHA-256 `0a7e13172cf876ecc4142b8b6ec771664f36a13af0aa22b099beec6239b589bb`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - **`2d` (Wave 221 Next)**: Eliminate remaining false `zx_weaken` / `.cap = 0` on read-only `loop` initial state (`storage_value.zx` / `initial/storage.rx`) and `last-use` object spread / RX `.omit([...])` sources (`return_after_spread` / `call_arg_other`), then check off `todos_self_hosted.md` line 87!
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` + snapshot cleanup + hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 220 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +0 -0 NET=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/` + `returns_test.zig`)**:
    - `uniqueness/function/{plan/{model.zx,visit.rx,finish.rx},transfer/{build.zx,guard_iterations.zx}}` (guard `transfers[body]` when loop `while` `cond_sym` writes/aliases a slot).
    - `iteration/{workflow/execute/{emission_model.zx,emit_update.rx,emit.rx,assignment_value.rx,rebuild_field_value.rx,continuation/restore_emit.zx},fields/ownership/{model.zx,build.rx,borrowed_needed.zx,field_slots.zx,read.zx}}` (`PROD_ZIG = 0`, zero protected dir edits).
    - `packages/test/tests/ownership/returns_test.zig` (5 new codegen + runtime tests covering read-only borrowed loop fields, `return_only` helper inside `next`, mutated borrowed fields across iterations, aliased borrowed -> mutable fields under 1 & 2 iterations, and mutated borrowed fields in `while` condition).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w220-stage2`)**:
    - `w220-stage2`: `11,420,752 B` (`10.89 MB`, `-48.1 KB`), `__TEXT = 11,208,921 B` (`-57.4 KB`); `sha256(w220-stage2) == sha256(w220-stage3) == 0a7e13172cf876ecc4142b8b6ec771664f36a13af0aa22b099beec6239b589bb`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`main + execution`): `zx_weaken_` calls `1,523 -> 1,302` (`-221` / `-14.5%`), `fn zx_weaken_` `1,191 -> 983` (`-208` / `-17.5%`), `inline .cap = 0` `4,562 -> 3,570` (`-992` / `-21.7%`), all `.cap = 0` `24,595 -> 22,221` (`-2,374` / `-9.7%`), `-9,323 L` / `-397.2 KB`.
    - `smoke_stage1.py`: `w220-stage1` `7.21s / 242 MB`; `w220-stage2` **`6.32s / 244 MB / 10.89 MB`**, `verify_tier1` `[2/12]` **`6.28s / 244 MB`** (`infer` `2,044 -> 1,850 ms` `-9.5%`, `STAGE1_SMOKE=PASS`).
    - `manifests/execution.json` cold run (`/usr/bin/time -l`): **`7.20s`** (`-0.30s`, `infer -11.1%`) / `340.2 MiB` (`peak footprint 335.8 MiB`).
    - `calc.zx` (`--mode app --optimize small`, `B1` / fill / warm): `1.20s / 236.9 MiB`, `0.61s / 163.0 MiB`, `0.01s / 9.7 MiB` (`166,248 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w220-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` + `[9/12]` Batch A `826/830` (only historical baseline `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381+362, `test-filter-traces` 42, `test-map-traces`) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 221)

1. **P0 Step A Pilot 2d (`docs/todos_self_hosted.md` line 87): RX `.omit([...])` / Object Spread Move-Detach & Non-Clipped Read-Only Loop State**:
    - Investigate remaining `1,302` `zx_weaken` calls & `3,570` inline `.cap = 0` sites (`call_arg`: ~667, `loop_init_state` in `storage_value.zx` / `initial/storage.rx`, `return`: ~349 including `eval_comp.rx` & `{ ...s.omit([...]), ... }` chains).
    - Pick ONE focused atomic slice (either `loop_init_state` unclipped read-only slots OR `last-use` RX `.omit([...])` / spread field-level move/detach) and verify cleanly.
2. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
