# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 224 = P0 Step A Pilot 2e-3: remove conservative `marked` early return in `sites/exclusive.zx` so completed `borrow_uses` observations reuse `apart.zx` fork/arm & early-return exclusivity checks (`execution` `-9` weakens, `-130` `.cap = 0`; `05f924ff` `416L -> 144L`, `7 -> 0` weakens, `122 -> 0` `.cap = 0`; `3e934658` `-4` `.cap = 0`); `w224-stage2` **`10.80 MB`** [`11,322,240 B`, **`__TEXT 11,113,777 B`**, `-9.6 KB`], `smoke_stage1.py` **`6.27s / 243 MB`** [`w224-stage1` `7.24s / 248 MB`], `main.json` `/usr/bin/time` **`6.03s / 241.5 MiB`**, `execution.json` **`7.31s / 334.0 MiB`**, `calc` `B1` **`1.35s / 309.9 MiB / 166,248 B`**, `sha256(w224-stage2) == sha256(w224-stage3) == c09cbc5eb...`; promoted **`w224-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, `test-loan-lifetime-prototype` 10/10 + 2 new real `read_branch_{disjoint,early}.zx` fixtures zero-weaken PASS + `verify_tier1`/Batch B/CLI PASS; surfaced pre-existing `consolidate.zig` zero-test bug)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w224-stage2/bin/zxc-bootstrap` (`w224-stage2`, `10.80 MB` / `11,322,240 B`, SHA-256 `c09cbc5eb4678a223d736236c8ff6a3f776870b15d2887a9dfcefce688ec34f4`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d` `[W221]`, `2e-1` `[W222]`, `2e-2` `[W223]`, `2e-3` `[W224]`, `2e-4` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - `2d` (Wave 221): `Role.initial` + bottom-up per-slot `IterationEffects` (`iteration_effects.zx` + `iteration_slot_readonly.zx` + `iteration_site_consumes.zx` + `sites/{build.rx,classify.zx,consumes.zx,role.zx,before.zx}`), eliminating false `Usage.Shared` on read-only non-escaping loop initial state (`zx_weaken_` `-14.0%`, `loop_init` `-52.4%`, cascading `return` `-11.8%`, `main` `237–241 MB`).
            - `2e-1` (Wave 222): Sparse CSR `u32[]` `out_held` (`max_edges = 8192`) + `O(touched)` `slot_walk`/`slot_quick` returning `State` + per-output-slot `call_slot_held.zx` + `Role.argument` same-call aliasing guard in `before.zx` (`main` `zx_weaken_` `-36.5%`, `call_arg` `-48.3%`, `total .cap = 0` **`-50.7%`**, `w222-stage2` `10.84 MB`, `239 MB` RSS).
            - `2e-2` (Wave 223): Per-function input-slot `read: bool[]` flow summary (`statement_reads.zx` + `reads*.zx`, memo v21) + `effects.zx` dead-slot `Role.argument` preservation + `slot_live_shallow.zx` / `call_slot_live.zx` dead-argument filtering in `contested.zx` & `call_slot_held.zx` (`main+exec` `.cap = 0` `-26.3%`, `43f318fb` `258 -> 0`, `34be83e4` `154 -> 0`, `w223-stage2` `10.80 MB`).
            - `2e-3` (Wave 224): `sites/exclusive.zx` preserves `apart.zx` fork/arm & early-return exclusivity on completed `borrow_uses` observations (`execution` `-9` weakens / `-130` `.cap = 0`, `05f924ff` `416L -> 144L`, `w224-stage2` `6.27s` smoke / `6.03s` `main` / `7.31s` `exec`).
            - **`2e-4` (Wave 225 Next)**: Diagnose and eliminate `qualified_*` wrapper struct weakens wrapping `Role.initial` `(in).*` fields (`execution/zxc_module_3e934658e498918b.zig` `request`/`record` in `advance.rx`, `execution/2b9856be`, `main/da85d4b1`, `main/95b27148`), plus restore consolidated test execution (`consolidate.zig` `refAllDecls` + `returns_test.zig` harness) before checking off `docs/todos_self_hosted.md` line 87.
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` syntax -> snapshot cleanup -> hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 224 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (zero Zig compiler runtime changes; `zero violations`, `zero serve/zig/worktree leftovers`).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/uniqueness/sites/exclusive.zx` + `packages/test/tests/ownership/{lifetimes,returns_test.zig}`)**:
    - `sites/exclusive.zx`: remove the `marked` (`sites.edge >= edge_count`) early return so completed `borrow_uses` observations retain their original `sites.{region,arms,top}` fork/arm & early-return exclusivity checks via `apart.zx`.
    - `packages/test/tests/ownership/lifetimes/`: added real compiled & allocation-counted `read_branch_disjoint.zx` & `read_branch_early.zx` fixtures (`ownership_lifetimes.zig` + `read_test.zig`) verifying exact runtime output, single `1/64 B` allocation on the mutating path, and zero `zx_weaken_` / `.cap = 0` codegen; also added 5 `borrow_uses` cases to `returns_test.zig` (fixing `in: Input`).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w224-stage2`)**:
    - `w224-stage2`: `11,322,240 B` (`10.80 MB`), `__TEXT = 11,113,777 B` (`-9,648 B` vs `w223-stage2`); `sha256(w224-stage2) == sha256(w224-stage3) == c09cbc5eb4678a223d736236c8ff6a3f776870b15d2887a9dfcefce688ec34f4`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`w223-stage2 -> w224-stage1`): `execution` `zx_weaken_` `655 -> 646` (`-9`), `total .cap = 0` `3,854 -> 3,724` (`-130`), `inline .cap = 0` `831 -> 829` (`-2`), led by `05f924ff` (`416L -> 144L`, weaken `7 -> 0`, `.cap = 0` `122 -> 0`), `3e934658` (`.cap = 0` `19 -> 15`), `cdba4000` (`2 -> 0` / `2 -> 0`), `c0a1844a` (`.cap = 0` `2 -> 0`). `main` unchanged (`678` / `5,546` / `1,291`).
    - `smoke_stage1.py`: `w224-stage1` `7.24s / 248 MB`; `w224-stage2` **`6.27s / 243 MB / 10.80 MB`**, `verify_tier1` `[2/12]` **`6.67s / 244 MB`** (`STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`6.03s / 241.5 MiB`** (`peak 233.8 MiB`, `infer 1,818 ms`); `execution.json` **`7.31s / 334.0 MiB`** (`peak 329.6 MiB`, `infer 2,449 ms`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill / warm): **`1.35s / 309.9 MiB`**, **`0.63s / 163.0 MiB`**, **`0.00s / 10.1 MiB`** (`166,248 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w224-stage2 -Dgenerated-partitions=4`): `test-loan-lifetime-prototype` **`74/74` steps / `10/10` Zig + `6/6` Node** + `test-{loop-string-copy,map-set,module-generation}` (`51/51`) + `verify_tier1.py` `[1/12]`–`[8/12]` + Batch A `826/830` (only historical `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381, `test-filter-traces`, `test-map-traces`) + CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`).
    - **Surfaced Test Infrastructure Bug**: `packages/test/build/consolidate.zig` (`addConsolidatedTest`) generates `comptime { _ = @import("s{d}"); }` without `std.testing.refAllDecls`, so `compiler-core-tests` and `incremental-tests` currently execute `0` tests (`All 0 tests passed.`); standalone wiring revealed `returns_test.zig` is `53/92` (`loans/` + `reduce/` pass, `24` `runEmittedModulesTest` missing `@import("application")`/`zxc_abi` module flags, `11` `(_: Input)` parameter diagnostics, `4` older syntax drift).

## 3. Next Wave Priority (Wave 225)

1. **P0 Step A Pilot 2e-4 (`qualified_*` Wrapper Structs Wrapping `Role.initial` `(in).*`)**:
    - Inspect why `execution/zxc_module_3e934658e498918b.zig` (`request`/`record` in `advance.rx`), `execution/2b9856be`, `main/da85d4b1`, and `main/95b27148` still emit `zx_weaken_` / `.cap = 0` on newly constructed `var qualified_* = .{ .source = (in).*, ... }` call/return wrappers whose slices originate from read-only `Role.initial` `(in).*` inputs.
2. **Test Consolidation Restoration (`packages/test/build/consolidate.zig` + `returns_test.zig`)**:
    - Restore real test execution across `consolidate.zig` (`std.testing.refAllDecls`) and fix `runEmittedModulesTest` module flags (`@import("application")`/`zxc_abi`) & drifted fixtures in a clean dedicated pass (without mixing unrelated Step A compiler edits), then re-verify and check off `docs/todos_self_hosted.md` line 87.
3. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
4. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
