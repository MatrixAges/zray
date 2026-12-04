---
name: swarm-orchestrator
description: 当 AGENTS.md 中 CODEX_DELEGATION=off 时启用 Antigravity 原生 Swarm 编排：由 Orchestrator 自主调度 3 个使用 neon medium 的子执行者协作推进任务。
---

# Swarm 编排指南（`CODEX_DELEGATION=off`）

> **生效前提**：仅当 [AGENTS.md](../../AGENTS.md) 中 `CODEX_DELEGATION=off` 时加载并生效。当 `CODEX_DELEGATION=on` 时，**禁止**读取本文件或调用 `swarm` 工具。

## 1. 强制启动与核心配置

当处于 `CODEX_DELEGATION=off` 且进入多任务或自举波次执行时，**本 Skill 明确指示 Orchestrator（主控）直接调用内置 `swarm` 工具**（即使会话由 `/goal` 或接力启动、未手动输入 `/swarm` 亦然）：

1. **查询模型标识**：先调用 `swarm(action="models", all=true)`，解析 `neon medium` 对应的精确模型名称或显示名。
2. **命名与拉起 3 个子执行者**：调用 `swarm(action="title", title="...")` 命名当前 Swarm，并通过 `swarm(action="add", ...)` 拉起 **3 个子执行者（workers）**，模型统一固定为 `neon medium`。

## 2. 与 Codex 脚本彻底解耦

- 本 Swarm 流程与 `skills/codex-executor/` 下的 Codex 执行器脚本与规范（`run_codex.sh`、`ORCHESTRATOR.md`、`RULES.md`、`SKILL.md`）**完全无关**。
- 在 Swarm 模式下，**不要**读取上述 Codex 调度文档，也**不要**调用 `run_codex.sh` 或任何 `codex-cli` 调度逻辑。
- 仓库级门禁审计脚本（`audit_wave.py`）与波次会话接力脚本（`relay_goal_session.py`）仍按 `AGENTS.md` 独立使用，与是否启用 Swarm 正交。

## 3. Orchestrator 自主调度权

在遵守第 4 节“先规划后派单”硬规范的前提下，除“3 个子执行者、使用 `neon medium`”外，**具体如何调度由 Orchestrator 自主决定**（所有代码调研、架构/设计决策与逐步骤执行计划必须在调用 `swarm(action="add", ...)` 之前由 Orchestrator 完成）：

- **任务切分与派单方式**：自行决定按职责/目录切片，使用独立命名多次 `add` 或使用 `n` / `tasks` 批量派生。
- **工作区模式**：自行按任务冲突情况选用 `workspace="share"` / `"branch"`（并行修改或构建）或 `"inherit"`（只读/互斥目录）。
- **消息板协同与纠偏**：通过 Swarm 消息板协调 3 个子执行者的进度、答疑、返工与收口节奏。
- **生命周期管理**：自主决定何时使用 `swarm(action="status")` 巡检，以及任务完成后何时 `swarm(action="kill", ...)` 清理 worker。

## 4. 派单硬规范：先拟定完整执行计划，再唤起子执行者

`neon medium` 子执行者定位为**纯执行者**，不承担方案调研与复杂架构思考。**严禁**把“去调研如何实现 / 自行设计方案 / 自己找要改哪些文件”交给子执行者，也**严禁**只给高层目标或模糊方向就派单。

### 唤起前主控必做

调用 `swarm(action="add", ...)` 之前，Orchestrator 必须先自行完成只读调研并敲定实现细节（如确需大范围只读探索，可先由主控或专用只读 `research` 子 agent 摸清现状，再由主控定案）：读完相关源码、理清调用链与类型契约、敲定所有存在二义性或权衡的设计点（类型、函数签名、数据结构、所有权/零拷贝约束、边缘情况，以及精确的新增/修改/删除文件清单）。

### 每份 `brief` 必须包含的 6 项内容

1. **明确目标与完成标准（Goal & Done Criteria）**：具体要交付的结果、删/改/增边界与可核验的完成条件。
2. **已敲定的设计决策（Fixed Design Decisions）**：数据结构、函数/类型签名、模块边界、所有权/零拷贝约定与边缘情况处理——全部由主控定死，不留给 worker 猜测或发挥。
3. **分步执行计划（Step-by-Step Plan）**：按执行顺序列出每一步的精确文件路径、符号/函数/结构体名称及具体改动内容。
4. **范围边界与禁止事项（Scope & Non-Goals）**：明确禁止修改的文件/目录、禁止引入的越界写法、不顺手重构范围外代码。
5. **已知坑点与规范提醒（Pitfalls & Hygiene）**：主控调研发现的易错点、项目规范（RX/ZX 排版与 lint、`export ZXC_RESIDENT_GENERATOR=0`、工作区隔离注意项等）。
6. **自检命令与阻塞回报条件（Verification & Escalation）**：worker 完工前必跑的具体检查命令（如 `zxc fmt --write` / `zxc lint` / `zig ast-check` / 精准 `zig build test`）及预期结果；并明确要求“若发现代码现状与计划假设不符、遇到未预见冲突或阻塞，**立刻在消息板回报主控等待修订计划，严禁自行修改设计或盲目试错**”。

## 5. 对齐 `AGENTS.md` 的最小安全提醒

- **自包含 `brief`**：Swarm worker 默认以全新上下文启动（除非显式 `fork`），`add` 时须严格按第 4 节交付完整、自包含的执行计划与完成标准。
- **强制非驻留**：所有构建与测试命令（含 worker 内）须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，避免 `zxc-bootstrap --serve` 残留。
- **先落盘再销毁**：对使用 `share` 或 `branch` 工作区的 worker，必须先将其改动合并/落盘到主工作区并验收，再调用 `swarm(action="kill", ...)`（`kill` 会直接删除独立工作区）。
- **主控收口与门禁**：最终集成、构建测试、门禁审计（`audit_wave.py --base HEAD --wave-gate --check-serve`）、`HANDOFF.md` 更新、全量提交推送与会话接力由 Orchestrator 亲自收口。
