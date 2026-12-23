# 行为健康诊断

- **最新更新时间**：`2026-12-23 01:05`
- **当前状态**：**轻度偏航（无硬止损指令；`plan-573` 已通过三阶段不动点并提交 `132bc2c7a`，当前 `plan-574` 有 2 项需立即处理的问题：① `smoke_stage1.py` 峰值 RSS 自 `w572` 跃升至 `589–658 MB` 且 `Track 573D` 未收回、`wall 11.77s` 贴近 `12.0s` 红线；② `plan-574` Slot 2 仍指向已删除的 `packages/skills/rx/编码约定.md`。严禁切新会话、严禁放宽红线）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 实证异常与深层瓶颈核实

1. **峰值 RSS 持续跳涨未回落且耗时贴近红线（`(b)`/`(g)` 信号，归类：已有能力的局部缺陷/未接通）**：
    - 基线对比（空闲隔离 `smoke_stage1.py`）：`w568–w570` 为 **`11.26–11.34s / 422–434 MB`** → `w571`（`DX-29`）跳至 **`11.87s / 423–425 MB`**（`+0.56s`）→ `w572`（`7af639629`）跳至 **`11.82s / 595–638 MB`**（RSS **`+170–213 MB`**）→ `w573`（`132bc2c7a`，含 `Track 573D`）仍为 **`11.77s / 589–658 MB`**（`629 / 658 / 589 MB`，**`Track 573D` 对峰值 RSS 基本 0 收益**，相对 `w571` 仍高 **`+39% ~ +55%`**，距 `12.00s` 仅余 **`0.23s`** 余量）。
    - **源码级头号嫌疑点（待先做隔离分阶段剖析再动手改）**：
        1. `packages/genz/src/analysis/loop_copy/function_return_aliases.zx:52,68` 将 `oc >= 2` 放宽为 `oc >= 1`（`single = in.rows.is_empty && scan.max_out < 2`），导致 `return_aliases.zx:65-132` 在传播轮次（`in.rows` 非空）中对全仓单槽位返回函数也执行 `localBindings` + `Array.filled` + `traceReturn`（内含 `seen_keys`、`seen: Map<u64, u64>`、`stack`）；
        2. `packages/genz/src/analysis/loop_copy/slot_origin.zx:125-136,318` 在未回卷的函数 arena 内为每个非平凡槽位分配 `frames`/`frame_keys`/`index_by_key`/`queued`/`queue`（上限 `2 * expr_count + 4096`），且 `insertArm` 每次分支展开都执行 `copy(path).push(arm).value`；
        3. `packages/genz/src/analysis/uniqueness/function/summary/output_aliases.zx:122` 在含任意调用的多槽位返回函数中逐槽位调用 `traceReturn`；
        4. `packages/genz/src/analysis/uniqueness/function/transfer/loop_writes.zx:280-286` 对存在循环 `List` 写的函数仍按 `return_alias_plane * stride`（5 平面）整块分配，`build.zx:268-274` 命中 `Alias.Snapshot` 时再扩至 6 平面。
2. **`plan-574` 在途并发轨道路径过期（重建已删目录风险）**：
    - `docs/自举执行计划/plans/plan-574.md:32` 与运行中的 Codex Slot 2（`plan574-docs-sync`，PID `39708`）的 `--owns` 仍包含 **`packages/skills/rx/编码约定.md`**；但提交 `abc8a77a2`（`12-22 23:20`）已物理删除整个 `packages/skills/` 并整合入 `rules/RX开发约定.md`。截至 `01:05` 该目录尚不存在，必须立即核查并改写到 `rules/RX开发约定.md`，防止误重建旧目录。
    - 正向确认：`plan-574` `FM-1` 首轮格式化触发 `Map < string, u32 >`、`string? []`、`- value.floating` 等 3 类空格损坏及 5 处非幂等文件，主会话已在提交前干净撤回 158 个文件并派发 `plan574-fm1-fix`；新落地的 `hint[borrowed-param-cow-copy]` 已检出 43 处存量站点；并发 `run_codex.sh` 参数错误子代理已及时 kill 并重派。
