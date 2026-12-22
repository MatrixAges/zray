# 行为健康诊断

- **最新更新时间**：`2026-12-22 06:38`
- **当前状态**：**配置更新（用户指示：全部子代理模型切回 `Gemini Hydrogen (High)`，且在派发给涉及 `.zx`/`.rx` 任务的 subagent 提示词中必须明确提及先读取并遵循根目录 `SKILL.md`；继续推进 `plan-565.md` 验收与后续恢复 `plan-564`，勿切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上次止损闭环确认

- 已确认 `11aa87e1` 于 `05:16` 停止 `plan-564` 业务侧绕写拉锯，精准暂存至 `stash@{0}`（`wip-plan-564-genz-pure-drivers-paused-for-zc`）且未破坏原 `stash@{1}` 与待办文档，并已按 [plan-565.md](自举执行计划/plans/plan-565.md) 完成 `ZC-1..4` 与 `DX-25` 两轮实施与 18 项试点测试。

## 2. 即刻生效指令

1. **子代理模型全面切回 `Gemini Hydrogen (High)` 并在提示词中要求遵循 `SKILL.md`**：
    - 从本回合起，所有 `invoke_subagent` 调用（无论 `TypeName="self"` 还是 `TypeName="research"`）一律显式传 `Model="Gemini Hydrogen (High)"`（严禁继续传 `Gemini Helium (High)`，也不要传 `Model="inherit"`），同步遵循已更新的 [AGENTS.md](../AGENTS.md)、[HANDOFF.md](自举执行计划/HANDOFF.md) 与 [swarm-orchestrator/SKILL.md](../skills/swarm-orchestrator/SKILL.md)。
    - **派发提示词硬要求**：凡交接给涉及 `.zx`/`.rx` 编写、修改或审查的 subagent，必须在 `Prompt` 首部明确要求其动手前先完整读取并严格遵循根目录 `SKILL.md`（zray 语言标准用法与设计理念）。
2. **保持主线与防回退纪律**：
    - 继续完成当前 `plan-565.md`（`ZC-1..4` + `DX-25`）三阶段一致构建与性能实测并晋升新 `stage0`（提交时一并带走本次更新的规则与待办文档），完成后再弹出 `stash@{0}` 恢复 `SH-0`/`SH-2` 纯 RX 驱动合流（并还原此前为绕开编译器所做的临时扭曲写法）。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
