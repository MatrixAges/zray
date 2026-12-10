# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 238 = P0 Strict Annotation-Free Lifecycle Model Step B Pilot 3c: converted 9 read-only `.splice(..., [])[1]` call chains [`source/text`, `construction/hints`, `value/decode`, `body/header`, `objects/split_path`, `control_table/append/copy`, `tagged_union`, `finish`, `object`] to zero-copy `.slice(...)` and decoupled shared empty list bindings in `native_names/step` and `program/control/write/table`; pruned `.zig-cache/.cleanup-keep` to `w235-stage2` and ran `clean_build_artifacts.py --apply` [`+29.12 GiB` freed]; backfilled `docs/perf_rss_100x_diagnosis.md` Section 5 for Waves 235–238; `FMT_AND_LINT=PASS`, `w238-stage1` `smoke_stage1.py` **`7.63s / 260 MB / 11.05 MB`** [`infer+emit+write 5,977 ms`, `STAGE1_SMOKE=PASS`]; 4-manifest `ZXC_CHECK_OWNERSHIP=1` total dropped `675 -> 508` [`main 344->178`, `execution 329->328`, `io 0`, `host 2`; **`-167`** this wave, **`-299 (-37.1%)`** vs `807` baseline; `list.splice 12->2`, `in.source 55->0`, `source 23->0`, `in.context 14->0`]; `packages/compiler` **`380/380`**, `packages/test` **`356/356`** [`test-stores 236/236`, `test-ownership-contracts 120/120`], `packages/cli` **`35/35`**; Tier 1 wave retains promoted **`w235-stage2`** on `.zig-cache/.cleanup-keep` line 1)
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
        - **`[~]` Step B Pilot 3 (In Progress — Pilots 3a–3c done)**:
            - Pilot 3a (`Wave 236`): `arm_pool` ancestor subsumption + sliding fallback and `loop_copy` `resolve_slot_expr` / `peel_root` (`807 -> 779`).
            - Pilot 3b (`Wave 237`): 6 `retain*.zx` migrated to explicit `copy(...)` + 5 ownership/reuse fixes (`init_state`, `walk`, `match_return`, `group`, `publish`) dropped census **`779 -> 675`** (`-132` vs baseline).
            - Pilot 3c (`Wave 238`): 9 read-only `.splice(..., [])[1]` chains switched to zero-copy `.slice(...)` + 2 shared-empty-list cleanups dropped census **`675 -> 508`** (`-167` this wave, **`-299` / `-37.1%`** vs `807` baseline; `main 344 -> 178`, `execution 329 -> 328`).
            - Pilot 3d (Next): Triage remaining `execution`-heavy `mutating call '$in'` (`52`) / `run.rx` (`21`) / `'$in.source'` (`14`) / `'list.writer'` (`10`) alongside top `.zx` hotspots (`normalize_recursive.zx` `10`, `fingerprint/block.zx` `8`, `default_val.zx` `8`, `skolem.zx` `7`, `table.zx` `5`), then drive census toward `0` before promoting implicit COW to hard compile error & retiring `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 238 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`)**:
    - Converted read-only `.splice(..., [])[1]` to `.slice(...)` across `resolving/source/text`, `inference/construction/hints`, `document/value/decode`, `history/body/header`, `objects/split_path`, `control_table/append/copy`, `resolving/tagged_union`, `resolving/finish`, and `resolving/object`.
    - Decoupled shared empty list initializers in `zx/modules/native_names/step` and `rx/analysis/program/control/write/table`.
    - Maintenance: pruned `.zig-cache/.cleanup-keep` to `w235-stage2`, reclaimed `+29.12 GiB` via `clean_build_artifacts.py --apply`, and backfilled `docs/perf_rss_100x_diagnosis.md` Section 5 (Waves 235–238).
- **Verified Smoke, Census & Tests (`w238-stage1`, Tier 1 fast-iteration wave)**:
    - `FMT_AND_LINT=PASS` (11 `.zx` files, all `<= 215` lines), `REPO_RULES=PASS`, `AUDIT=PASS`.
    - `smoke_stage1.py` (`main.json`): **`wall=7.63s / max_rss=260 MB / bin=11.05 MB`** (`infer+emit+write = 5,977 ms`, `STAGE1_SMOKE=PASS`).
    - `ZXC_CHECK_OWNERSHIP=1`: Total **`508`** (`main 178`, `execution 328`, `io 0`, `host 2`; `-167` vs W237, `-299` vs W232 baseline). Top remaining files: `run.rx` (`21`), `normalize_recursive.zx` (`10`), `fingerprint/block.zx` (`8`), `default_val.zx` (`8`), `skolem.zx` (`7`), `table.zx` (`5`), `choice.zx` (`5`), `store/state/build.rx` (`5`), `read/evaluate.zx` (`5`), `object_run.rx` (`5`), `next_action.rx` (`5`).
    - Targeted tests (`-Dstage0=w238-stage1`): `packages/compiler` (`380/380`: `test-rx` **`39/39`**, `test` **`341/341`**), `packages/test` (`356/356`: `test-stores` **`236/236`**, `test-ownership-contracts` **`120/120`**), `packages/cli` (`35/35`: `zx-runtime-tests` **`31/31`**, `zx-store-tests` **`4/4`**).

## 3. Next Wave Priority (Wave 239)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3d (`execution` / `run.rx` Mutating-Call Triage & Batch 3 Cleanup)**:
    - Diagnose why `execution.json` accounts for **`328 / 508` (64.6%)** remaining conflicts — led by `genz/analysis/tasks/parallel/execute/run.rx` (`21`), `mutating call '$in'` (`52`), `'$in.source'` (`14`), `'list.writer'` (`10`), `'$in.writer'` (`8`), and `'writer'` (`5`) — alongside top `.zx` hotspots (`normalize_recursive.zx` `10`, `fingerprint/block.zx` `8`, `default_val.zx` `8`, `skolem.zx` `7`).
    - Decide whether another compiler/uniqueness precision slice (`written` shallow output alias or `.rx` `$in` handling) eliminates 100+ `execution` false positives cleanly, or execute Batch 3 explicit `copy(...)` / state decoupling cleanup.
