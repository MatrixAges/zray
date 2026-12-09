# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 223 = P0 Step A Pilot 2e-2: per-function input-slot read summary `read[callee][slot]` + memo v21 + dead `Role.argument` call-slot filtering (`slot_live_shallow.zx` / `call_slot_live.zx` / `contested.zx` / `call_slot_held.zx`): **`main + execution` `total .cap = 0` `12,748 -> 9,400` [`-26.3%`], `inline .cap = 0` `2,768 -> 2,122` [`-23.3%`], `zx_weaken_` `856 -> 788`, `43f318fb` `258 -> 0` & `34be83e4` `154 -> 0`**; `w223-stage2` **`10.80 MB`** [`11,322,240 B`, **`__TEXT 11,123,425 B`**, `-38.8 KB`], `smoke_stage1.py` **`6.82s / 242 MB`** [`w223-stage1` `7.11s / 238 MB`], `main.json` `/usr/bin/time` **`6.42s / 237.4 MiB`**, `execution.json` **`7.83s / 334.6 MiB`**, `sha256(w223-stage2) == sha256(w223-stage3) == 81e4d65b...`; promoted **`w223-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + 5 new ownership/read-summary tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w223-stage2/bin/zxc-bootstrap` (`w223-stage2`, `10.80 MB` / `11,322,240 B`, SHA-256 `81e4d65b88355203468d034b716040b624849d8f379fd5b40aa5713300fb830d`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d` `[W221]`, `2e-1` `[W222]`, `2e-2` `[W223]`, `2e-3` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - `2d` (Wave 221): `Role.initial` + bottom-up per-slot `IterationEffects` (`iteration_effects.zx` + `iteration_slot_readonly.zx` + `iteration_site_consumes.zx` + `sites/{build.rx,classify.zx,consumes.zx,role.zx,before.zx}`), eliminating false `Usage.Shared` on read-only non-escaping loop initial state (`zx_weaken_` `-14.0%`, `loop_init` `-52.4%`, cascading `return` `-11.8%`, `main` `237–241 MB`).
            - `2e-1` (Wave 222): Sparse CSR `u32[]` `out_held` (`max_edges = 8192`) + `O(touched)` `slot_walk`/`slot_quick` returning `State` + per-output-slot `call_slot_held.zx` + `Role.argument` same-call aliasing guard in `before.zx` (`main` `zx_weaken_` `-36.5%`, `call_arg` `-48.3%`, `total .cap = 0` **`-50.7%`**, `w222-stage2` `10.84 MB`, `239 MB` RSS).
            - `2e-2` (Wave 223): Per-function input-slot `read: bool[]` flow summary (`statement_reads.zx` + `reads*.zx`, memo v21) + `effects.zx` dead-slot `Role.argument` preservation + `slot_live_shallow.zx` / `call_slot_live.zx` dead-argument filtering in `contested.zx` & `call_slot_held.zx` (`main+exec` `.cap = 0` `-26.3%`, `43f318fb` `258 -> 0`, `34be83e4` `154 -> 0`, `w223-stage2` `10.80 MB`).
            - **`2e-3` (Wave 224 Next)**: Transitive read-only borrow-view call results (e.g., `execution/zxc_module_3e934658e498918b.zig` — `req = buildView(in); ok = check(req); finish(in)` where `req`'s uses are all `Role.observe` ending strictly before `finish`) + check off `docs/todos_self_hosted.md` line 87!
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` syntax -> snapshot cleanup -> hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 223 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +12 -4 NET=+8`, `ptrCast=+1`, `unref=0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/{analysis/uniqueness,analysis/facts,zx/uniqueness}` + `returns_test.zig`)**:
    - `flow/{initial,body,solve,memo,key}`, `replay/ordered/model.zx`, `retain/flow.zx`, `identity/program/*`, `memo/disk/*` (v21): track per-function `read: bool[]` from statement (`StoreSet`/`Switch`/`Parallel`) & expression (`Length`/`Index`/`Unary`/non-`Coalesce` `Binary`/`Template`/`List`/`Map`/`ListUpdate`/`ListOperation`/`Transform`/`Match`/`UnionMatch`/`UnionValue`/`AwaitTask`/`CancelTask`/`Parallel`/`Call`) roots through `walk` (`contents: true`).
    - `sites/{effects,model,classify,call_slot_held,slot_live_shallow,call_slot_live,contested,role,iteration_site_consumes,iteration_slot_readonly,iteration_effects}.zx`, `facts/workflow/basis.rx`, `function/prepare/{model.zx,build.rx}` & Zig glue (`basis.zig`, `summaries.zig`, `trace.zig`, `program/bodies.zig`): keep `Role.argument` when `!read && !written && !held` exists and filter dead argument sites in `contested.zx` & `call_slot_held.zx`.
    - `packages/test/tests/ownership/returns_test.zig`: 5 new codegen + runtime soundness tests (dead overwritten spread field, dead read-only field, direct read+overwrite snapshot, transitive sub-callee read+overwrite snapshot, `Binary(Equal)` slice comparison).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w223-stage2`)**:
    - `w223-stage2`: `11,322,240 B` (`10.80 MB`, `-49,248 B`), `__TEXT = 11,123,425 B` (`-38,832 B`); `sha256(w223-stage2) == sha256(w223-stage3) == 81e4d65b88355203468d034b716040b624849d8f379fd5b40aa5713300fb830d`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`w222-stage2 -> w223-stage1`, brace-accurate): `main` `zx_weaken_` `425 -> 383`, `total .cap = 0` `7,738 -> 5,546` (`-28.3%`), `inline .cap = 0` `1,725 -> 1,291` (`-25.2%`), `43f318fb` `258 -> 0`; `execution` `zx_weaken_` `431 -> 405`, `total .cap = 0` `5,010 -> 3,854` (`-23.1%`), `inline .cap = 0` `1,043 -> 831` (`-20.3%`), `34be83e4` `154 -> 0`.
    - `smoke_stage1.py`: `w223-stage1` `7.11s / 238 MB`; `w223-stage2` **`6.82s / 242 MB / 10.80 MB`**, `verify_tier1` `[2/12]` **`6.84s / 239 MB`** (`STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`6.42s / 237.4 MiB`** (`peak 228.0 MiB`, `infer 1,970 ms`); `execution.json` **`7.83s / 334.6 MiB`** (`peak 330.2 MiB`, `infer 2,610 ms`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill / warm): `1.74s / 314.0 MiB`, `0.76s / 173.5 MiB`, `0.01s / 13.5 MiB` (`184,536 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w223-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` (with 480s cold compile warmup for `cli` before `[5/12]`) + Batch A `826/830` (only historical baseline `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381+362, `test-filter-traces`, `test-map-traces`) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` & `watch_test.ts`.

## 3. Next Wave Priority (Wave 224)

1. **P0 Step A Pilot 2e-3 (`docs/todos_self_hosted.md` line 87): Finite Borrow-View Call Results (`execution/zxc_module_3e934658e498918b.zig`)**:
    - When `res = viewFn(in)` returns slices/fields held from `in` (`return_only && !written`), if EVERY use of `res` in the caller is a finite `Role.observe` whose `nodes.finish` precedes a subsequent consumer `finish(in)` (plus safe `sites/exclusive` / `before` checking), extend/project `res`'s borrow boundary instead of marking `in` shared in `call_slot_held.zx` & `borrow_uses/`, then check off `docs/todos_self_hosted.md` line 87!
2. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