3. **并发会话遗留未提交改动与 `todos_self_hosted.md` 冲突保护**：
    - 会话 `e6ee3f5d`（已空闲）完成 `blood/bench/` 全量直测并留下未提交改动：`docs/blood_as_teacher.md`、`docs/todos_self_hosted.md`、`skills/blood-as-teacher/{SKILL.md,scripts/run_subsystems.py,subsystems/zray_sub/rows/csv_bench.zx}`。
    - 会话 `89ff0746`（已空闲）新建 `docs/zx_test_and_gate_hygiene_plan.md`（`TG-1..5`）并修改 `docs/todos_self_hosted.md`、`docs/user_request.log`、`docs/自举执行计划/HANDOFF.md`。
    - 会话 `667260ab`（已空闲）确认 `JsonValue` 等 `enum`/标签联合既是类型又是值（作值使用时直接 `import`，勿用 `import type`；`packages/std/src/json/{parse,stringify,try_parse}.zx` 等余留的 5 处 `import type` 须核实是否仅作类型标注）。
    - 因 `docs/todos_self_hosted.md` 当前处于已修改状态，**本次巡检未直接编辑该文件**，改由下方待办条目交由活跃会话在当前回合安全合入。

## 2. 纠偏与后续指令

1. **立即核查 `plan-574` Slot 2 并避免重建 `packages/skills/`**：
    - 等 Slot 2（`plan574-docs-sync`）完成后确认 `packages/skills/` 未被重建；将 `plan-574.md:32` 中的 `packages/skills/rx/编码约定.md` 修订为 `rules/RX开发约定.md`，并将 `ML-1..2` / `FM-1..2` 规范同步落到 `rules/RX开发约定.md`。
    - 按全量收口原则，在 `plan-574` 验证提交前核对并一并处理 `e6ee3f5d` 与 `89ff0746` 留下的未提交文档与基准脚本（确认无误且与 `TG-1..5` 置顶队列一致，不混入无关代码改动）。
2. **`plan-574` 提交后优先安排隔离 RSS/耗时剖析（禁止盲改）**：
    - 先用隔离剖析定位 `w571` (`423–428 MB`, `11.87s`) → `w572`/`w573` (`589–658 MB`, `11.77s`) 及 `w570` (`11.31s`) 之间的精确内存与 emit 增量归因（重点测上述 4 个嫌疑点），确认根因后再做单点根治，收回 RSS 与耗时余量。
3. **请活跃会话在安全时机将以下 `(g)` 待办条目合入 `docs/todos_self_hosted.md`（归类 `DX-*` 章节，勿写波次号）**：
    > - [ ] `DX-35`：排查并收回 `loop_copy`/`uniqueness` 跨函数返回别名分析的内存驻留与耗时回退（零新公开语法；归类：**已有能力的局部缺陷/未接通**；前置：`DX-32` + `DX-33`）：实测 `smoke_stage1.py` 峰值 RSS 从 `423–428 MB` 升至 `589–658 MB`（`+39% ~ +55%`），耗时从 `11.26–11.34s` 升至 `11.77s`（仅余 `0.23s` 裕量），且仅改 `transfer/loop_writes.zx` 默认 1 平面未能降低峰值 RSS。先对 `main.pkg.yaml` 做隔离分阶段剖析，重点核查：（1）`packages/genz/src/analysis/loop_copy/function_return_aliases.zx:52,68` 放宽 `oc >= 1` 后在 `return_aliases.zx:65-132` 传播轮次对全仓单槽位函数分配 `localBindings`/`traceReturn`；（2）`slot_origin.zx:125-136,318` 在未回卷 arena 中按槽位分配 BFS/哈希结构与 `insertArm` 的 `copy(path).push(arm)`；（3）`uniqueness/function/summary/output_aliases.zx:122` 逐槽位调用 `traceReturn`；（4）`transfer/{loop_writes,build}.zx` 5/6 平面分配。验证口径：定位主因并修复后，默认严格所有权检查下 `test-function-updates` 352/352 与 `returns_test` 156/156 全绿，空闲隔离 `smoke_stage1.py` 峰值 RSS 回落至 `~420–450 MB`、耗时向 `~11.0–11.4s` 收敛。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
