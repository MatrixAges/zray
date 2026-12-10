# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 237 = P0 Strict Annotation-Free Lifecycle Model Step B Pilot 3b: migrated 6 legacy `<empty>.concat(x)[0]` `retain*.zx` modules [`uniqueness/function/prepare/retain`, `uniqueness/retain/flow`, `facts/retain`, `uniqueness/function/result/retain`, `facts/retain_summary`, `uniqueness/renewals/retain`] to explicit `copy(...)`, fixed 5 ownership/reuse sites [`order/walk/init_state`, `rx/path_segments/walk`, `grammar/match_return`, `error_effects/functions/group`, `execution/legacy/publish`]; `FMT_AND_LINT=PASS`, `w237-stage1` `smoke_stage1.py` **`6.58s / 260 MB / 11.03 MB`** [`STAGE1_SMOKE=PASS`]; 4-manifest `ZXC_CHECK_OWNERSHIP=1` total dropped `779 -> 675` [`main 435->344`, `execution 342->329`, `io 0`, `host 2`; **`-104`** this wave, **`-132`** vs `807` baseline], all 11 edited files now **`0`** conflicts, `list.concat` down to **`10`** repo-wide; `packages/test` `test-stores` **`236/236`** & `test-ownership-contracts` **`120/120`**, `packages/compiler` **`380/380`**, `packages/cli` **`35/35`**; Tier 1 wave retains promoted **`w235-stage2`** on `.zig-cache/.cleanup-keep` line 1)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB` / `11,568,496 B`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- **`docs/zx_namespace_consolidation_plan.md` (Phase 1 & Phase 2 Complete; Phase 3 Optional/Deferred)**:
    - **`[x]` Phase 1 / Tier 1A (Wave 233)** & **`[x]` Phase 1 / Tier 1B (Wave 234)**: Top-level runtime `zx.*` namespace & `<3-char>_<8-b36>` hashed artifact naming.
    - **`[x]` Phase 2 (Wave 235)**: Store `Request.zx` & `Adapter.zx` internal protocol consolidation.
    - **`[ ]` Phase 3 (Optional / Deferred)**: Tier 3a (`@"zx.constants"` -> `zx.constants`) & Tier 3b file-private helpers.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])`)**
        - **`[x]` Mechanism 4 (Step B Pilot 2 / Wave 231 + Wave 232 CLI/census wiring)**: `compiler.loop_copy.analyzeOwnershipConflicts`/`formatConflict`, `zxc check --check-ownership`, and `ZXC_CHECK_OWNERSHIP=1|strict`.
        - **`[ ]` Mechanism 3 (Step A Pilots 3a–3c done; Pilot 3d remaining `ListOperation` loop temporaries)**.
        - **`[~]` Step B Pilot 3 (In Progress — Pilots 3a–3b done)**:
            - Pilot 3a (`Wave 236`): `arm_pool` ancestor subsumption + sliding fallback and `loop_copy` `resolve_slot_expr` / `peel_root` (`807 -> 779`).
            - Pilot 3b (`Wave 237`): 6 `retain*.zx` migrated to explicit `copy(...)` + 5 ownership/reuse fixes (`init_state`, `walk`, `match_return`, `group`, `publish`) dropped census **`779 -> 675`** (`-132` vs baseline, all 11 edited files now `0`).
            - Pilot 3c (Next): Diagnose remaining top hotspots (`run.rx` `21`, `normalize_recursive.zx` `10`, `native_names/step.zx` `9`, `hints/direct.zx` `8`, `default_val.zx` `8`, `fingerprint/block.zx` `8`, `projections/special.zx` `7`, `skolem.zx` `7`) — especially why `.rx` callers fire `mutating call on '$in.*'` — then complete explicit `copy(...)` migration before promoting implicit COW to hard compile error & retiring `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 237 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`)**:
    - 6 `retain*.zx` (`uniqueness/function/prepare/retain`, `uniqueness/retain/flow`, `facts/retain`, `uniqueness/function/result/retain`, `facts/retain_summary`, `uniqueness/renewals/retain`): Replaced 77 legacy `<empty>.concat(x)[0]` clones with explicit `copy(...)` and removed stale slice vars/imports.
    - 5 targeted cleanups (`uniqueness/order/walk/init_state`, `rx/path_segments/walk`, `parser/expressions/grammar/match_return`, `error_effects/functions/group`, `project/execution/legacy/publish`).
- **Verified Smoke, Census & Tests (`w237-stage1`, Tier 1 fast-iteration wave)**:
    - `FMT_AND_LINT=PASS` (11 `.zx` files, all `<= 203` lines).
    - `smoke_stage1.py` (`main.json`): **`wall=6.58s / max_rss=260 MB / bin=11.03 MB`** (`STAGE1_SMOKE=PASS`).
    - `ZXC_CHECK_OWNERSHIP=1`: Total **`675`** (`main 344`, `execution 329`, `io 0`, `host 2`; `-104` vs W236, `-132` vs W232 baseline; all 11 edited files = `0`).
    - Targeted tests (`-Dstage0=w237-stage1`): `packages/test` (`356/356`: `test-stores` **`236/236`**, `test-ownership-contracts` **`120/120`**), `packages/compiler` (`380/380`: `test-rx` **`39/39`**, `test` **`341/341`**), `packages/cli` (`35/35`).

## 3. Next Wave Priority (Wave 238)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3c (`run.rx` / `.rx` Mutating-Call Triage & Batch 2 Explicit `copy(...)` Cleanup)**:
    - Inspect why `genz/analysis/tasks/parallel/execute/run.rx` (`21`) and peer `.rx` orchestrators (`object_run.rx`, `store/state/build.rx`, `next_action.rx`) report `mutating call on '$in.*'` (`585` of remaining `675` conflicts are `mutating call`) alongside top `.zx` hotspots (`normalize_recursive.zx`, `native_names/step.zx`, `fingerprint/block.zx`, `default_val.zx`, `skolem.zx`), tightening any remaining `.rx` / callee-slot false positives and explicitly migrating genuine copies.
