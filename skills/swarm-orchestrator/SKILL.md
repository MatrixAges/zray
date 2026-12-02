---
name: swarm-orchestrator
description: 当 AGENTS.md 中 CODEX_DELEGATION=off 时启用 Antigravity 原生 Swarm 编排：由 Orchestrator 自主调度 3 个使用 hydrogen high 的子执行者协作推进任务。
---

# Swarm 编排指南（`CODEX_DELEGATION=off`）

> **生效前提**：仅当 [AGENTS.md](../../AGENTS.md) 中 `CODEX_DELEGATION=off` 时加载并生效。当 `CODEX_DELEGATION=on` 时，**禁止**读取本文件或调用 `swarm` 工具。

## 1. 强制启动与核心配置

当处于 `CODEX_DELEGATION=off` 且进入多任务或自举波次执行时，**本 Skill 明确指示 Orchestrator（主控）直接调用内置 `swarm` 工具**（即使会话由 `/goal` 或接力启动、未手动输入 `/swarm` 亦然）：

1. **查询模型标识**：先调用 `swarm(action="models", all=true)`，解析 `hydrogen high` 对应的精确模型名称或显示名。
2. **命名与拉起 3 个子执行者**：调用 `swarm(action="title", title="...")` 命名当前 Swarm，并通过 `swarm(action="add", ...)` 拉起 **3 个子执行者（workers）**，模型统一固定为 `hydrogen high`。

## 2. 与 Codex 脚本彻底解耦

- 本 Swarm 流程与 `skills/codex-executor/` 下的 Codex 执行器脚本与规范（`run_codex.sh`、`run_codex_batch.py`、`ORCHESTRATOR.md`、`RULES.md`、`SKILL.md`）**完全无关**。
- 在 Swarm 模式下，**不要**读取上述 Codex 调度文档，也**不要**调用 `run_codex.sh` / `run_codex_batch.py` 或任何 `codex-cli` 队列逻辑。
- 仓库级门禁审计脚本（`audit_wave.py`）与波次会话接力脚本（`relay_goal_session.py`）仍按 `AGENTS.md` 独立使用，与是否启用 Swarm 正交。

## 3. Orchestrator 自主调度权

除“3 个子执行者、使用 `hydrogen high`”外，**具体如何调度完全由 Orchestrator 自主决定**：

- **任务切分与派单方式**：自行决定按职责/目录切片，使用独立命名多次 `add` 或使用 `n` / `tasks` 批量派生。
- **工作区模式**：自行按任务冲突情况选用 `workspace="share"` / `"branch"`（并行修改或构建）或 `"inherit"`（只读/互斥目录）。
- **消息板协同与纠偏**：通过 Swarm 消息板协调 3 个子执行者的进度、答疑、返工与收口节奏。
- **生命周期管理**：自主决定何时使用 `swarm(action="status")` 巡检，以及任务完成后何时 `swarm(action="kill", ...)` 清理 worker。

## 4. 对齐 `AGENTS.md` 的最小安全提醒

- **自包含 `brief`**：Swarm worker 默认以全新上下文启动（除非显式 `fork`），`add` 时须在 `brief` 中写明边界、目标与完成标准。
- **强制非驻留**：所有构建与测试命令（含 worker 内）须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，避免 `zxc-bootstrap --serve` 残留。
- **先落盘再销毁**：对使用 `share` 或 `branch` 工作区的 worker，必须先将其改动合并/落盘到主工作区并验收，再调用 `swarm(action="kill", ...)`（`kill` 会直接删除独立工作区）。
- **主控收口与门禁**：最终集成、构建测试、门禁审计（`audit_wave.py --base HEAD --wave-gate --check-serve`）、`HANDOFF.md` 更新、全量提交推送与会话接力由 Orchestrator 亲自收口。
