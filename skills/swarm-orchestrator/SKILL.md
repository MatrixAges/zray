---
name: swarm-orchestrator
description: 当 AGENTS.md 中 CODEX_DELEGATION=off 且用户显式调用 /swarm 时启用 Antigravity 原生 Swarm 编排（常规关闭 Codex 委托时默认按 AGENTS.md 使用内置 invoke_subagent）：由 Orchestrator 自主调度 2–3 个（上限 3 个）使用 hydrogen high 的子执行者协作推进任务。
---

# Swarm 编排指南（`CODEX_DELEGATION=off`）

> **生效前提**：仅当 [AGENTS.md](../../AGENTS.md) 中 `CODEX_DELEGATION=off` 且用户明确开启 `/swarm` 时加载并生效；常规关闭 Codex 委托时默认按 [AGENTS.md](../../AGENTS.md) 使用内置 `invoke_subagent` 并发子代理。当 `CODEX_DELEGATION=on` 时，**禁止**读取本文件或调用 `swarm` 工具。

## 1. 强制启动与核心配置

当处于 `CODEX_DELEGATION=off` 且进入**分析诊断**或**多任务/自举波次执行**时，**本 Skill 明确指示 Orchestrator（主控）直接调用内置 `swarm` 工具**（即使会话由 `/goal` 或接力启动、未手动输入 `/swarm` 亦然；分析阶段同样应并发拉起 Swarm 分治调研与定位，避免强压主控上下文导致过快压缩）：

1. **查询模型标识**：先调用 `swarm(action="models", all=true)`，解析 `hydrogen high`（`Gemini Hydrogen (High)`）对应的精确模型名称或显示名。
2. **命名与拉起 2–3 个子执行者（上限 3 个）**：调用 `swarm(action="title", title="...")` 命名当前 Swarm，并通过 `swarm(action="add", ...)` 按本波正交轨道数拉起 **2–3 个子执行者（workers，上限 3 个）**，模型统一固定为 `hydrogen high`（既可先做并发分析诊断再继续实现，也可直接按正交 `--owns` 分析+实施）。

## 2. 与 Codex 脚本彻底解耦

- 本 Swarm 流程与 `skills/codex-executor/` 下的 Codex 执行器脚本与规范（`run_codex.sh`、`ORCHESTRATOR.md`、`RULES.md`、`SKILL.md`）**完全无关**。
- 在 Swarm 模式下，**不要**读取上述 Codex 调度文档，也**不要**调用 `run_codex.sh` 或任何 `codex-cli` 调度逻辑。
- 仓库级门禁审计脚本（`audit_wave.py`）与波次会话接力脚本（`relay_goal_session.py`）仍按 `AGENTS.md` 独立使用，与是否启用 Swarm 正交。

## 3. Orchestrator 自主调度权

除“2–3 个子执行者（上限 3 个）、使用 `hydrogen high`”外，**具体如何调度完全由 Orchestrator 自主决定**，并遵循以下 4 条协作约定：

1. **聚焦正交切分与先试点再扩面**：按 **1–2 条（最多 3 条）正交、可独立归因的轨道**切分并钉死严格互斥的文件/目录 `--owns` 边界，严禁多 worker 同时修改同一文件，严禁将 5–6 条跨层轨道或“性能/ABI 回退修复 + 新功能开发”混塞入同一波。**凡涉及 ABI、Facade、布局或性能/RSS 改造，严禁一上来全量修改 100+ 文件再事后救火**：必须先用 **1 个最小代表性切片**（1–2 个模块或 1 个 Facade）端到端实测 `smoke_stage1.py` 确认 RSS/wall/bin 净收益后，再扩面；试点即发生 `RSS > 1.5x` 或 `wall > +3s` 退化时必须立即回退或重设计。
2. **工作区与构建隔离（硬红线）**：**严禁创建或使用任何 Git worktree（禁止 `workspace="share"`、`workspace="branch"` 及 `git worktree add`）**；所有 Swarm worker **必须使用 `workspace="inherit"`**（直接在主工作区协作）；**Swarm worker / 子 agent 一律禁止运行 `zig build`（含 `zig build test` / `zig build-*` / `zxc-bootstrap` / `zxc build`）**，worker 仅在互斥 `--owns` 内改代码并退出前自跑静态检查（`zxc format --write` / `zxc lint` / `zig ast-check` / `git diff --check`），所有 `zig build` 与测试统一交由主 agent（Orchestrator）经 `python3 scripts/run_bounded.py` 串行执行。
3. **集成收口不乒乓**：Swarm 模式下主控在集成阶段遇到少量编译或接口胶水错误可直接快速修复，不套用 Codex 模式的 `edit <= 8` 硬限制，避免为几行改动反复派回 worker 拖慢节奏。
4. **消息板协同与生命周期清零**：通过 Swarm 消息板协调各子执行者的进度、答疑、返工与收口节奏；自主巡检 `swarm(action="status")` 与 `manage_subagents(action="list")`，**每批 worker / `invoke_subagent` 子智能体一旦完成分析或编辑任务即刻调用 `swarm(action="kill", ...)` 或 `manage_subagents(action="kill", ...)` 清理**，严禁长期留存闲置子会话占用上下文与内存；同时严禁在主控或子智能体中对未排除 `.zig-cache/`、`.zxc/`、`zig-out/` 的目录运行全量 `grep -r`/`find`/`du`（统一使用 `git grep` 或带排除规则的 `rg` 限定 `src/`），防止子智能体 OOM/静默崩溃导致父会话 `RUN_STATE_IDLE` 死锁。

