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

除“3 个子执行者、使用 `neon medium`”外，**具体如何调度完全由 Orchestrator 自主决定**：

- **任务切分与派单方式**：自行决定按职责/目录切片，使用独立命名多次 `add` 或使用 `n` / `tasks` 批量派生，但必须在 `brief` 中为每个 worker 指定严格互斥的文件/目录边界（`--owns`），严禁多 worker 同时修改同一文件。
- **工作区模式（硬红线）**：**严禁创建或使用任何 Git worktree（禁止 `workspace="share"`、`workspace="branch"` 及 `git worktree add`）**；所有 Swarm worker **必须使用 `workspace="inherit"`**（直接在主工作区协作），并通过严格互斥的目录/文件 `--owns` 防止冲突；**Swarm worker / 子 agent 一律禁止运行 `zig build`（含 `zig build test` / `zig build-*` / `zxc-bootstrap` / `zxc build`）**，worker 仅在互斥 `--owns` 内改代码并运行轻量静态检查（`zxc fmt --write` / `zxc lint` / `zig ast-check` / `git diff --check`），所有 `zig build` 与测试统一交由主 agent（Orchestrator）经 `python3 scripts/run_bounded.py` 串行执行。
- **消息板协同与纠偏**：通过 Swarm 消息板协调 3 个子执行者的进度、答疑、返工与收口节奏。
- **生命周期管理**：自主决定何时使用 `swarm(action="status")` 巡检，任务完成后**必须**及时 `swarm(action="kill", ...)` 清理 worker，避免后台续跑或占用内存。

## 4. 对齐 `AGENTS.md` 的安全护栏与并发约束

- **自包含 `brief`**：Swarm worker 默认以全新上下文启动（除非显式 `fork`），`add` 时须在 `brief` 中写明互斥 `--owns` 边界、目标、完成标准与本节护栏。
- **强制非驻留**：所有构建与测试命令（含 worker 内）须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，避免 `zxc-bootstrap --serve` 残留。
- **禁止 worktree 与禁止子 agent 运行 `zig build`**：所有 worker 必须使用 `workspace="inherit"`；**严禁任何子 agent / Swarm worker 运行 `zig build`（含 `zig build test` / `zig build-*` / `zxc-bootstrap` / `zxc build`）**，worker 仅在各自严格互斥的 `--owns` 内修改文件并运行 `zxc fmt --write` / `zxc lint` / `zig ast-check` / `git diff --check`；全部 `zig build` 与测试统一由主 agent（Orchestrator）经 `python3 scripts/run_bounded.py`（全局 `flock` 串行锁 + 12 GB RSS 看门狗）串行执行。
- **进程与 worktree 清零**：收口、提交与接力前，Orchestrator 必须确认已完成所有 `swarm(action="kill", ...)`，且零 `zxc-bootstrap --serve`、零孤儿 `zig`/`maker`/`partition-objects` 构建进程、零多余 Git worktree（由 `audit_wave.py --base HEAD --wave-gate --check-serve` 与 `check_repo_rules.py --files --base HEAD --check-serve` 强制把守）。
- **主控收口与门禁**：最终集成、构建测试、门禁审计（`audit_wave.py --base HEAD --wave-gate --check-serve`）、`HANDOFF.md` 更新、全量提交推送与会话接力由 Orchestrator 亲自收口。
