---
name: swarm-orchestrator
description: 当 AGENTS.md 中 CODEX_DELEGATION=off 时启用 Antigravity 原生 Swarm 编排：由 Orchestrator 自主调度最多 6 个（按任务正交度动态 3–6 个，常规使用 neon medium）子执行者协作推进高吞吐任务。
---

# Swarm 编排指南（`CODEX_DELEGATION=off`）

> **生效前提**：仅当 [AGENTS.md](../../AGENTS.md) 中 `CODEX_DELEGATION=off` 时加载并生效。当 `CODEX_DELEGATION=on` 时，**禁止**读取本文件或调用 `swarm` 工具。

## 1. 强制启动与核心配置

当处于 `CODEX_DELEGATION=off` 且进入多任务或自举波次执行时，**本 Skill 明确指示 Orchestrator（主控）直接调用内置 `swarm` 工具**（即使会话由 `/goal` 或接力启动、未手动输入 `/swarm` 亦然）：

1. **查询模型标识**：先调用 `swarm(action="models", all=true)`，解析 `neon medium` 对应的精确模型名称或显示名。
2. **命名与拉起最多 6 个子执行者（`SWARM_MAX_CONCURRENT=6`）**：调用 `swarm(action="title", title="...")` 命名当前 Swarm，并通过 `swarm(action="add", ...)` 按本波正交轨道数动态拉起 **3–6 个子执行者（workers，严禁超过 6 个并发）**，常规编码模型统一固定为 `neon medium`（遇到顽固根因或复杂跨轨接口预设计时，可按需单开 1 个高推理辅助定位，但总并发仍 `<= 6`）。

## 2. 与 Codex 脚本彻底解耦

- 本 Swarm 流程与 `skills/codex-executor/` 下的 Codex 执行器脚本与规范（`run_codex.sh`、`ORCHESTRATOR.md`、`RULES.md`、`SKILL.md`）**完全无关**。
- 在 Swarm 模式下，**不要**读取上述 Codex 调度文档，也**不要**调用 `run_codex.sh` 或任何 `codex-cli` 调度逻辑。
- 仓库级门禁审计脚本（`audit_wave.py`）与波次会话接力脚本（`relay_goal_session.py`）仍按 `AGENTS.md` 独立使用，与是否启用 Swarm 正交。

## 3. Orchestrator 自主调度权

除“最多并发 6 个子执行者、常规使用 `neon medium`”外，**具体如何调度完全由 Orchestrator 自主决定**，并遵循以下 5 条高吞吐、零作弊作战协议：

1. **契约先行，并发零撞车**：拉起 3–6 个 worker 前，Orchestrator 必须先钉死跨轨共享的 `.zx` 类型/函数签名契约与严格互斥的文件/目录 `--owns` 边界，严禁多 worker 同时修改同一文件；每个 worker 的 `brief` 必须写明本轨要物理退役的具体 `.zig` 文件/子目录清单与完成标准。
2. **整子系统大步垂直清零**：诊断期按并行组 3–6 轨正交推进（`S4-D4` 聚焦高杠杆原语接入与刷引导器，不做无边界美化重写）；转入自举期后以完整子系统或整目录端到端吸收并 `git rm` 为单位，**单波目标净删 `3,500–5,500` 行生产 Zig**（彻底告别卡着 `-1,000` 及格线挤牙膏，严禁搭临时过渡桥，严禁将 `A.zig` 合并/内联进 `B.zig` 凑删文件数）。
3. **工作区与构建隔离（硬红线）**：**严禁创建或使用任何 Git worktree（禁止 `workspace="share"`、`workspace="branch"` 及 `git worktree add`）**；所有 Swarm worker **必须使用 `workspace="inherit"`**（直接在主工作区协作）；**Swarm worker / 子 agent 一律禁止运行 `zig build`（含 `zig build test` / `zig build-*` / `zxc-bootstrap` / `zxc build`）**，worker 仅在互斥 `--owns` 内改代码并退出前 100% 自跑静态检查（`zxc fmt --write` / `zxc lint` / `zig ast-check` / `git diff --check`），所有 `zig build` 与测试统一交由主 agent（Orchestrator）经 `python3 scripts/run_bounded.py` 串行执行。
4. **流水线预设计（Lookahead）与 15 分钟集成熔断**：Orchestrator 在串行等待 `zig build` / `packages/test` 期间，同步预写下一波 `HANDOFF.md` 切轨方案与共享契约以压缩接力空窗；收口集成期主控直接改源码累计 `<= 8` 次、增量重编 `<= 3` 次、单兵排查 `<= 15` 分钟，超限立即停手拆清根因并派定向 Swarm worker 修复。
5. **消息板协同与生命周期清零**：通过 Swarm 消息板协调各子执行者的进度、答疑、返工与收口节奏；自主巡检 `swarm(action="status")`，任务完成后**必须**及时 `swarm(action="kill", ...)` 清理全部 worker，避免后台续跑或占用内存。

## 4. 对齐 `AGENTS.md` 的安全护栏与并发约束

- **自包含 `brief`**：Swarm worker 默认以全新上下文启动（除非显式 `fork`），`add` 时须在 `brief` 中写明互斥 `--owns` 边界、目标、完成标准与本节护栏。
- **强制非驻留**：所有构建与测试命令（含 worker 内）须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，避免 `zxc-bootstrap --serve` 残留。
- **禁止 worktree 与禁止子 agent 运行 `zig build`**：所有 worker 必须使用 `workspace="inherit"`；**严禁任何子 agent / Swarm worker 运行 `zig build`（含 `zig build test` / `zig build-*` / `zxc-bootstrap` / `zxc build`）**，worker 仅在各自严格互斥的 `--owns` 内修改文件并运行 `zxc fmt --write` / `zxc lint` / `zig ast-check` / `git diff --check`；全部 `zig build` 与测试统一由主 agent（Orchestrator）经 `python3 scripts/run_bounded.py`（全局 `flock` 串行锁 + 12 GB RSS 看门狗）串行执行。
- **防作弊与进程/worktree 清零**：严禁删改或放宽既有测试断言（除非明确规范演进）；收口、提交与接力前，Orchestrator 必须确认已完成所有 `swarm(action="kill", ...)`，且零 `zxc-bootstrap --serve`、零孤儿 `zig`/`maker`/`partition-objects` 构建进程、零多余 Git worktree。
- **主控收口与分阶段门禁**：最终集成、构建测试、门禁审计（诊断期 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，自举期 `audit_wave.py --base HEAD --wave-gate --check-serve`，以及 `check_repo_rules.py --files --base HEAD --check-serve`）、`HANDOFF.md` 更新、全量提交推送与会话接力由 Orchestrator 亲自收口。