## 4. 对齐 `AGENTS.md` 的安全护栏与并发约束

- **自包含 `brief`**：Swarm worker 默认以全新上下文启动（除非显式 `fork`），`add` 时须在 `brief` 中写明互斥 `--owns` 边界、目标、完成标准与本节护栏。
- **强制非驻留**：所有构建与测试命令（含 worker 内）须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，避免 `zxc-bootstrap --serve` 残留。
- **禁止 worktree 与禁止子 agent 运行 `zig build`**：所有 worker 必须使用 `workspace="inherit"`；**严禁任何子 agent / Swarm worker 运行 `zig build`（含 `zig build test` / `zig build-*` / `zxc-bootstrap` / `zxc build`）**，worker 仅在各自严格互斥的 `--owns` 内修改文件并运行 `zxc format --write` / `zxc lint` / `zig ast-check` / `git diff --check`；全部 `zig build` 与测试统一由主 agent（Orchestrator）经 `python3 scripts/run_bounded.py`（全局 `flock` 串行锁 + 默认 8 GB RSS / 2 GB Swap 增量双看门狗）串行执行。
- **防作弊与进程/worktree 清零**：严禁删改或放宽既有测试断言（除非明确规范演进）；收口、提交与接力前，Orchestrator 必须确认已完成所有 `swarm(action="kill", ...)`，且零 `zxc-bootstrap --serve`、零孤儿 `zig`/`maker`/`partition-objects` 构建进程、零多余 Git worktree。
- **主控收口与分阶段门禁**：最终集成、构建测试、带 RSS/墙钟红线的 `smoke_stage1.py`、门禁审计（语言能力/清理/修复波 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，自举删 Zig 波 `audit_wave.py --base HEAD --wave-gate --check-serve`，以及 `check_repo_rules.py --files --base HEAD --check-serve`）、`HANDOFF.md` 更新、全量提交推送与会话接力由 Orchestrator 亲自收口。
- **性能与验证防退化硬原则（4 条铁律）**：
    1. **严禁带病合入与带病刷引导器**：`scripts/smoke_stage1.py` 默认硬门禁（`<= 12s wall` + RSS 历史曲线防爬坡监控，已废除 `1200 MB` 固定上限）不达标绝不提交、绝不刷新固定 `stage2` 引导器，严禁调宽脚本默认阈值或使用 `--allow-perf-regression` / `--skip-rss-curve` 绕过；任何 ABI/布局/代码生成优化若引发时间（`> +3s`）或 RSS 曲线突增/连续爬坡，立即回退或重设计。
    2. **高危 ABI/性能波绝对纯粹**：任何涉及 ABI、内存或性能修复的波次，严禁夹带任何新功能轨道或无关删行任务。
    3. **Tier 1 快验与止损红线**：用户手动开启的 `/goal` 会话不设固定时间、压缩次数或步数硬上限；由 `relay_goal_session.py` 主动创建的接力会话保持单波硬上限 **120 分钟、4 次压缩或 1200 步**。全部构建/测试必带 `-Dgenerated-partitions=4`（未改生成 ABI 时下游复用固定 `stage0` 缓存）；迭代中途严禁反复清缓存重跑 3 阶段全编，严禁连续多波跑 Tier 2，仅在明确关键里程碑且 `stage1` 先通过默认红线后再跑 1 次 Tier 2。**若触及接力会话上限或连续多轮定位仍严重退化且默认门禁仍未通过，严禁继续空转或带病提交源码**：立即 `swarm(action="kill")`、移除全部 `[PROBE]` 探针、将未达标源码归档 `.zig-cache/verification-tmp/` 补丁后干净还原（保留规则文档更新），更新 `HANDOFF.md` 拆分为单点最小试点后停机止损。
    4. **零新增基线红灯**：严禁把新回归归类为“基线既有失败”带病合入。
