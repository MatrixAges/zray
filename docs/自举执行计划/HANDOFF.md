# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 240 = P0 Strict Annotation-Free Lifecycle Model Step B Pilot 3e: cleaned 13 `.zx` files across `fingerprint`, `commands`, `contracts`, `visit_input`, `keys`, `plan`, `map_runtime`/`arena_runtime` `wrapper`, `choice`, `shell_commit`, and `normalize_recursive` — plus deferred `arena/parameters.zx` after isolating an OOM allocation-failure SEGV in `zx-integration-tests`; `w240-stage1` `smoke_stage1.py` **`7.11s / 261 MB / 11.03 MB`** [`STAGE1_SMOKE=PASS`, Run 1 `7.89s / 260 MB`]; 4-manifest `ZXC_CHECK_OWNERSHIP=1` total dropped `373 -> 325` [`main 150->114`, `execution 221->211`, `io 0`, `host 2->0`; **`-48`** this wave, **`-482 (-59.7%)`** vs `807` baseline; `list.concat 10->0`, `list.sort 2->0`, `list.splice 2->0`]; `packages/compiler` **`380/380`**, `packages/test` **`358/358`** [`ownership-contracts 122/122`, `store-transactions 236/236`], `packages/cli` **`35/35`**; Tier 1 wave retains promoted **`w235-stage2`** on `.zig-cache/.cleanup-keep` line 1)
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
        - **`[~]` Step B Pilot 3 (In Progress — Pilots 3a–3e done, `-59.7%` from baseline)**:
            - Pilot 3a (`Wave 236`): `arm_pool` ancestor subsumption + sliding fallback and `loop_copy` `resolve_slot_expr` / `peel_root` (`807 -> 779`).
            - Pilot 3b (`Wave 237`): 6 `retain*.zx` migrated to explicit `copy(...)` + 5 ownership/reuse fixes (`init_state`, `walk`, `match_return`, `group`, `publish`) dropped census **`779 -> 675`** (`-132` vs baseline).
            - Pilot 3c (`Wave 238`): 9 read-only `.splice(..., [])[1]` chains switched to zero-copy `.slice(...)` + 2 shared-empty-list cleanups dropped census **`675 -> 508`** (`-299` vs baseline).
            - Pilot 3d (`Wave 239`): Canonical container `listType` matching on `!in.context.contents` (`written`) call flow in `uniqueness/flow/body/invocation.zx` dropped census **`508 -> 373`** (`-135` this wave, `-434` vs `807` baseline).
            - Pilot 3e (`Wave 240`): Cleaned 13 `.zx` files (`fingerprint/{block,write_step}`, `commands`, `contracts/{render,initial}`, `visit_input`, `keys`, `plan`, `{map,arena}_runtime/wrapper`, `choice`, `shell_commit`, `normalize_recursive`), driving `host -> 0`, `list.{concat,sort,splice} -> 0`, and total **`373 -> 325`** (`-48`, **`-482` / `-59.7%`** vs `807` baseline). Reverted `arena/parameters.zx` after isolating an OOM allocation-failure SEGV (`0x1034c76f9`).
            - Pilot 3f (Next): Clean remaining top hotspots (`default_val.zx` `8`, `skolem.zx` `7`, `table.zx` `5`, `scan.zx` `4`, `expression_shape.zx` `4`, `object_open.zx` `4`, `binary.zx` `4+4`, `step_iter.zx` `4`, `statements.zx` `3`), triage `.rx` `$in` / `next_action.rx` / `run.rx` / `object_run.rx` (`25` `mutating call '$in'`), and investigate the `arena/parameters.zx` OOM failure SEGV (`test-store-reclamation` / `zx-integration-tests`), then drive census to `0` before promoting implicit COW to hard compile error & retiring `zx_weaken`.
    - **Queued Feature Plans Registered in `docs/todos_self_hosted.md`** (start only after P0 Step B finishes): `docs/zx_ergonomics_and_builtin_properties_plan.md` & `docs/zx_integer_widening_plan.md`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 240 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`, 13 `.zx` files — 12 edited + 1 new `write_step.zx`)**:
    - Extracted `packages/core/src/ir/fingerprint/write_step.zx` (48L) from `block.zx` so optional fingerprint writes stay within `arm_frame_budget`.
    - Migrated explicit `copy(...)`, direct `state.out` chaining, scalar offset tracking in `{map,arena}_runtime/.../wrapper.zx`, branch splitting in `choice.zx`, inline state copy in `shell_commit.zx`, and `normalize_recursive.zx` alias cleanup (`visit_input.zx`, `commands.zx`, `contracts/{render,initial}.zx`, `keys.zx`, `plan.zx`). All 13 modified/added files reached `0` ownership conflicts.
    - Isolated `packages/genz/src/analysis/entry/public/arena/parameters.zx` (`4` conflicts) as the sole trigger of an OOM allocation-failure SEGV (`0x1034c76f9` in `style.format_test.test.integration: compilation frees all allocations at every failure point`) and reverted it to `HEAD` for dedicated follow-up diagnosis.
- **Verified Smoke, Census & Tests (`w240-stage1`, Tier 1 fast-iteration wave)**:
    - `REPO_RULES=PASS`, `AUDIT=PASS` (`EFF_RX_ZX=+27`, `unref=0`, `micro_wrap=0`).
    - `smoke_stage1.py` (`main.json`): Run 1 **`7.89s / 260 MB / 11.03 MB`**, Run 2 **`7.11s / 261 MB / 11.03 MB`** (`STAGE1_SMOKE=PASS`).
    - `ZXC_CHECK_OWNERSHIP=1`: Total **`325`** (`main 114`, `execution 211`, `io 0`, `host 0`; `-48` vs W239, `-482` vs `807` baseline). OPS: `mutating call 282`, `list.push 30`, `list update 9`, `list.pop 4` (`list.{concat,sort,splice} -> 0`). Reasons: `subsequent_ref 193`, `shared_storage 75`, `borrowed_input 49`, `loop_capture 8`.
    - Targeted tests (`-Dstage0=w240-stage1`): `packages/compiler` (**`380/380`**), `packages/test` (`ownership-contracts` **`122/122`**, `store-transactions` **`236/236`** -> **`358/358`**), `packages/cli` (**`35/35`**: `zx-runtime-tests 31/31`, `zx-store-tests 4/4`).

## 3. Next Wave Priority (Wave 241)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3f (Remaining `.zx` Hotspots + `.rx` `$in` Flow Analysis + `arena/parameters.zx` OOM Triage)**:
    - Clean top remaining `.zx` files (`default_val.zx` `8`, `skolem.zx` `7`, `table.zx` `5`, `scan.zx` `4`, `expression_shape.zx` `4`, `object_open.zx` `4`, `binary.zx` `4+4`, `step_iter.zx` `4`, `statements.zx` `3`) via explicit `copy(...)`, direct field updates, and dead alias removal.
    - Inspect the remaining `25` `mutating call '$in'` sites concentrated in RX (`run.rx` `7`, `object_run.rx` `5`, `next_action.rx` `5`, `construct_type.rx` `4`, `analyze_module.rx` `4`, `advance.rx` `4`, `fulfill_call_body.rx` `4`) to see whether an RX emitter / `uniqueness` precision rule or targeted `.rx`/`.zx` refactor clears the majority cleanly.
    - Root-cause the `arena/parameters.zx` `copy(parameters.*).with(0, ...)` OOM SEGV (`0x1034c76f9`) separately without mixing it into speculative batches.

## 4. 后续排期 / Next Stage Queue

- **`docs/zx_ergonomics_and_builtin_properties_plan.md`**（ZX/RX 表达力优化、零成本内建快捷属性、灵活换行、`zxc lint` 快捷属性检测与全仓存量改造 — **严禁在当前 ABI/Ownership/性能波中提前夹带本方案新功能，必须待当前计划全部完成并验收收口后立即完整阅读该方案并严格按分波顺序顺延推进**）：
    - **Wave A（零新 IR 核心波）**：实现二元组 `.value`/`.part`、数组/字符串/元组 `.first`~`.sixth`/`.last`/`.last(n)`（默认方案 A：1-based 倒数单元素 `T?`）、`pick`/`omit` 连续参数兼容期、零新 IR 核心快捷属性（含 `.isNull`/`.isNotNull` 流敏感收窄），以及 E5 函数参数/对象/数组灵活换行规则（单项不换行、`≤3` 项且不超 90 列不换行、`≥4` 项纵向多行；注意 `tag_input.zx` 的 XML 标签多行标记迁移）。
    - **Wave B（内建一元原语波 + 晋升引导器）**：引入统一内建一元原语补齐剩余零成本属性（`.toU64`/`.tryU32`/位指令/浮点数学/字符串 `.bytes`/`.trimmed`/`.isBlank`/枚举 `.ordinal`/`.name` 等），过 `smoke_stage1.py` 默认红线并执行 Tier 2 三阶段固定点自编译，晋升新 `stage2` 引导器作为 `stage0`。
    - **Wave C（`pick`/`omit` 收口 + E6 快捷属性 Lint 上线 + 规范更新）**：基于新 `stage0` 完成全仓 `.pick([...])`/`.omit([...])` 连续参数切换并移除旧数组兼容，落地 E6 语法级 + 语义级快捷属性 lint 检测规则（严守零误报边界），同步更新 `packages/skills/rx/编码约定.md`、`rules/RX开发约定.md`、`rules/代码规范.md`。
    - **Wave D1 / D2（全仓存量代码分包改造 + 默认硬门禁清零）**：分包改造现有源码使用新快捷属性、清理多余 `std:*` 导入、统一 `zxc fmt --write` 落地新灵活换行，最终将快捷属性 lint 升为 `zxc lint` 默认硬门禁并全仓清零告警。
    - 全程遵守 `WAY.md` 先试点再扩面与 `AGENTS.md` 全部验收门禁（`smoke_stage1.py`、`audit_wave.py`、`check_repo_rules.py`、相关测试套件与交接文档同步更新）。
- **`docs/zx_integer_widening_plan.md`**（ZX 整数无损隐式拓宽：`u8/u16/u32 → u64`、`u32/i32 → i64` 等在 coercion 位置与二元运算中自动拓宽，新增单一 `UnaryOperator.Widen` + genz 结构化 `@as` 生成，类型驱动 `redundant-widen` 语义 lint 清理存量约 5,800 处 `integers.widen*` 并最终退役 `std:integer` 拓宽函数；变窄保持显式 `integers.narrow*` — 已登记至 `todos_self_hosted.md`「语言能力补齐专项」，**由 `/goal` 主控按该方案 §6/§7 自行排期**）：
    - **排期建议**：当前 P0 Step B 收口 → ergonomics Wave A → 本方案 Phase 1 试点 + Phase 2 二元统一（两个 Tier 1 功能波）→ 与 ergonomics Wave B **合并同一次 Tier 2** 晋升新 `stage0` → ergonomics Wave C → 本方案语义 lint + 分包存量清理与 ergonomics Wave D1/D2 同步推进。
    - **启动前须先修订** `docs/zx_ergonomics_and_builtin_properties_plan.md` 中被本方案取代的条目（`.toU64`/`.toI64`、`IntWiden*`、`integers.widen*` → `.toU64` 存量改造，详见本方案 §7）。
    - **硬约束**：新 `stage0` 晋升前自举源码（`compiler`/`genz`/`core`/`lint`/`cli`）严禁使用隐式拓宽；存量清理严禁正则硬删（算术内部 `widen` 改变运算位宽，须由类型驱动判定）；严禁与 P0 Ownership / ABI / 性能波混入同一未提交工作树。
