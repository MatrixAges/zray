# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 239 = P0 Strict Annotation-Free Lifecycle Model Step B Pilot 3d: added canonical container-type matching via `slots/list_type` on `!in.context.contents` [`written`] call flow in `uniqueness/flow/body/invocation.zx` plus memo v22 / fingerprint v99 and 2 precision/soundness unit tests in `returns_test.zig`; `FMT_AND_LINT=PASS`, `w239-stage1` `smoke_stage1.py` **`6.57s / 261 MB / 11.05 MB`** [`STAGE1_SMOKE=PASS`, cold 1st run `7.70s / 279 MB`] and cold `execution.json` **`7.43s / 334.8 MiB`**; 4-manifest `ZXC_CHECK_OWNERSHIP=1` total dropped `508 -> 373` [`main 178->150`, `execution 328->221`, `io 0`, `host 2`; **`-135`** this wave, **`-434 (-53.8%)`** vs `807` baseline; `run.rx 21->7`, `store/state/build.rx 5->0`, `read/evaluate.zx 5->0`, `'list.writer'/'$in.writer'/'writer' -> 0`]; `packages/test` **`372/372`** [`ownership-contracts 122/122`, `stores 236/236`, `map-set 10/10`, `loop-string-copy 4/4`], `packages/compiler` **`380/380`**, `packages/cli` **`35/35`**; Tier 1 wave retains promoted **`w235-stage2`** on `.zig-cache/.cleanup-keep` line 1)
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
        - **`[~]` Step B Pilot 3 (In Progress — Pilots 3a–3d done, `-53.8%` from baseline)**:
            - Pilot 3a (`Wave 236`): `arm_pool` ancestor subsumption + sliding fallback and `loop_copy` `resolve_slot_expr` / `peel_root` (`807 -> 779`).
            - Pilot 3b (`Wave 237`): 6 `retain*.zx` migrated to explicit `copy(...)` + 5 ownership/reuse fixes (`init_state`, `walk`, `match_return`, `group`, `publish`) dropped census **`779 -> 675`** (`-132` vs baseline).
            - Pilot 3c (`Wave 238`): 9 read-only `.splice(..., [])[1]` chains switched to zero-copy `.slice(...)` + 2 shared-empty-list cleanups dropped census **`675 -> 508`** (`-299` vs baseline).
            - Pilot 3d (`Wave 239`): Canonical container `listType` matching on `!in.context.contents` (`written`) call flow in `uniqueness/flow/body/invocation.zx` dropped census **`508 -> 373`** (`-135` this wave, **`-434` / `-53.8%`** vs `807` baseline; `execution 328 -> 221`, `main 178 -> 150`).
            - Pilot 3e (Next): Clean top `.zx` hotspots (`normalize_recursive.zx` `10`, `fingerprint/block.zx` `8`, `default_val.zx` `8`, `skolem.zx` `7`, `table.zx` `5`, `map_runtime`/`arena_runtime` `wrapper.zx` `4+4`, `choice.zx` `5`) and triage the remaining 25 `mutating call '$in'` (`run.rx` `7`, `object_run.rx` `5`, `next_action.rx` `5`), then drive census to `0` before promoting implicit COW to hard compile error & retiring `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 239 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`)**:
    - `packages/genz/src/analysis/uniqueness/flow/body/invocation.zx`: Matched `listType` between `call_type[in.point.slot]` and `arg_type[arg_slot]` when `!in.context.contents` (`written` pass) and bypassed per-node `expanded` collapse so distinct output slots are checked independently.
    - Bumped `uniqueness/memo/disk/const.zx` -> `"zxc.uniqueness.memo.v22"` and `fingerprint/const.zx` -> `"zxc.zig.input.v99"`.
    - Added 2 regression tests in `packages/test/tests/ownership/returns_test.zig` covering both cross-type non-taint (`u8[][]` vs `u8[]`) and same-type passthrough soundness (`u8[]` -> `u8[]`).
