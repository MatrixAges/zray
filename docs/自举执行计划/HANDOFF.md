# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 219 = P0 Step A Pilot 2b: pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` + `return_only_types.zx` + `return_only_children.zx` [`PROD_ZIG = 0`]: `inline .cap = 0` `5,965 -> 4,562` [`-23.5%`], total `.cap = 0` `27,244 -> 24,595` [`-2,649`], `zx_weaken_` `1,631 -> 1,523`, `-4,699 L` / `-153.6 KB` generated Zig; `w219-stage2` `10.94 MB` [`11,470,000 B`, `__TEXT 11,267,713 B`], `smoke_stage1.py` `6.58s / 239 MB`, `execution.json` `7.50s / 337.6 MiB`, `sha256(w219-stage2) == sha256(w219-stage3) == fc0b2341...`; promoted **`w219-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + 4 new recursive/concurrent-external soundness tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w219-stage2/bin/zxc-bootstrap` (`w219-stage2`, `10.94 MB` / `11,470,000 B`, SHA-256 `fc0b234105a1c8fb1c47726bec82cfd902a829fa8599fba257ce13a24c5016ae`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (`2a` `[done in W218]`, `2b` `[done in W219]`, `2c` `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index`.
            - `2b` (Wave 219): Pure `concurrent` external functions & monotone greatest-fixpoint recursion propagation in `return_only.zx` (`return_only_types.zx` + `return_only_children.zx`), eliminating `-23.5%` inline `.cap = 0` (`5,965 -> 4,562`) & `-4,699 L` generated Zig.
            - **`2c` (Wave 220 Next)**: Eliminate false `zx_weaken` / `.cap = 0` on read-only non-escaping `loop` borrowed/initial fields (`field_slots.zx` `origin == null` -> `max_u32` + `storage_value.zx`, attacking `358` `zx_weaken` + `1,070` inline `.cap = 0` sites) and RX `.omit([...])` / spread sources.
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` + snapshot cleanup + hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 219 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +0 -0 NET=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/` + `returns_test.zig`)**:
    - `uniqueness/{return_only,return_only_types,return_only_children}.zx`, `facts/workflow/basis.rx` (`PROD_ZIG = 0`, zero protected dir edits; extracted `return_only_children.zx` to eliminate O(T²) inline nested-loop copy and hold `main` RSS at `239 MB`).
    - `packages/test/tests/ownership/returns_test.zig` (`runEmittedModulesWithNativeTest` + 4 new recursive/concurrent-external soundness & zero-weaken tests).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w219-stage2`)**:
    - `w219-stage2`: `11,470,000 B` (`10.94 MB`), `__TEXT = 11,267,713 B` (`-168 B`); `sha256(w219-stage2) == sha256(w219-stage3) == fc0b234105a1c8fb1c47726bec82cfd902a829fa8599fba257ce13a24c5016ae`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - Generated Zig (`main + execution`): `inline .cap = 0` `5,965 -> 4,562` (`-1,403` / `-23.5%`), all `.cap = 0` `27,244 -> 24,595` (`-2,649` / `-9.7%`), `zx_weaken_` calls `1,631 -> 1,523` (`-108` / `-6.6%`), `-4,699 L` / `-153.6 KB`.
    - `smoke_stage1.py`: `w219-stage1` `7.34s / 243 MB`; `w219-stage2` `6.58s / 239 MB`, `verify_tier1` `[2/12]` `6.60s / 242 MB` (`STAGE1_SMOKE=PASS`).
    - `manifests/execution.json` cold run (`/usr/bin/time -l`): `7.50s / 337.6 MiB` (`peak footprint 333.3 MiB`).
    - `calc.zx` (`--mode app --optimize small`, `B1` / fill / warm): `0.67s / 236.1 MiB`, `0.60s / 162.6 MiB`, `0.01s / 9.6 MiB` (`166,248 B`, stdout `'42'`).
    - Tests PASS (`-Dstage0=w219-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` + `[9/12]` Batch A `826/830` (only historical baseline `test-rx-task-output` 32/36) + Batch B (`test-reduce-floating` 381+362, `test-filter-traces`, `test-map-traces`) + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 220)

1. **P0 Step A Pilot 2c (`docs/todos_self_hosted.md` line 87): Loop Borrowed-Field & `.omit([...])`/Spread False Weakening**:
    - Attack the next dominant cluster of the remaining `1,523` `zx_weaken` calls & `4,562` inline `.cap = 0` sites: `packages/genz/src/analysis/iteration/fields/ownership/field_slots.zx` (`origin == null` -> `node = max_u32` unconditionally calling `needed()` and copying+weakening read-only borrowed loop fields: `177` calls + `908` inline `.cap = 0`) and `iteration/workflow/execute/storage_value.zx` (`loop_init_state`: `181` calls + `162` inline `.cap = 0`), followed by RX `.omit([...])` / object spread Move/Detach.
2. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
