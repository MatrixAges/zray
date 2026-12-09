# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 218 = P0 Step A Pilot 2a: field-level `Role.part` projection for `StatementKind.Destructure` in pure ZX/RX [`PROD_ZIG = 0`], replacing coarse whole-object `Role.use` with `Role.evaluation` + per-symbol `Role.part` projected via `def_index` in `sites/step.zx` & `projection_range.zx`: eliminated real destructuring `zx_weaken_` / `.cap = 0` sites [e.g. `main` `zxc_module_53fdf10f8b69e9a6.zig` `43 -> 27 L`], `w218-stage2` `10.94 MB` [`11,470,000 B`, `__TEXT 11,267,881 B`], `smoke_stage1.py` `6.16–6.49s / 237–246 MB`, `execution.json` `7.56s / 354.5 MiB`, `sha256(w218-stage2) == sha256(w218-stage3) == 99401be9...`; promoted **`w218-stage2`** as line 1 default `stage0`; `AUDIT=PASS`, `REPO_RULES=PASS`, full compiler/cli/`packages/test` + 4 new destructuring Move/Detach & soundness tests PASS)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w218-stage2/bin/zxc-bootstrap` (`w218-stage2`, `10.94 MB` / `11,470,000 B`, SHA-256 `99401be98b007c4848f2756f30c37d2a3711802b7d91f41a5c59840cdb069815`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Step A Pilot 1 (Wave 217)**: Read-only non-escaping call parameters (`return_only && !held && !written`) omit `zx_weaken`, retain `.cap > 0`, and restore `*const` passthrough (`call_arg zx_weaken` `-49.8%`, `-711.8 KB` generated Zig, `-8 MB` `main` RSS).
        - **`[ ]` Step A Pilot 2 (split into 2a `[done in W218]` + 2b `[next]`)**:
            - `2a` (Wave 218): `StatementKind.Destructure` emits `Role.part` per bound symbol projected via `def_index` (unlocks `const { a } = s` + sibling mutation without weakening).
            - **`2b` (Wave 219 Next)**: `last-use` object spread / RX `.omit([...])` automatic field-level Move / Detach (attacking the remaining `1,633` `zx_weaken` calls & `7,426` inline `.cap = 0` sites dominated by spread / `.omit()` / `loop_init_state` / `return`).
        - **`[ ]` Step A Pilot 3**: Per-iteration loop / `<Loop>` non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`).
        - **`[ ]` Step B**: Explicit `copy(expr)` + snapshot cleanup + hard compile-time error on implicit COW & retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 218 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS POW=EXEMPT(diagnosis)`** (`PROD_ZIG: +0 -0 NET=+0`, zero violations, zero serve/zig/worktree leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- **Scope (`packages/genz/src/analysis/uniqueness/` + `returns_test.zig`)**:
    - `order/{model,statement,walk}.zx`, `sites/{model,projection_range,step}.zx`, `function/prepare/build.rx` (`Role.part` + `def_index` projection + `projectedRange` reuse keeping `step.zx <= 240` lines).
    - `packages/test/tests/ownership/returns_test.zig` (4 new codegen + `zig test` runtime tests for partial destructuring + sibling exclusivity, `last-use` destructuring + spread, aliased `reverse()` soundness, and loop-captured destructuring soundness).
- **Verified Smoke, RSS, Fixpoint & Benchmarks (`w218-stage2`)**:
    - `w218-stage2`: `11,470,000 B` (`10.94 MB`), `__TEXT = 11,267,881 B`; `sha256(w218-stage2) == sha256(w218-stage3) == 99401be98b007c4848f2756f30c37d2a3711802b7d91f41a5c59840cdb069815`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - `smoke_stage1.py`: `w218-stage1` `6.66s / 246 MB`; `w218-stage2` `6.49s / 246 MB`, `6.16s / 238 MB`, `verify_tier1` `[2/12]` `6.48s / 237 MB` (`STAGE1_SMOKE=PASS`).
    - `manifests/execution.json` (`ZXC_PROFILE=1` + `/usr/bin/time -l`): `7.56s real / 354.5 MiB` (`cur_rss=+230 MB`, `06b` `202 MB / 1290ms`).
    - `calc.zx` (`B1` / fill / warm): `1.43s / 310.9 MiB`, `0.01s / 17.4 MiB`, `0.00s / 11.8 MiB` (`167,272 B`, stdout `42`).
    - Tests PASS (`-Dstage0=w218-stage2 -Dgenerated-partitions=4`): `verify_tier1.py` `[1/12]`–`[8/12]` + `[9/12]` Batch A 7/8 (`826/830`; only historical baseline `test-rx-task-output` 32/36) + Batch B + `test-{ownership-contracts,loop-string-copy,midend-opt,map-set,module-generation}` + CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1).

## 3. Next Wave Priority (Wave 219)

1. **P0 Step A Pilot 2b (`docs/todos_self_hosted.md` line 87): `last-use` Object Spread & RX `.omit([...])` Field-Level Move / Detach**:
    - Investigate why remaining `1,633` `zx_weaken` calls (`784 call_arg`, `309 loop_init_state`, `343 return`) and `7,426` inline `.cap = 0` sites persist in `w218-stage2` (`eval_comp.rx`, `state.zx`, `{ ...in.loop.omit([...]), ... }`, `order/expression/collections.zx` `ExpressionKind.Object` + `Role.member` vs `ExpressionKind.Field`).
    - Design a clean atomic slice eliminating false weakening across `last-use` object spread / RX `.omit([...])` (check whether `Role.member` / temporary `Selection.lower.zx` scope bindings / `ExpressionKind.Object` weaken sources unnecessarily) and measure `zx_weaken`, `.cap=0`, `smoke_stage1.py`, `execution.json`, and cold `zray -> bin`.
2. **Subsequent P0 Queue**:
    - Step A Pilot 3: Per-iteration non-escaping `scratch` Arena auto-rewind (`rewindRetainingCapacity`) for `loop` / `<Loop>` temporaries.
    - Step B: Explicit `copy(expr)` syntax -> rewrite true snapshot sites -> hard compile errors on implicit COW + retire `zx_weaken`.
3. **Secondary `100x` & Self-Hosting Queues (strictly isolated from P0 lifecycle waves)**:
    - `genz` 1-arg `std:integer`/`std:bytes` intrinsic inlining (`10,656+` wrappers), CLI Zig std unpack (`1.37s`), `execution` `03d` `prepare_request.rx` `~154 MB` transient, and `SH4-1`/`SH-0`.
