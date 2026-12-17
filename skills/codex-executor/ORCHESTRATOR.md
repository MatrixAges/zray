# Codex 委托编排指南（Orchestrator Playbook）

> **生效前提**：仅当 [AGENTS.md](../../AGENTS.md) 中的 `CODEX_DELEGATION=on` 时生效；为 `off` 时本文件与本目录其余 Codex 调度文档均不适用。  
> 配套命令参考见 [SKILL.md](SKILL.md)，所有 Codex 执行者公共红线与 7 步收口清单见 [RULES.md](RULES.md)。

---

## 1. 角色边界与全权委托模式

- **主控（Orchestrator，即当前主会话）**：负责大方向拆解、波次规划与 `--owns` 归属协调、独立合规审计（`audit_wave.py`）、必要时的提示词纠偏，**并由主控亲自执行全部波次收口工作——严禁把波次收口（`wNNN-closeout`）委托给 Codex**。主控亲自承担收口期的 manifest / build 接线核验与集成、静态与 lint 复核、Tier 1 / Tier 2 构建与全部回归测试、三阶段自编译、字节一致性核验、无竞争冷基准测试、构建产物清理与 `.cleanup-keep` 更新、`docs/自举执行计划/` 文档收口（`waves/wave-NNN.md`、`README.md`、`越界写法治理清单.md`、`HANDOFF.md`）、Git 全量提交推送以及会话接力（`relay_goal_session.py`）。编码重构任务仍委托给 Codex worker；**收口期主控仅允许极少量局部胶水修正（直接 `edit_file`/`write_file` 修改源码累计 `≤ 8` 次、增量 `bootstrap-stage` 重试 `≤ 3` 次、单兵排查 `≤ 15` 分钟），超限必须立即停手并将具体根因拆回定向 Codex 修复任务**；严禁把收口变成无休止的单兵微调或性能追逐循环。
- **执行者（Codex Worker）**：专注端到端完成分派范围内的源码自举迁移、重构与定向修复调试（以及退出前在 `--owns` 范围内自跑 `zig ast-check`、per-file `zxc format --write`、`zxc lint` 与 `git diff --check`）；**不再承担波次收口、全量三阶段自编译、冷基准、产物清理及波次文档收口**。
- **模型分档与严格限制**（参数自动读取自 `AGENTS.md` 中的 `CODEX_DELEGATION` / `CODEX_SPEED_TIER` / `CODEX_CONCURRENT`）：
    - 常规执行默认 `gpt-6.3-astra`、`medium`、`service_tier` 读取 `CODEX_SPEED_TIER`（当前 `default`）、`--yolo`；
    - 仅高阶思考/深度研究任务（复杂架构、顽固根因定位、算法/论文综合）允许经 `run_codex.sh --research` 或 `-m gpt-6.3-astra -e xhigh` 使用 `gpt-6.3-astra` `xhigh`（保持 `default` 档），且仅做单代理深度研究、由主控调度外部 `gpt-6.3-astra` (`medium`) worker 落地；**严禁将 `xhigh` 研究者用于常规编码、机械重构或常规构建回归**；
    - **全模型强制关闭 `multi_agent` 与 `multi_agent_v2`**：无论常规 worker 或 `--research` 研究者（`gpt-6.3-astra`），严禁派生 Codex 内置子 agent；
    - 禁用 `--worktree`；强制显式 `export ZXC_RESIDENT_GENERATOR=0`；禁止遗留常驻守护进程/watcher/孤儿进程；保持 Codex 清理定时任务禁用。
- **提示词精简原则**：所有公共执行红线与 `OUTCOME` 返回格式均已沉淀在 [RULES.md](RULES.md)。每次派发只需在启动提示词中注明阅读 `skills/codex-executor/RULES.md`，仅传本次任务差异目标、`--owns` 范围与特殊验收点（优先用 `write_file` 写到 `/tmp/`），严禁重复发送大段公共规则。
- **有限度 Session 复用**：同主题通过 `-t <topic>` 复用，**单个 session 最多复用 1 次（1 次新建 + 最多 1 次 resume = 2 轮）**，达到上限后自动轮换新 session 或显式使用 `--new-session` / `--forget-topic`，避免长上下文消耗过多 token。
- **并发与串行构建隔离**：最大并发槽位数遵循 `AGENTS.md` 中的 `CODEX_CONCURRENT`（当前 `6` 路）+ `--owns` 互不重叠；**所有子 agent / Codex worker 一律严禁运行 `zig build`（含 `zig build test` / `bootstrap-stage` / 三阶段自编译 / 冷基准）**，worker 仅允许在 `--owns` 内改代码并运行快速静态检查（`zig ast-check` / `zxc format --write` / `zxc lint` / `git diff --check`）；所有 `zig build` 与测试统一交由**主控（主 agent）经 `scripts/run_bounded.py` 串行执行**。

---

## 2. 通过轻量子代理并发调用（在 AGY 子代理面板可见）

