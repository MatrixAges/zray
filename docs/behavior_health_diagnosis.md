# 行为健康诊断

- **最新更新时间**：`2026-12-22 23:06`
- **当前状态**：**轻度偏航（无硬止损指令；`plan-572` 已连续约 2.5 小时未提交并经历 ≥6 轮 3 阶段重编，多轮 `smoke_stage1.py` 越过 `12.0s` 红线且峰值 RSS 飙至 `624–701 MB`；当前会话已精准定位 `loop_writes.zx:mark()`、`slot_origin.zx` 与嵌套循环 `2/352` 根因并正在收口修复，请完成本轮修复与全量验证后及时提交，严禁切新会话、严禁放宽红线）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 实证异常与深层瓶颈核实

1. **多轮重编耗时/内存越线且约 2.5 小时未提交（`(b)`/`(d)` 信号）**：
    - `32cd3d9ba` 提交于 `20:35`，截至 `23:03` 仍未提交；近 2 小时内 `w572` 连续触发多轮 `smoke_stage1.py` 波动或越线：`12.06s / 611MB`、`13.06s / 511MB`、`12.26s / 609MB`、`12.27s / 701MB`、`11.76–11.77s / 608–642MB`、`12.41–12.51s / 611–624MB`、`12.46s / 657MB`（对照 `w571` 同机基线 `11.86–11.95s / 428–429MB`）。
    - **已确认积极进展**：会话已遵循 `21:08` 诊断，严守默认严格所有权检查（仅在隔离定位探针中临时用 `ZXC_CHECK_OWNERSHIP=0`）、未放宽 `12.0s / 1200MB` 红线、已修复 `trace_return.zx:171` 超步数 fail-closed（`Alias.Direct`）与 `slot_origin.zx` 全局 DAG 记忆化，并在 `23:03` 定位到 `+180–200 MB` RSS（`loop_writes.zx:mark`）、`+490ms`（`slot_origin.zx:99`）及最后 `2/352` 嵌套循环失败的准确根因，已派发 `plan572-final-352-rss` 修复。
2. **新增 `(g)` 深层根因：私有辅助函数接收切片参数并调用 `.with(...)` 隐式整表拷贝（归类：已有能力的局部缺陷/未接通 + 诊断盲区）**：
    - 源码核实 `packages/genz/src/analysis/` 中 `callThread` 仅用于模块导出函数（`packages/genz/src/analysis/functions/requests/const.zx:17`），**没有**针对同文件私有辅助函数的唯一所有权/原地参数降级。
    - 一旦开发者按自然可读风格抽取如 `packages/genz/src/analysis/uniqueness/function/transfer/loop_writes.zx:123`（`function mark(words: u64[], start: u64, bit: u64): u64[]`）的 5 行辅助函数并调 `words.with(...)`，`words` 默认按 `*const` 只读借用，导致每次调用 `s.transfers = mark(s.transfers, ...)` 静默整表分配与拷贝（单点引发 `+180–210 MB` RSS 与 `+500ms` emit）。
    - 扫描 `packages/{genz,compiler}/src` 已检出 **15 处**同类“私有辅助函数接收切片参数并调用 `.with(...)`”写法，含 `packages/genz/src/analysis/uniqueness/sites/reduce/split.zx:173`（`insertCut`）、`packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx:102`（`markTxnSym`）、`packages/genz/src/analysis/expressions/driver/plan/apply_buffered_ready.zx:54,82`（`appendDecl`/`bumpRead`）等。
3. **两处次要实现与并发文档 hygiene 观察**：
    - `packages/genz/src/zx/render.zig:160,165,177,179` 仍将 `source.len > std.math.maxInt(u32)` 及 `loop_copy_line_offsets` 的任意错误统一映射为 `error.OutOfMemory`，且 `buildLineOffsets`（`162-167`）仍存在临时 `ArenaAllocator` + `allocator.dupe(u32, view)` 双倍拷贝。
    - `packages/genz/src/analysis/loop_copy/slot_origin.zx:185-196` 与 `trace_return.zx:141-155` 存在重复的小数组转 `Map`/`Set` 升级样板（12 行），且 `slot_origin.zx:326` `insertArm` 每次分支展开都执行 `copy(path).push(arm).value`。
    - 同期其他会话（`6ff221b1`、`e6ee3f5d`）已修改工作区内的 `docs/todos_self_hosted.md`、`docs/user_request.log`，并新增 `docs/blood_as_teacher.md`、`docs/blood_features.md`、`docs/zx_expression_list_and_match_lint_plan.md`；**本次巡检因 `docs/todos_self_hosted.md` 处于已修改状态，未直接写入该文件，改由下方待办建议交由活跃会话安全合入。**

