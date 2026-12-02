# Codex 委托编排指南（Orchestrator Playbook）

> **生效前提**：仅当 [AGENTS.md](../../AGENTS.md) 中的 `CODEX_DELEGATION=on` 时生效；为 `off` 时本文件与本目录其余 Codex 调度文档均不适用。  
> 配套命令参考见 [SKILL.md](SKILL.md)，所有 Codex 执行者公共红线与 7 步收口清单见 [RULES.md](RULES.md)。

---

## 1. 角色边界与全权委托模式

- **主控（Orchestrator，即当前主会话）**：负责大方向拆解、波次规划与 `--owns` 归属协调、独立合规审计（`audit_wave.py`）、必要时的提示词纠偏，**并由主控亲自执行全部波次收口工作——严禁把波次收口（`wNNN-closeout`）委托给 Codex**。主控亲自承担收口期的 manifest / build 接线核验与集成、静态与 lint 复核、Tier 1 / Tier 2 构建与全部回归测试、三阶段自编译、字节一致性核验、无竞争冷基准测试、构建产物清理与 `.cleanup-keep` 更新、`docs/自举执行计划/` 文档收口（`waves/wave-NNN.md`、`README.md`、`越界写法治理清单.md`、`HANDOFF.md`）、Git 全量提交推送以及会话接力（`relay_goal_session.py`）。编码重构任务仍委托给 Codex worker；仅当主控收口时发现非局部的深水区源码返工，才按需派回定向 Codex 修复任务。
- **执行者（Codex Worker）**：专注端到端完成分派范围内的源码自举迁移、重构与定向修复调试（以及退出前在 `--owns` 范围内自跑 `zig ast-check`、per-file `zxc fmt --write`、`zxc lint` 与 `git diff --check`）；**不再承担波次收口、全量三阶段自编译、冷基准、产物清理及波次文档收口**。
- **模型分档与严格限制**（参数自动读取自 `AGENTS.md` 中的 `CODEX_DELEGATION` / `CODEX_SPEED_TIER` / `CODEX_CONCURRENT`）：
    - 常规执行默认 `gpt-6.2-sol`、`high`、`service_tier` 读取 `CODEX_SPEED_TIER`（当前 `default`）、`--yolo`；
    - 仅高阶思考/深度研究任务（复杂架构、顽固根因定位、算法/论文综合）允许经 `run_codex.sh --research` 或 `-m gpt-6.2-astra` 使用 `gpt-6.2-astra` `high`（保持 `default` 档），且仅做单代理深度研究、由主控调度外部 `gpt-6.2-sol` 落地；**严禁将 `astra` 用于常规编码、机械重构或常规构建回归**；
    - **全模型强制关闭 `multi_agent` 与 `multi_agent_v2`**：无论 `gpt-6.2-sol` 或 `gpt-6.2-astra`，严禁派生 Codex 内置子 agent；
    - 禁用 `--worktree`；强制显式 `export ZXC_RESIDENT_GENERATOR=0`；禁止遗留常驻守护进程/watcher/孤儿进程；保持 Codex 清理定时任务禁用。
- **提示词精简原则**：所有公共执行红线与 `OUTCOME` 返回格式均已沉淀在 [RULES.md](RULES.md)。每次派发只需在启动提示词中注明阅读 `skills/codex-executor/RULES.md`，仅传本次任务差异目标、`--owns` 范围与特殊验收点（优先用 `write_file` 写到 `/tmp/`），严禁重复发送大段公共规则。
- **有限度 Session 复用**：同主题通过 `-t <topic>` 复用，**单个 session 最多复用 1 次（1 次新建 + 最多 1 次 resume = 2 轮）**，达到上限后自动轮换新 session 或显式使用 `--new-session` / `--forget-topic`，避免长上下文消耗过多 token。
- **并发与串行构建隔离**：最大并发槽位数遵循 `AGENTS.md` 中的 `CODEX_CONCURRENT`（当前 `6` 路）+ `--owns` 互不重叠；**并发开发波次（2–6 worker 并行）严禁同时跑全量 `zig build`、全包测试、三阶段自编译或冷基准**（并发阶段仅允许改代码与快速窄范围静态检查）；所有并发 Codex 编码任务结束后，必须在无竞争环境下**由主控亲自串行执行收口验证**。

---

## 2. 本机动态队列 + Append-Only 状态 `.md` 事件推送（额度节流）

派发 Codex worker 统一经 [run_codex_batch.py](scripts/run_codex_batch.py)（优先）或 [run_codex.sh](scripts/run_codex.sh) 执行，内置动态多槽位队列（默认自动读取 `CODEX_CONCURRENT=6`，支持最多 24 个排队任务，任一槽位提前完成本机立刻零延迟补上下一个不冲突任务，消除木桶效应）、本机看门狗与**严格 Append-Only 临时状态 `.md`**（默认 `/tmp/codex-q-.../status.md` 或 `--status-md /tmp/<wave>_queue.md`，只追加新事件行、永不改写旧行）：