为使每个 Codex 执行者直接在 Antigravity 原生子代理（Subagents）面板中实时可见并保持极低上下文成本，**统一通过轻量 `flash_lite` 子代理转发执行 [run_codex.sh](scripts/run_codex.sh)**（仍受 `AGENTS.md` 中的 `CODEX_CONCURRENT=6` 槽位与互斥 `--owns` 锁保护，且严格使用 `Workspace="inherit"`，严禁 worktree）：

1. **定义复用型轻量壳子代理 `codex-worker`**（每会话首次调度前调用 `define_subagent` 一次）：
    - `Name: "codex-worker"`，`EnableWriteTools: true`，`EnableSubagentTools: false`，`EnableMCPTools: false`；
    - `SystemPrompt`：仅作为极简转发壳，收到单行命令后直接在前台通过 `run_command`（`WaitMsBeforeAsync: 10000`，`NotificationTimeoutSeconds: 900`，显式 `export ZXC_RESIDENT_GENERATOR=0`）执行；**若命令转入后台，严禁调用 `schedule` 或 `manage_task(status)` 轮询，必须立即停手结束本轮等待系统自动唤醒**；严禁自己修改代码、严禁运行 `zig build`、严禁扩展或重写任务；完成后仅回传 `STATUS / EXIT_CODE / RECEIPT_FILE / USAGE` 及 Codex `last_message.txt` 里的 `OUTCOME / SUMMARY / FILES_MODIFIED` 摘要，然后退出。
2. **并行分个派单（单轮 1–`CODEX_CONCURRENT` 路）**：
    - 主控必须先通过 `write_file` 将完整任务提示词写入 `/tmp/<brief>.md`，再向每个子代理仅传递单行命令（严禁把含反引号或换行的长提示词内联拼进 shell 命令）；在单轮内分别为 1–`CODEX_CONCURRENT`（`6`）个互斥 `--owns` 任务各自调用一次：
      `invoke_subagent(TypeName="codex-worker", Role="Codex: <topic>", Model="flash_lite", Workspace="inherit", Prompt=...)`
    - 子代理内部执行：`export ZXC_RESIDENT_GENERATOR=0 && skills/codex-executor/scripts/run_codex.sh -C /path/to/repo -t <topic> --owns <path> -p /tmp/<brief>.md`
    - 派发后直接结束本轮，等待系统在子代理回传时自动唤醒；**严禁紧循环轮询**，也**严禁设置 10–15 分钟 `schedule` 定时空轮询**。完成即用 `manage_subagents(kill)` 清理已结束的轻量壳子代理。
3. **超时检查点与防卡死**：当子代理或 `run_codex.sh` 到达检查点唤醒时，结合 `manage_subagents(list)`、`run_codex.sh --list-active` 与 `run_codex.sh --inspect <slot>` 核查进程活性与事件流后再决定继续等待、终止或恢复；同一 `--owns` / `-t <topic>` 未退出前不得重复派发或盲杀。
4. **上下文控制**：纯 Codex 编排期减少无意义的 `enter_plan_mode`/`exit_plan_mode` 频繁往返切换，且上下文 >200K 时切勿切换高成本模型（如 Opus）做常规调度。

---

## 3. 架构防退化、绝对工作量评估与主控验收闭环

1. **计划模式先行 + 整包/全子系统垂直承接（严禁想到哪写到哪与碎片化拆小）**：
    - **计划模式（先做计划、再做事情；先建独立计划文件再派单）**：每次准备实施前（动手写代码或派发任何 worker 之前），主控必须先对照 `docs/todos_self_hosted.md` 在 `docs/自举执行计划/plans/` 下创建独立的待办计划文件（`plan-NNN.md`），写明本次计划攻克的全部完整模块/子系统清单、严格互斥的 `--owns` 并发轨道分配以及 `- [ ]` 待办列表；每个并发 worker 启动提示词必须引用该计划文件中分配给它的具体条目并严格按清单执行，每完成并验证通过一项即在计划文件中勾选 `[x]`；执行过程中可根据实际反馈情况动态调整计划（先更新计划文件再调整执行，严禁先写完代码、准备提交前倒补计划）。
    - **单执行者必须分配充实、高含金量的整块任务量**：例如单个执行者承接完整子系统端到端迁移、`A1` 整包全部伪 Store 清退、完整 `P1`/`A3`/`A4` 等大型改造，或 15–30+ 内聚文件的完整调用链重构；**严禁将原本内聚的任务拆成仅 3–5 个文件或几条 Store 的微碎片派给 6 个并发位**，充分利用 `gpt-6.3-astra` (`medium`) 单次会话的长程自治与复杂重构能力。
    - 严禁“把 A.zig 拼进 B.zig”的假删文件配额，同时也**禁止把全部槽位分散到几十个大文件各抽 20 行导致整波 `0` 个 `.zig` 文件彻底退役**；每个并发 worker 启动提示词必须优先锁定可彻底端到端迁入 RX/ZX 并 `git rm` 物理删除的目标 `.zig` 文件群或完整子目录（同时保留 1 条主攻轨道持续拆解 `analyzer`/`parser`/`uniqueness` 等千行核心大文件）。
    - 在波次规划与派单时即对齐 `AGENTS.md` 中的硬门禁与实质交付标准：**4 条架构防退化硬阻断**（`commit_fn <= 0`、`compiler`/`genz` `.store.rx <= 0`、`op_switch <= 0`、`entries.zig <= 0`）、`MAX_SINGLE <= +50`、`SEED_NET <= 0`、`unref=0`；**两条强制提交门槛**：（1）**生产 `.rx`/`.zx` 新增行数必须 `>= 3,000` 行**（未满 `3,000` 行严禁 `git commit`/`git push`，必须在同一工作树内按计划持续累积多轮并发模块迁移直至达标）；（2）**必须存在本次实施前建立（并按实际反馈更新）的 `docs/自举执行计划/plans/plan-NNN.md` 独立待办计划文件**。**严禁任何为了凑满 3,000 行而作弊的行为**（禁止注水冗余/重复样板代码、机械拆碎片/纯转发壳、搬移或重命名已有 `.rx`/`.zx` 刷行数、或新增死代码/孤立模块/无用 `.d.zx` 充数，所有新增必须真实替换手写 Zig 并接入正式调用链）。同时**移除机械的 Zig 删行数与删文件数硬门槛**，改以**按完整模块/子系统端到端垂直迁移**、实质性**工作量证明（Proof of Work）**与**按模块推进验证**为准（严禁分散在多个无关大文件中各削几十行或靠 Zig 内部抽公共函数凑工作量）。