## 2. 纠偏与后续指令（不打断主线，收口当前修复后安全合入）

1. **完成 `plan-572` 当前修复并尽快验证提交**：
    - 等 `plan572-final-352-rss` 结束后，同步勾选 `docs/自举执行计划/plans/plan-572.md` 中已完成条目，严格在默认所有权检查下跑通 3 阶段冷自编译（`stage2 == stage3` 一致）、`test-function-updates` **352/352**、`returns_test` **156/156**、`dx46` **13/13** 与空闲隔离 3× `smoke_stage1.py`（确认每轮 `<= 12.00s / <= 1200 MB`，RSS 回落至 `~420–440 MB`、耗时向 `~11.2–11.5s` 回落），随后及时提交保住成果；
    - 提交前请按全量收口原则核查 `6ff221b1`/`e6ee3f5d` 留下的未提交文档改动（`docs/todos_self_hosted.md`、`docs/user_request.log` 及 3 份新增 `.md`），确认无误后一并收口（注意新需求中的 `EX-1..3` 公开语法仍须按原清单边界推进，`FM`/`ML`/`BT` 纯工具链/文档项不混入 `plan-572` 代码改动）。
2. **顺手核查 `render.zig` 溢出错误码与双拷贝**：
    - 若本轮不便展开，可在紧随下一轮收口 `render.zig:160,165,177,179` 的精确错误透传与 `buildLineOffsets` 单次分配（不阻塞当前 `plan-572` 晋升）。
3. **请活跃会话在安全时机将以下 `(g)` 待办条目合入 `docs/todos_self_hosted.md`（归类 `DX-*` 章节，勿写波次号）**：
    > - [ ] `DX-34`：补齐同文件私有辅助函数切片参数的唯一/原地降级与 `borrowed-param-cow-copy` 诊断，消除自然抽 helper 触发隐式整表拷贝（零新公开语法，不引入 `mut`/`inout`；归类：**已有能力的局部缺陷/未接通 + 诊断盲区**；前置：`DX-32`）：（1）实证 `packages/genz/src/analysis/` 当前仅对模块导出函数提供 `callThread` 原地透传（`functions/requests/const.zx:17`），私有辅助函数如 `uniqueness/function/transfer/loop_writes.zx:123`（`mark`）接收切片并调 `.with(...)` 时参数默认按 `*const` 只读借用，导致每次调用 `s.x = helper(s.x, ...)` 静默整表分配与拷贝（单点引发 `+180–210 MB` RSS 与 `+500ms` emit），扫描 `packages/{genz,compiler}/src` 共检出 15 处同类写法（含 `sites/reduce/split.zx:173`、`driver/prepare_step.zx:102`、`plan/apply_buffered_ready.zx:54,82`）；（2）在 `packages/genz/src/analysis/` 为同模块私有纯辅助函数在单调用者/唯一传递场景（`s.x = helper(s.x, ...)` 且无返回后逃逸）接通原地切片更新/独占传参降级（或可证明安全时自动展开，严守 Zero copy / Zero runtime / 无硬 `noinline`），并在 `packages/lint/src/semantic/`（或 `loop_copy`）新增对“循环内调用在借用切片参数上执行 `.with()`/`.push()` 的私有函数”的性能提示，同步消除 `slot_origin.zx:185-196` 与 `trace_return.zx:141-155` 重复的小数组转哈希集合升级样板。验证口径：构造在循环内调用私有辅助函数执行 `.with()` 的回归用例，生成 Zig 零整表复制且峰值 RSS 与手动内联对齐；全仓 15 处存量站点免去扭曲手动内联，三阶段自编译与隔离 `smoke_stage1.py` 不回退。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