1. **实时事件通知模式（需中途观察或动态加单时）**：
    - 先运行 `run_codex_batch.py start ...` 启动有限期队列管理器（队列清空或超 `--max-sec` 自动退出）；
    - 再用后台命令 `run_codex_batch.py wait --queue-dir <DIR> --after-seq <N> --on change|fail-or-done --coalesce-sec 15` 零 token 阻塞等待；
    - 状态变更时 `wait` 立即退出并仅输出 4 行尾部摘要及新增行号范围（`STATUS_MD=... READ_LINES=L1-L2`）；主控用 `read_file(StartLine=L1, EndLine=L2)` **只读新增行**（不破坏前缀缓存），可按需 `enqueue` 补单或继续 `wait --after-seq <NEW_SEQ>`。
2. **整批单次收口模式（简单批或串行收口）**：
    - 直接单条后台 `run_codex_batch.py -C ... --job ...` 运行，整批完成或异常卡死时仅唤醒主控 1 次并输出精简汇总 + `STATUS_MD`。
3. **防卡死看门狗与轮询禁令**：
    - 启动前核查 `manage_task(list)`、`run_codex.sh --list-active` 与残留 `zxc-bootstrap --serve`，同一槽位未退出不得重复派发或盲杀；
    - 合理设置看门狗参数：并发波次 `--stall-sec 900`–`1200` / `--max-sec 2700`，串行全量收口 `--stall-sec 1500` / `--max-sec 5400`；`run_command` 的 `NotificationTimeoutSeconds` 设在对应上限附近（并发 `2400`–`2700`s、串行收口 `3600`–`5400`s）；
    - **严禁为受看门狗托管的 Codex 批次设置 10–15 分钟 `schedule` 定时轮询**，也避免把 4 个并发拆成 4 个独立后台任务错峰反复唤醒；
    - 纯 Codex 编排期减少无意义的 `enter_plan_mode`/`exit_plan_mode` 频繁往返切换，且上下文 >200K 时切勿切换高成本模型（如 Opus）做常规调度。

---

## 3. 按绝对工作量底线与正确方向前置排单及主控验收闭环

1. **整文件清零优先 + 前置倒推排单 + 大步均摊验证成本**：
    - 严禁“把 A.zig 拼进 B.zig”的假删文件配额，同时也**禁止把全部槽位分散到几十个大文件各抽 20 行导致整波 `0` 个 `.zig` 文件彻底退役**；每个并发 worker 启动提示词必须优先锁定 **1–3 个可彻底端到端迁入 RX/ZX 并 `git rm` 物理删除的目标 `.zig` 文件或完整子目录**（同时保留 1 条主攻轨道持续拆解 `analyzer`/`parser`/`uniqueness` 等千行核心大文件）。
    - 在**波次规划与派单时即按 `EFF_RX_ZX >= +1,500`（绝对值防过少底线）、`PROD_ZIG_NET <= -1,000`、`DELETED_PROD_ZIG >= 2` 倒推任务量**（不以 `add/del` 增删比一刀切否决深水区有效迁移；由主控结合各轨道实质迁移内容评估工作量是否充实、方向是否正确，做到既不为了凑多而注水，也不浅尝辄止交付过少）。
2. **禁半途早停与先改后查 + 退出前自格式化**：执行者必须先一次性完成枚举清单中所有无阻塞目标的 RX/ZX 迁移，退出前自跑 `zig ast-check`、per-file `zxc fmt --write` 与 `zxc lint`，不得把简单排版返工留给串行收口。
3. **主控独立审核与分层收口（Tier 1 快验 + 每 5 波 Tier 2 全验）**：
    - 每轮 Codex 产出后及进入串行收口前，**禁止轻信执行者自报 `OUTCOME`**，必须运行 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve` 并抽查 `.zig`/`.rx`/`.zx` diff（禁止粘贴内联 `python3 -c` 审计代码）；
    - **`--wave-gate` 未返回 `AUDIT=PASS POW=PASS` 严禁放行进入收口或提交**；一旦发现违背自举规范或门禁缺口，必须指明具体违规文件、增删行数与原因，持续矫正提示词派回 Codex 返工（遵循单 session 最多复用 1 次，超限轮换新 session）直至复审 100% 合规。
    - **分层验收提速与防误伤隔离**：常规推进波由**主控亲自执行 Tier 1 快验收口**（[RULES.md §3.1](RULES.md#31-tier-1-fast-track-closeout-default-normal-waves-35-min)，3–5 分钟，尽量复用温缓存跑增量 `stage1` 与目标包测试，跳过每波重复的 `stage2`/`stage3`、8 清单 × 3 阶段、3 轮冷基准及无关套件；仅每 5 波里程碑或触及分配器/性能/`<Store>` 运行时/公开 ABI 大改时由**主控亲自执行 Tier 2 全验**）。**禁止把 Tier 1 / Tier 2 收口（`wNNN-closeout`）委托给 Codex**。若收口遇共享推断图的 `type_mismatch: input uses require different concrete types` 报错，严禁顺着报错修改无辜旁观者 `.rx` 文件，必须先按 [RULES.md §2 1-Entry Manifest Isolation Rule](RULES.md) 做单入口隔离定位真因后再修复（必要时派定向 Codex 修复任务）。
4. **一波一会话自动接力**：完成本波串行验收、覆写更新 `docs/自举执行计划/HANDOFF.md`、全量提交推送，并确认工作区干净、无未推送提交、**无活跃 Codex 槽位与 `--serve` 残留**后，立即运行 `python3 skills/codex-executor/scripts/relay_goal_session.py`；核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后本会话立即停止。
