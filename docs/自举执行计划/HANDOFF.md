# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 222 = P0 Step A Pilot 2e-1: sparse CSR `u32[]` `out_held` + `O(touched)` `slot_walk`/`slot_quick` (`Output = State` keeping `.cap`) + per-output-slot `call_slot_held` + `Role.argument` same-call aliasing guard (`before.zx`): **`main.json` `zx_weaken_` `669 -> 425` [`-36.5%`, `call_arg -48.3%`, `return -30.4%`], `total .cap = 0` `15,684 -> 7,738` [`-50.7%`], `fn zx_weaken_` `541 -> 334` [`-38.3%`], `-17,056 L` / `-532.2 KB` generated Zig**; `main+execution` `zx_weaken_` `1,115 -> 857` [`-23.1%`]; `w222-stage2` **`10.84 MB`** [`11,371,488 B`, **`__TEXT 11,162,257 B`**, `-38.2 KB`], `smoke_stage1.py` **`6.09s / 239 MB`** [`verify_tier1` `6.44s / 244 MB`], `main.json` `/usr/bin/time` **`5.86s / 240.3 MiB`**, `execution.json` **`7.22s / 337.5 MiB`**, `sha256(w222-stage2) == sha256(w222-stage3) == 0f2b74c5...`; promoted **`w222-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + 7 new ownership/50-slot tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w222-stage2/bin/zxc-bootstrap` (`w222-stage2`, `10.84 MB` / `11,371,488 B`, SHA-256 `0f2b74c57aa0671b06d59e4c4f68eb9cbcc3c59b09a9a05ee92aaaf0aa1c6fe1`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d` `[W221]`, `2e-1` `[W222]`, `2e-2` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - `2d` (Wave 221): `Role.initial` + bottom-up per-slot `IterationEffects` (`iteration_effects.zx` + `iteration_slot_readonly.zx` + `iteration_site_consumes.zx` + `sites/{build.rx,classify.zx,consumes.zx,role.zx,before.zx}`), eliminating false `Usage.Shared` on read-only non-escaping loop initial state (`zx_weaken_` `-14.0%`, `loop_init` `-52.4%`, cascading `return` `-11.8%`, `main` `237–241 MB`).
            - `2e-1` (Wave 222): Sparse CSR `u32[]` `out_held` (`max_edges = 8192`) + `O(touched)` `slot_walk`/`slot_quick` returning `State` + per-output-slot `call_slot_held.zx` + `Role.argument` same-call aliasing guard in `before.zx` (`main` `zx_weaken_` `-36.5%`, `call_arg` `-48.3%`, `total .cap = 0` **`-50.7%`**, `w222-stage2` `10.84 MB`, `239 MB` RSS).
            - **`2e-2` (Wave 223 Next)**: Remaining `last-use` object spread (`{ ...src, k: v }`) / RX `.omit([...])` field-level Move / Detach & residual `other` / `return` inline `.cap = 0` (`425` `main` + `432` `execution` weakens, `1,725` + `1,043` inline `.cap = 0`), then check off `docs/todos_self_hosted.md` line 87!
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` + snapshot cleanup + hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 222 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +13 -4 NET=+9`, `ptrCast=+0`, `unref=0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/{analysis/uniqueness,zx/uniqueness}` + `returns_test.zig`)**:
    - `flow/{initial,body,solve,memo}` & `replay/ordered/model.zx` & `memo/disk/*` (v20) & `retain/flow.zx`: upgrade `out_held` to sparse CSR `u32[]` (`max_edges = 8192`), split `slot_flat.zx` / `slot_step.zx`, track `O(touched)` dirty logs in `slot_walk.zx`, return `State` from `slot_walk.zx` / `slot_quick.zx` (`value_*` with `.cap > 0`).
    - `sites/{model.zx,resolve_roles.zx,call_slot_held.zx,classify.zx,role.zx,before.zx,iteration_effects.zx,iteration_site_consumes.zx,iteration_slot_readonly.zx}` & `function/prepare/{model.zx,build.rx}`: per-output-slot `call_slot_held` check + `text_held` empty-row fix + `Role.argument` same-call aliasing guard.
    - Zig glue (`basis.zig`, `summaries.zig`, `program/bodies.zig`, `trace.zig`): pass/retain `out_held: []const []const u32` & mark `flowed.out_held` as `ReadColumn` (`+9` lines net).
    - `packages/test/tests/ownership/returns_test.zig`: 7 new codegen + runtime tests (live projected field, nested wrapper spread, swapped fields, `text_held` 0-slot string view guard, same-call aliased `{ b: xs, a: xs }` guard, 50-slot `>2048` struct CSR `out_held` zero-weaken verification).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w222-stage2`)**:
    - `w222-stage2`: `11,371,488 B` (`10.84 MB`, `-32,848 B`), `__TEXT = 11,162,257 B` (`-38,184 B`); `sha256(w222-stage2) == sha256(w222-stage3) == 0f2b74c57aa0671b06d59e4c4f68eb9cbcc3c59b09a9a05ee92aaaf0aa1c6fe1`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`w221-stage2 -> w222-stage2`, brace-accurate): `main` `zx_weaken_` calls `669 -> 425` (`-244` / `-36.5%`, `call_arg` `400 -> 207` `-48.3%`, `return` `168 -> 117` `-30.4%`), `fn zx_weaken_` `541 -> 334` (`-38.3%`), `total .cap = 0` `15,684 -> 7,738` (`-7,946` / `-50.7%`), `inline .cap = 0` `2,115 -> 1,725` (`-18.4%`), `-17,056 L` / `-532.2 KB`; combined `main + execution` `zx_weaken_` `1,115 -> 857` (`-23.1%`), `total .cap = 0` `20,799 -> 12,748` (`-38.7%`).
    - `smoke_stage1.py`: `w222-stage1` `7.18s / 243 MB`; `w222-stage2` **`6.09s / 239 MB / 10.84 MB`**, `verify_tier1` `[2/12]` **`6.44s / 244 MB`** (`STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`5.86s / 240.3 MiB`** (`peak 231.6 MiB`, `infer 1,848 ms`); `execution.json` **`7.22s / 337.5 MiB`** (`peak 342.5 MiB`, `infer 2,470 ms`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill / warm): `1.42s / 311.6 MiB`, `0.78s / 246.4 MiB`, `0.01s / 13.6 MiB` (`184,536 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w222-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` (with 300s bound on cold ReleaseSmall `test-verification`) + Batch A `826/830` (only historical baseline `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381+362, `test-filter-traces`, `test-map-traces`) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 223)

1. **P0 Step A Pilot 2e-2 (`docs/todos_self_hosted.md` line 87): `last-use` Object Spread (`{ ...src, k: v }`) / RX `.omit([...])` Field Move-Detach & Remaining `return` / `call_arg` Weakening**:
    - Inspect the remaining `857` `zx_weaken_` calls (`main: 425` [`call_arg: 207, return: 117, loop_init: 51, other: 50`], `execution: 432` [`call_arg: 247, return: 126, loop_init: 38, other: 21`]) and `2,768` inline `.cap = 0` sites (plus why `execution` barely moved `-14` vs `main` `-244`: likely `eval_comp.rx` / `.omit` chains or `non-return_only` wrappers).
    - Deliver `last-use` spread / RX `.omit([...])` field Move/Detach, verify & check off `docs/todos_self_hosted.md` line 87.
2. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
