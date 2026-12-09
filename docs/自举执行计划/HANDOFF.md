# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 225 = P0 Step A Pilot 2d-2 + Ownership Test Firewall Restoration: propagate `iterations: IterationEffects` into `guard_iterations.zx` (`initial_node` readonly transfer) + `sites/before.zx` enclosing-consumer `extended` completion check (`main+exec` `zx_weaken_` **`-121`**, **`.cap = 0` `-655`**, `inline .cap = 0` `-94`, multiple modules `-> 0`); wired `test-ownership-contracts` standalone + upgraded `runEmittedModulesWithNativeTest` module DAG & arena wrapper -> **`All 92 tests passed.`**; `w225-stage2` **`10.78 MB`** [`11,305,824 B`, **`__TEXT 11,102,657 B`**, `-11.1 KB`], `smoke_stage1.py` **`6.33s / 240 MB`** [`w225-stage1` `7.43s / 241 MB`], `main.json` `/usr/bin/time` **`6.07s / 246.4 MiB`**, `execution.json` **`7.33s / 334.2 MiB`**, `calc` `B1` **`1.35s / 311.1 MiB / 166,248 B`**, `sha256(w225-stage2) == sha256(w225-stage3) == a23b239c...`; promoted **`w225-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, `test-loan-lifetime-prototype` 10/10 + `verify_tier1`/Batch B/CLI PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w225-stage2/bin/zxc-bootstrap` (`w225-stage2`, `10.78 MB` / `11,305,824 B`, SHA-256 `a23b239c17144b7509396b89de2d5a5436c88950fb57d4d9177ec5f28cd6a0f5`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d-1` `[W221]`, `2d-2` `[W225]`, `2e-1` `[W222]`, `2e-2` `[W223]`, `2e-3` `[W224]`, `2e-4` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - `2d-1` (Wave 221): `Role.initial` + bottom-up per-slot `IterationEffects` (`iteration_effects.zx` + `iteration_slot_readonly.zx` + `iteration_site_consumes.zx` + `sites/{build.rx,classify.zx,consumes.zx,role.zx,before.zx}`), eliminating false `Usage.Shared` on read-only non-escaping loop initial state (`zx_weaken_` `-14.0%`, `loop_init` `-52.4%`, cascading `return` `-11.8%`, `main` `237–241 MB`).
            - `2d-2` (Wave 225): Propagate `iterations: IterationEffects` through `guard_iterations.zx` (`initial_node` readonly transfer) + `before.zx` enclosing-consumer `extended` completion check, plus standalone `test-ownership-contracts` (`92/92` PASS; `main+exec` `zx_weaken_` `-121`, `.cap = 0` `-655`, `w225-stage2` `10.78 MB`).
            - `2e-1` (Wave 222): Sparse CSR `u32[]` `out_held` (`max_edges = 8192`) + `O(touched)` `slot_walk`/`slot_quick` returning `State` + per-output-slot `call_slot_held.zx` + `Role.argument` same-call aliasing guard in `before.zx` (`main` `zx_weaken_` `-36.5%`, `call_arg` `-48.3%`, `total .cap = 0` **`-50.7%`**, `w222-stage2` `10.84 MB`, `239 MB` RSS).
            - `2e-2` (Wave 223): Per-function input-slot `read: bool[]` flow summary (`statement_reads.zx` + `reads*.zx`, memo v21) + `effects.zx` dead-slot `Role.argument` preservation + `slot_live_shallow.zx` / `call_slot_live.zx` dead-argument filtering in `contested.zx` & `call_slot_held.zx` (`main+exec` `.cap = 0` `-26.3%`, `43f318fb` `258 -> 0`, `34be83e4` `154 -> 0`, `w223-stage2` `10.80 MB`).
            - `2e-3` (Wave 224): `sites/exclusive.zx` preserves `apart.zx` fork/arm & early-return exclusivity on completed `borrow_uses` observations (`execution` `-9` weakens / `-130` `.cap = 0`, `05f924ff` `416L -> 144L`, `w224-stage2` `6.27s` smoke / `6.03s` `main` / `7.31s` `exec`).
            - **`2e-4` (Wave 226 Next)**: Diagnose and eliminate `qualified_*` wrapper struct weakens wrapping `Role.initial` `(in).*` fields (`execution/zxc_module_3e934658e498918b.zig` `request`/`record` in `advance.rx`, `execution/2b9856be`, `main/da85d4b1`, `main/95b27148`), then check off `docs/todos_self_hosted.md` line 87.
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` syntax -> snapshot cleanup -> hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 225 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (zero Zig compiler/runtime changes; `zero violations`, `zero serve/zig/worktree leftovers`).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/uniqueness/{sites,function}/` + `packages/test/{build.zig,tests/ownership/returns_test.zig}`)**:
    - `sites/{model.zx,build.rx}`, `function/prepare/retain.zx`, `function/transfer/guard_iterations.zx`: propagate `IterationEffects.readonly` onto `initial_node` transfer bits for every `ExpressionKind.Iteration` node (`guard_iterations.zx`), eliminating `((qualified_10).items).cap = 0` on inner read-only loop initial structs.
    - `sites/before.zx`: in `extended` (`Role.initial` / `borrow_uses`), recognize an observation contained strictly inside and ending before the consumer's completion (`nodes.time[consumer] < seen && nodes.finish[boundary] < nodes.finish[consumer]`), eliminating `((qualified_25).acc).cap = 0` on outer `loop.next` body carry-out.
    - `packages/test/build.zig` & `returns_test.zig`: detached `test-ownership-contracts` to its own `ownership-contracts` test binary, wrapped `callValue` in an `ArenaAllocator`, built explicit `--dep`/`-M` DAG for `application`/`zxc_abi`/`zxc_module_*`, and updated 7 drifted fixture expressions (`in.filter` tuple, acyclic mutual recursion fix, `Input`/`Output` types, `u8`/`u64` alignment, `string ==` comparison, `emptyFifty(in)`).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w225-stage2`)**:
    - `w225-stage2`: `11,305,824 B` (`10.78 MB`, `-16,416 B`), `__TEXT = 11,102,657 B` (`-11,120 B` vs `w224-stage2`); `sha256(w225-stage2) == sha256(w225-stage3) == a23b239c17144b7509396b89de2d5a5436c88950fb57d4d9177ec5f28cd6a0f5`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`w224-stage2 -> w225-stage1`, brace-accurate): `main` `zx_weaken_` `678 -> 601` (`-77`), `total .cap = 0` `5,549 -> 5,056` (`-493`), `inline .cap = 0` `1,294 -> 1,229` (`-65`); `execution` `zx_weaken_` `646 -> 602` (`-44`), `total .cap = 0` `3,724 -> 3,562` (`-162`), `inline .cap = 0` `829 -> 800` (`-29`); combined `-121` weakens / `-655` `.cap = 0`.
    - `smoke_stage1.py`: `w225-stage1` `7.43s / 241 MB`; `w225-stage2` **`6.33s / 240 MB / 10.78 MB`**, `verify_tier1` `[2/12]` **`6.78s / 240 MB`** (`STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`6.07s / 246.4 MiB`** (`peak 240.3 MiB`, `infer 1,820 ms`); `execution.json` **`7.33s / 334.2 MiB`** (`peak 329.8 MiB`, `infer 2,430 ms`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill / warm): **`1.35s / 311.1 MiB`**, **`0.62s / 163.1 MiB`**, **`0.00s / 10.0 MiB`** (`166,248 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w225-stage2 -Dgenerated-partitions=4`): `test-ownership-contracts` **`All 92 tests passed.`** (real binary verified, 0 skipped!) + `test-loan-lifetime-prototype` **`97/97` steps / `10/10` Zig + `6/6` Node** + `verify_tier1.py` `[1/12]`–`[8/12]` + Batch A `826/830` (only historical `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381+362, `test-filter-traces`, `test-map-traces`) + CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`).

## 3. Next Wave Priority (Wave 226)

1. **P0 Step A Pilot 2e-4 (`qualified_*` Wrapper Structs Wrapping `Role.initial` `(in).*`)**:
    - Inspect why `execution/zxc_module_3e934658e498918b.zig` (`request`/`record` in `advance.rx`), `execution/2b9856be`, `main/da85d4b1`, and `main/95b27148` still emit `zx_weaken_` / `.cap = 0` on newly constructed `var qualified_* = .{ .source = (in).*, ... }` call/return wrappers whose slices originate from read-only `Role.initial` `(in).*` inputs.
2. **Remaining Test Consolidation Restoration (Separate Test Hygiene Pass)**:
    - `packages/test/build/consolidate.zig` (`addConsolidatedTest`) still omits `std.testing.refAllDecls` for `compiler-core-tests` and `incremental-tests` (`All 0 tests passed.`): restore remaining consolidated suites in a dedicated test-hygiene wave without mixing compiler edits.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
