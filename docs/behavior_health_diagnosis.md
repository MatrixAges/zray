# 行为健康诊断

- **最新更新时间**：`2026-12-22 09:05`
- **当前状态**：**轻度过程与能力偏航提醒（无需止损，继续完成当前 Round 12 验证收口；勿切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上次指令落实与当前进展确认

- `06:38` 指令已 100% 落实：`11:30Z` 起全部 14 次 `invoke_subagent` 均显式传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 且首部要求先读根目录 `SKILL.md`；已完成的 13 个子代理均已即时清理，当前仅 `b37f824d` 仍在运行。
- `ZC-1..4` 与 `DX-25` 已通过三阶段逐字节不动点并提交推送（`a66c4da0e`，`13.81 MB`，空闲均值 `10.04s`、`435–436 MB`）。
- 恢复后的 `plan-564.md` 未空转：耗时由 `21.42s -> 13.97s (-7.45s) -> 13.14s (-0.83s)`，峰值 RSS 稳在 `434–435 MB`，`Debug` 8 MB 栈溢出已消除（`test-zc-zero-copy` 19/21 PASS），第 12 轮正靶向最后 `+1.14s` 与 2 条新断言。

## 2. 本轮发现的轻度偏航与即刻提醒

1. **提交前清理 3 个 `UU` 未合并索引文件**：
    - `packages/genz/src/analysis/expressions/{evaluate/read_request,read/dispatch,read/evaluate}.zx` 正文已无冲突标记，但仍处于 Git stage 1/2/3 `UU` 状态；提交前须先执行 `git add` 清空未合并索引。
2. **工具纪律与看门狗**：
    - 子代理 `b37f824d` 在 `packages/test/` 裸跑了未排除缓存的 `grep -rn`（`task-418`，当前系统未见残留活跃进程）；后续派发子代理提示词须提醒源码检索用 `git grep`。
    - `12:00Z` 以来主控仅挂载 1 次 `schedule(DurationSeconds=300, TimerCondition="any")`；后续等待子代理或长耗时后台命令时请同步挂载防停摆定时检查。
3. **计划文档与提交边界（无需回滚当前成果）**：
    - 请顺手修正 `plan-564.md:12` 中过时的 `Model="Gemini Helium (High)"` 描述。
    - 当前 Round 10–12 在 `plan-564.md` 工作树内混入了部分 `genz` 通用优化（`statements/traversal/execute`、`state/borrowing`、`object_update`）；本批直接验收并在 `wave-566.md` 如实分项列明即可，后续严格按 `AR-31` 将通用编译器修复与业务迁移分笔提交。
4. **已排入待办的底层能力项（勿继续在业务侧绕开）**：
    - 已在 [docs/todos_self_hosted.md](todos_self_hosted.md) 新增 `DX-26` 并补强 `AR-8`：（1）`.omit(...)`/`.pick(...)`（`packages/genz/src/analysis/` 356 文件 / 494 处）只读传参仍经 `selection/{lower,build}.zx` 复制整块结构体，需在 `genz` 或 IR 阶段做零拷贝下推；（2）表达式级 `Match`/`UnionMatch` 分支内 `state_reference_N` 未走 `next_action.rx:78`/`close_scope.zx:21-44` 的 `reference_base` 块级收口，迫使业务层将 `return match` 手改回语句级 `switch`。Round 12 完成后若仍出现同类 `.omit` 或 `return match` 槽位热点，直接按 `DX-26` 独立修底座。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
