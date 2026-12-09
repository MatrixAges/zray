# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 221 = P0 Step A Pilot 2d: refine `ExpressionKind.Iteration` initial operand from whole-object `Role.use` to per-slot `Role.initial` + bottom-up `IterationEffects` (`iteration_effects.zx` / `iteration_slot_readonly.zx` / `iteration_site_consumes.zx` + `classify.zx` / `consumes.zx` / `role.zx` / `before.zx` [`PROD_ZIG = 0`]): `zx_weaken_` `1,295 -> 1,114` [`-14.0%`, `loop_init -52.4%`, cascading `return -11.8%`], `fn zx_weaken_` `977 -> 820` [`-16.1%`], `inline .cap = 0` `4,845 -> 4,350` [`-10.2%`, `loop_init -67.7%`], total `.cap = 0` `22,192 -> 20,797` [`-1,395`], `-5,162 L` / `-161.4 KB` generated Zig; `w221-stage2` **`10.88 MB`** [`11,404,336 B`, **`__TEXT 11,200,441 B`**, `-8.5 KB`], `smoke_stage1.py` **`5.93s / 241 MB`** [`stage1` `7.04s / 237 MB`], `main.json` `/usr/bin/time` **`5.62s / 239.8 MiB`**, `execution.json` **`7.19s / 336.4 MiB`**, `sha256(w221-stage2) == sha256(w221-stage3) == d14c4f88...`; promoted **`w221-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + 6 new loop-initial soundness tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w221-stage2/bin/zxc-bootstrap` (`w221-stage2`, `10.88 MB` / `11,404,336 B`, SHA-256 `d14c4f8833215d3027b6d6e9568672093eaea096b4756f15e2e5d057050ff25c`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[W218]`, `2b` `[W219]`, `2c` `[W220]`, `2d` `[W221]`, `2e` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), `-23.5%` inline `.cap = 0`.
            - `2c` (Wave 220): Read-only & already-clipped borrowed loop field weakening elision (`guard_iterations.zx` + `borrowed_needed.zx` + `field_slots.zx`), `-14.5%` `zx_weaken_`, `-21.7%` inline `.cap = 0`, `-57.4 KB __TEXT`.
            - `2d` (Wave 221): `Role.initial` + bottom-up per-slot `IterationEffects` (`iteration_effects.zx` + `iteration_slot_readonly.zx` + `iteration_site_consumes.zx` + `sites/{build.rx,classify.zx,consumes.zx,role.zx,before.zx}`), eliminating false `Usage.Shared` on read-only non-escaping loop initial state (`zx_weaken_` `-14.0%`, `loop_init` `-52.4%`, cascading `return` `-11.8%`, `main` `237–241 MB`).
            - **`2e` (Wave 222 Next)**: Last-use object spread (`{ ...src, k: v }`), RX `.omit([...])` field-level Move / Detach & remaining `return` / `call_arg` false weakening (`eval_comp.rx` & `.omit` chains), then check off `docs/todos_self_hosted.md` line 87!
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` + snapshot cleanup + hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 221 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +0 -0 NET=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/` + `returns_test.zig`)**:
    - `uniqueness/order/{model.zx,expression/control.zx}` (add `Role.initial` and use it on `ExpressionKind.Iteration` initial operand).
    - `uniqueness/sites/{model.zx,build.rx,iteration_effects.zx,iteration_slot_readonly.zx,iteration_site_consumes.zx,classify.zx,consumes.zx,role.zx,before.zx}` (`PROD_ZIG = 0`, zero protected dir edits).
    - `packages/test/tests/ownership/returns_test.zig` (6 new codegen + runtime tests covering read-only loop initial fields under post-loop `reverse()`, `{ ...in, owners }` spread returns, nested read-only inner loops capturing outer accumulators, mutated initial field isolation, same-initial aliased `{ b: xs, a: xs }` read/write isolation, and returned read-only initial field under post-loop mutation).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w221-stage2`)**:
    - `w221-stage2`: `11,404,336 B` (`10.88 MB`, `-16,416 B`), `__TEXT = 11,200,441 B` (`-8,480 B`); `sha256(w221-stage2) == sha256(w221-stage3) == d14c4f8833215d3027b6d6e9568672093eaea096b4756f15e2e5d057050ff25c`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`main + execution` apples-to-apples vs `w220-stage2`): `zx_weaken_` calls `1,295 -> 1,114` (`-181` / `-14.0%`, `loop_init` `233 -> 111` `-52.4%`, `return` `339 -> 299` `-11.8%`), `fn zx_weaken_` `977 -> 820` (`-157` / `-16.1%`), `inline .cap = 0` `4,845 -> 4,350` (`-495` / `-10.2%`, `loop_init` `474 -> 153` `-67.7%`), total `.cap = 0` `22,192 -> 20,797` (`-1,395` / `-6.3%`), `-5,162 L` / `-161.4 KB`.
    - `smoke_stage1.py`: `w221-stage1` `7.04s / 237 MB`; `w221-stage2` **`5.93s / 241 MB / 10.88 MB`**, `verify_tier1` `[2/12]` **`6.33s / 241 MB`** (`infer` `1,835–1,842 ms`, `STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs: `main.json` **`5.62s / 239.8 MiB`** (`peak 230.9 MiB`); `execution.json` **`7.19s / 336.4 MiB`** (`peak 332.0 MiB`).
    - `calc.zx` (`--mode app --optimize small`, `B1 --no-cache` / fill / warm): `1.46s / 313.2 MiB`, `0.79s / 247.2 MiB`, `0.01s / 13.2 MiB` (`184,584 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w221-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` + `[9/12]` Batch A `826/830` (only historical baseline `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381+362, `test-filter-traces`, `test-map-traces`) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 222)

1. **P0 Step A Pilot 2e (`docs/todos_self_hosted.md` line 87): Last-Use Object Spread / RX `.omit([...])` Field Move-Detach & Remaining `return` / `call_arg` Weakening**:
    - Analyze the remaining `1,114` `zx_weaken_` calls (`call_arg: 655`, `return: 299`, `loop_init: 111`, `other: 47`, `loop_borrowed: 2`) and `4,350` inline `.cap = 0` sites (`other: 2,720`, `call_arg: 1,238`, `return: 231`).
    - Target `last-use` object spread (`{ ...src, field: next }`) and RX `.omit([...])` Move/Detach so source fields NOT kept or replaced on `last-use` move cleanly without weakening unconsumed sibling fields or causing alias explosions, then complete & check off `docs/todos_self_hosted.md` line 87.
2. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