2. **禁半途早停与先改后查 + 退出前自格式化**：执行者必须先一次性完成枚举清单中所有无阻塞目标的 RX/ZX 迁移，退出前自跑 `zig ast-check`、per-file `zxc format --write` 与 `zxc lint`，不得把简单排版返工留给串行收口。
3. **主控独立审核与分层收口（Tier 1 快验 + 每 5 波 Tier 2 全验）**：
    - 每轮 Codex 产出后及进入串行收口前，**禁止轻信执行者自报 `OUTCOME`**，必须运行 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve` 并抽查 `.zig`/`.rx`/`.zx` diff（禁止粘贴内联 `python3 -c` 审计代码）；
    - **`--wave-gate` 未返回 `AUDIT=PASS POW=PASS` 严禁放行进入收口或提交**；一旦发现违背自举规范或门禁缺口，必须指明具体违规文件、增删行数与原因，持续矫正提示词派回 Codex 返工（遵循单 session 最多复用 1 次，超限轮换新 session）直至复审 100% 合规。
    - **分层验收提速与防误伤隔离**：常规推进波由**主控亲自执行 Tier 1 快验收口**（[RULES.md §3.1](RULES.md#31-tier-1-fast-track-closeout-default-normal-waves-35-min)，3–5 分钟，尽量复用温缓存跑增量 `stage1` 与**仅受影响子集**的目标包测试，**约 6 分钟的 12 步 `verify_tier1.py` 必须按代码变更规模与影响必要性按需执行——局部/单包或未改核心 ABI/代码生成时只跑受影响包与定向测试，不得每波机械全跑**，**严禁串行重跑全量 `packages/test` 矩阵**，跳过每波重复的 `stage2`/`stage3`、8 清单 × 3 阶段、3 轮冷基准及无关套件，且严禁在非性能波内追逐 `< 1s` 微基准；仅每 5 波里程碑或触及分配器/性能/`<Store>` 运行时/公开 ABI 大改时由**主控亲自执行 Tier 2 全验**）。**禁止把 Tier 1 / Tier 2 收口（`wNNN-closeout`）委托给 Codex**。若收口遇共享推断图的 `type_mismatch: input uses require different concrete types` 报错，严禁顺着报错修改无辜旁观者 `.rx` 文件，必须先按 [RULES.md §2 1-Entry Manifest Isolation Rule](RULES.md) 做单入口隔离定位真因后再修复（必要时派定向 Codex 修复任务）。
4. **单波硬时间盒与一阵一站接力（180m / 6-Compaction 熔断）**：专项整改波每波拆为 **2–4 条正交、可独立归因轨道**（先实现提交，再单开性能调优波，严禁 6–8 轨全塞单波）。单波目标 45–60 分钟，**硬上限 180 分钟或 6 次上下文压缩**；触及任一上限且主干正确性已通过时立即封盘止步（清理临时探针、不得继续加码微调、剩余项写入 `HANDOFF.md`），完成串行验收、覆写更新 `docs/自举执行计划/HANDOFF.md`、全量提交推送，并确认工作区干净、无未推送提交、**无活跃 Codex 槽位与 `--serve` 残留**后，立即运行 `python3 skills/codex-executor/scripts/relay_goal_session.py`；核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后本会话立即停止。
