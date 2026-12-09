# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 226 = P0 Step A Pilot 2e-4: skip argument weakening in `function/transfer/build.zx` for `!written[slot]` inputs on `return_only` borrow-view calls when all caller output slots are `Usage.Observed` (`execution/3e934658` `zx_weaken_` calls **`33 -> 19` (`-42.4%`)**, `main+exec` `zx_weaken_` calls `-23`, `.cap = 0` `-65`, `inline .cap = 0` `-28`); `w226-stage2` **`10.78 MB`** [`11,305,824 B`, **`__TEXT 11,100,913 B`**, `-1.7 KB`], `smoke_stage1.py` **`6.33s / 250 MB`** [`w226-stage1` `7.50s / 240 MB`], `main.json` `/usr/bin/time` **`6.11s / 243.1 MiB`**, `execution.json` **`7.42s / 333.9 MiB`**, `calc` `B1` **`1.37s / 311.2 MiB / 166,248 B`**, `sha256(w226-stage2) == sha256(w226-stage3) == fd6cae15...`; promoted **`w226-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, **`test-ownership-contracts` `95/95` PASS** + `test-loan-lifetime-prototype` `10/10` + `verify_tier1`/Batch B/CLI PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w226-stage2/bin/zxc-bootstrap` (`w226-stage2`, `10.78 MB` / `11,305,824 B`, SHA-256 `fd6cae154b1cec0e7fc2ab9d837b70adc0d01efecc9f660016443664bc2e9fc5`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d-1` `[W221]`, `2d-2` `[W225]`, `2e-1` `[W222]`, `2e-2` `[W223]`, `2e-3` `[W224]`, `2e-4` `[W226]`, `2e-5` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - `2d-1` (Wave 221): `Role.initial` + bottom-up per-slot `IterationEffects` (`iteration_effects.zx` + `iteration_slot_readonly.zx` + `iteration_site_consumes.zx` + `sites/{build.rx,classify.zx,consumes.zx,role.zx,before.zx}`), eliminating false `Usage.Shared` on read-only non-escaping loop initial state (`zx_weaken_` `-14.0%`, `loop_init` `-52.4%`, cascading `return` `-11.8%`, `main` `237–241 MB`).
            - `2d-2` (Wave 225): Propagate `iterations: IterationEffects` through `guard_iterations.zx` (`initial_node` readonly transfer) + `before.zx` enclosing-consumer `extended` completion check, plus standalone `test-ownership-contracts` (`92/92` PASS; `main+exec` `zx_weaken_` `-121`, `.cap = 0` `-655`, `w225-stage2` `10.78 MB`).
            - `2e-1` (Wave 222): Sparse CSR `u32[]` `out_held` (`max_edges = 8192`) + `O(touched)` `slot_walk`/`slot_quick` returning `State` + per-output-slot `call_slot_held.zx` + `Role.argument` same-call aliasing guard in `before.zx` (`main` `zx_weaken_` `-36.5%`, `call_arg` `-48.3%`, `total .cap = 0` **`-50.7%`**, `w222-stage2` `10.84 MB`, `239 MB` RSS).
            - `2e-2` (Wave 223): Per-function input-slot `read: bool[]` flow summary (`statement_reads.zx` + `reads*.zx`, memo v21) + `effects.zx` dead-slot `Role.argument` preservation + `slot_live_shallow.zx` / `call_slot_live.zx` dead-argument filtering in `contested.zx` & `call_slot_held.zx` (`main+exec` `.cap = 0` `-26.3%`, `43f318fb` `258 -> 0`, `34be83e4` `154 -> 0`, `w223-stage2` `10.80 MB`).
            - `2e-3` (Wave 224): `sites/exclusive.zx` preserves `apart.zx` fork/arm & early-return exclusivity on completed `borrow_uses` observations (`execution` `-9` weakens / `-130` `.cap = 0`, `05f924ff` `416L -> 144L`, `w224-stage2` `6.27s` smoke / `6.03s` `main` / `7.31s` `exec`).
            - `2e-4` (Wave 226): Skip argument weakening in `function/transfer/build.zx` for `!written` slots of `return_only` borrow-view calls when `call_observed` is true across all output slots (`execution/3e934658` `33 -> 19` weaken calls, `main+exec` `-23` calls / `-65` `.cap = 0`, `test-ownership-contracts` **`95/95`** PASS, `w226-stage2` `__TEXT 11,100,913 B`).
            - **`2e-5` (Wave 227 Next)**: Address the remaining `qualified_*` wrapper / return weakens in `execution/3e934658` (`19` remaining calls on `record`/`return` wrappers of `Role.initial` `(in).*`), `execution/2b9856be` (`27` calls), `main/da85d4b1` (`9` calls), and `main/95b27148` (`66` inline `.cap = 0`), then check off `docs/todos_self_hosted.md` line 87.
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` syntax -> snapshot cleanup -> hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 226 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (zero Zig compiler/runtime changes; `zero violations`, `zero serve/zig/worktree leftovers`).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/uniqueness/function/transfer/build.zx` + `packages/test/tests/ownership/returns_test.zig`)**:
    - `function/transfer/build.zx`: check `call_observed` across the caller output slot range of `call_node` and allow transfer for `!written[slot] && (!held[slot] || call_observed)` on `return_only` borrow-view calls.
    - `packages/test/tests/ownership/returns_test.zig`: added 3 live compiled + runtime tests covering single borrow-view (`203`, zero weaken), chained borrow-view (`203`, zero weaken), and downstream view mutation soundness (`201`, source `box.a` preserved).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w226-stage2`)**:
    - `w226-stage2`: `11,305,824 B` (`10.78 MB`), `__TEXT = 11,100,913 B` (`-1,744 B` vs `w225-stage2`); `sha256(w226-stage2) == sha256(w226-stage3) == fd6cae154b1cec0e7fc2ab9d837b70adc0d01efecc9f660016443664bc2e9fc5`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`w225-stage2 -> w226-stage1`, brace-accurate): `main` weaken calls `344 -> 340` (`-4`), weaken defs `257 -> 253` (`-4`), `total .cap = 0` `5,056 -> 5,012` (`-44`), `inline .cap = 0` `1,229 -> 1,212` (`-17`); `execution` weaken calls `378 -> 359` (`-19`), weaken defs `224 -> 220` (`-4`), `total .cap = 0` `3,562 -> 3,541` (`-21`), `inline .cap = 0` `800 -> 789` (`-11`); watched `execution/3e934658` weaken calls `33 -> 19` (`-42.4%`).
    - `smoke_stage1.py`: `w226-stage1` `7.50s / 240 MB`; `w226-stage2` **`6.33s / 250 MB / 10.78 MB`**, `verify_tier1` `[2/12]` **`6.79s / 251 MB`** (`STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`6.11s / 243.1 MiB`** (`peak 237.0 MiB`, `infer 1,844 ms`); `execution.json` **`7.42s / 333.9 MiB`** (`peak 329.5 MiB`, `infer 2,471 ms`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill / warm): **`1.37s / 311.2 MiB`**, **`0.64s / 163.3 MiB`**, **`0.00s / 10.0 MiB`** (`166,248 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w226-stage2 -Dgenerated-partitions=4`): `test-ownership-contracts` **`All 95 tests passed.`** + `test-loan-lifetime-prototype` **`97/97` steps / `10/10` Zig + `6/6` Node** + `verify_tier1.py` `[1/12]`–`[8/12]` + Batch A `826/830` (only historical `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 362+381, `test-filter-traces`, `test-map-traces`) + CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`).

## 3. Next Wave Priority (Wave 227)

1. **P0 Step A Pilot 2e-5 (Remaining `qualified_*` Return/Struct Wrappers of `(in).*` & Inline `.cap = 0` Hotspots)**:
    - Target remaining `execution/zxc_module_3e934658e498918b.zig` (`19` weaken calls on `record` return wrappers), `execution/2b9856be` (`27` calls), `main/da85d4b1` (`9` calls), and `main/95b27148` (`66` inline `.cap = 0`), then check off `docs/todos_self_hosted.md` line 87 once `Step A Pilot 2` closes cleanly.
2. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), redundant `var qualified_N = fromSlice((in).f, 0); .cap = 0` cleanup (`1,739` sites), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