- **Verified Smoke, Census & Tests (`w239-stage1`, Tier 1 fast-iteration wave)**:
    - `FMT_AND_LINT=PASS` (`invocation.zx` `166` lines), `REPO_RULES=PASS`, `AUDIT=PASS`.
    - `smoke_stage1.py` (`main.json`): warm AMFI **`6.57s / 261 MB / 11.05 MB`** (cold 1st run `7.70s / 279 MB`, `STAGE1_SMOKE=PASS`); cold `execution.json` **`7.43s / 334.8 MiB`**.
    - `ZXC_CHECK_OWNERSHIP=1`: Total **`373`** (`main 150`, `execution 221`, `io 0`, `host 2`; `-135` vs W238, `-434` vs `807` baseline). OPS: `mutating call 295`, `list.push 49`, `list update 11`, `list.concat 10`, `list.pop 4`, `list.sort 2`, `list.splice 2`. Reasons: `subsequent_ref 209`, `shared_storage 102`, `borrowed_input 50`, `loop_capture 12`.
    - Targeted tests (`-Dstage0=w239-stage1`): `packages/test` (`ownership-contracts` **`122/122`**, `stores` **`236/236`**, `map-set` **`10/10`**, `loop-string-copy` **`4/4`**), `packages/compiler` (**`380/380`**), `packages/cli` (**`35/35`**).

## 3. Next Wave Priority (Wave 240)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3e (Batch 3 Top `.zx` Cleanup & Remaining `'$in'` / `'list.push'` Triage)**:
    - Clean high-frequency `.zx` hotspots whose causes are already clear (`normalize_recursive.zx` `10`, `fingerprint/block.zx` `8`, `default_val.zx` `8`, `skolem.zx` `7`, `table.zx` `5`, `map_runtime`/`arena_runtime` `wrapper.zx` `4+4`, `choice.zx` `5`, `construct_type.rx` / `scan.zx` / `shell_commit.zx` `4` each) via explicit `copy(...)`, fresh empty-slice bindings, and dead alias removal, and inspect the remaining `25` `mutating call '$in'` / `14` `list.push 'values'` sites (`run.rx` `7`, `object_run.rx` `5`, `next_action.rx` `5`).

## 4. 后续排期 / Next Stage Queue

- **`docs/zx_ergonomics_and_builtin_properties_plan.md`**（ZX/RX 表达力优化、零成本内建快捷属性、灵活换行、`zxc lint` 快捷属性检测与全仓存量改造 — **严禁在当前 ABI/Ownership/性能波中提前夹带本方案新功能，必须待当前计划全部完成并验收收口后立即完整阅读该方案并严格按分波顺序顺延推进**）：
    - **Wave A（零新 IR 核心波）**：实现二元组 `.value`/`.part`、数组/字符串/元组 `.first`~`.sixth`/`.last`/`.last(n)`（默认方案 A：1-based 倒数单元素 `T?`）、`pick`/`omit` 连续参数兼容期、零新 IR 核心快捷属性（含 `.isNull`/`.isNotNull` 流敏感收窄），以及 E5 函数参数/对象/数组灵活换行规则（单项不换行、`≤3` 项且不超 90 列不换行、`≥4` 项纵向多行；注意 `tag_input.zx` 的 XML 标签多行标记迁移）。
    - **Wave B（内建一元原语波 + 晋升引导器）**：引入统一内建一元原语补齐剩余零成本属性（`.toU64`/`.tryU32`/位指令/浮点数学/字符串 `.bytes`/`.trimmed`/`.isBlank`/枚举 `.ordinal`/`.name` 等），过 `smoke_stage1.py` 默认红线并执行 Tier 2 三阶段固定点自编译，晋升新 `stage2` 引导器作为 `stage0`。
    - **Wave C（`pick`/`omit` 收口 + E6 快捷属性 Lint 上线 + 规范更新）**：基于新 `stage0` 完成全仓 `.pick([...])`/`.omit([...])` 连续参数切换并移除旧数组兼容，落地 E6 语法级 + 语义级快捷属性 lint 检测规则（严守零误报边界），同步更新 `packages/skills/rx/编码约定.md`、`rules/RX开发约定.md`、`rules/代码规范.md`。
    - **Wave D1 / D2（全仓存量代码分包改造 + 默认硬门禁清零）**：分包改造现有源码使用新快捷属性、清理多余 `std:*` 导入、统一 `zxc fmt --write` 落地新灵活换行，最终将快捷属性 lint 升为 `zxc lint` 默认硬门禁并全仓清零告警。
    - 全程遵守 `WAY.md` 先试点再扩面与 `AGENTS.md` 全部验收门禁（`smoke_stage1.py`、`audit_wave.py`、`check_repo_rules.py`、相关测试套件与交接文档同步更新）。
