# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 236 = P0 Strict Annotation-Free Lifecycle Model Step B Pilot 3a: replaced fixed 4-arm FIFO `a/b/c/d` in `uniqueness/sites/` with append-only `arm_pool` [`arm_capacity=12`, `arm_frame_budget=192`, kept `enter` in `trace.zx` so `Step` remains pure scalar & `arm_pool` stays exclusive `reserveExclusive`, added ancestor subsumption + 4-arm sliding window fallback in `enter.zx`], added `loop_copy/{resolve_slot_expr,peel_root}.zx` for exact `bad_slot.value` Object/Tuple attribution and multi-level `Field` peeling, bumped `fingerprint` `v98`, added 2 tests in `returns_test.zig`; `FMT_AND_LINT=PASS`, `w236-stage1` `smoke_stage1.py` **`6.48s / 263 MB / 11.05 MB`** [`STAGE1_SMOKE=PASS`]; 4-manifest `ZXC_CHECK_OWNERSHIP=1` total dropped `807 -> 779` [`main 452->435`, `execution 353->342`, `io 0`, `host 2`], `shared_storage` halved **`331 -> 166`**, `materialize.zx` **`11 -> 0`**, `chunks.zx` **`0`**, `walk.zx:28` accurately blames `initial_text`; `test-ownership-contracts` **`120/120`**, `test-stores` **`236/236`**, `test-map-set`/`test-loop-string-copy` green, `compiler` **`380/380`**; Tier 1 wave retains promoted **`w235-stage2`** on `.zig-cache/.cleanup-keep` line 1)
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
        - **`[~]` Step B Pilot 3 (In Progress — Pilot 3a done in Wave 236)**:
            - Pilot 3a (`Wave 236`): Uniqueness `sites/` `arm_pool` (`arm_capacity=12`, `arm_frame_budget=192`, ancestor subsumption + sliding fallback) + `loop_copy` `resolve_slot_expr.zx` / `peel_root.zx` dropped census `807 -> 779`, halved `shared_storage` (`331 -> 166`), eliminated `materialize.zx` (`11 -> 0`), and fixed `Object` field attribution (`walk.zx:28` -> `initial_text`).
            - Pilot 3b (Next): Triage remaining `779` (`retain.zx`, `execute/run.rx`, `match_return.zx`, `normalize_recursive.zx`, false `mutating call`s vs genuine `copy(...)` migrations), migrate verified snapshot sites, then promote implicit COW to hard compile error and retire `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 236 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`)**:
    - `packages/genz/src/analysis/uniqueness/sites/` (`const`, `model`, `enter`, `step`, `trace`, `walk`, `hash_frame`, `same_frame`, `grow_buckets`, `record_frame`, `publish`, `exclusive`): Append-only `arm_pool` replacing 4-slot `a/b/c/d` with ancestor subsumption & 4-arm sliding fallback when `!budget_ok`.
    - `packages/genz/src/analysis/loop_copy/` (`analyze`, `collect_body`, `inspect_expr`, `inspect_call`, new `resolve_slot_expr`, new `peel_root`) & `packages/compiler/src/backends/zig/fingerprint/const.zx` (`"zxc.zig.input.v98"`).
    - `packages/test/tests/ownership/returns_test.zig`: 2 new tests (chained 6-step ternary `list.push`, `Object` slot exact conflict attribution).
- **Verified Smoke, Census & Tests (`w236-stage1`, Tier 1 fast-iteration wave)**:
    - `FMT_AND_LINT=PASS` (19 `.zx` files, all `<= 240` lines).
    - `smoke_stage1.py` (`main.json`): **`wall=6.48s / max_rss=263 MB / bin=11.05 MB`** (`STAGE1_SMOKE=PASS`).
    - `ZXC_CHECK_OWNERSHIP=1`: Total **`779`** (`main 435`, `execution 342`, `io 0`, `host 2`; `-28` vs `807` baseline; `shared_storage` `331 -> 166`; `materialize.zx` `11 -> 0`; `chunks.zx` `0`).
    - Targeted tests (`-Dstage0=w236-stage1`): `test-ownership-contracts` **`120/120`**, `test-stores` **`236/236`**, `test-loop-string-copy`, `test-map-set`, `packages/compiler` **`380/380`** (`test-rx` **`39/39`**, `test` **`341/341`**).

## 3. Next Wave Priority (Wave 237)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3b (Written-Slot False-Positive Audit & Explicit `copy(...)` Migration)**:
    - Inspect why top sources (`genz/analysis/uniqueness/function/prepare/retain.zx` `21`, `genz/analysis/tasks/parallel/execute/run.rx` `21`, `genz/analysis/uniqueness/retain/flow.zx` `18`, `genz/analysis/facts/retain.zx` `16`, `zx/frontend/parser/expressions/grammar/match_return.zx` `14`, `genz/analysis/uniqueness/function/result/retain.zx` `13`) still fire in `779` (`subsequent_ref=483`, `borrowed_input=107`, `shared_storage=166`, `loop_capture=23`): fix any remaining `written` / `mutating call` / dead-post-op false positives (`resolve_slot_expr` inside nested spreads/wrappers or callee read-only fields), and migrate verified genuine snapshot sites (`walk.zx`, `retain.zx`, `run.rx`, etc.) to explicit `copy(...)` or `.omit([...])`/ownership transfer.
