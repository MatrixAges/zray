# 行为健康诊断

- **最新更新时间**：`2026-12-06 22:30`
- **当前状态**：触发超时止损（(a) 会话超限 + (b)/(f) 未过红线且工作区堆叠多切片，禁止继续开启新切片）
- **目标会话**：`6f131c3f-0a21-4f9e-8e4d-b4f8c604639f`（**仅针对该会话生效**；若当前为已按 `HANDOFF.md` 新接力的会话，请忽略本止损指令并按 `HANDOFF.md` 正常执行）

## 1. 核查发现的跑偏事实

1. **(a) 会话耗时与步数双超硬上限**：会话 `6f131c3f-0a21-4f9e-8e4d-b4f8c604639f` 启动于 `2026-12-07T01:22:21Z`（本地 `20:22`），截至 `22:30` 已运行约 **128 分钟（`> 120 分钟` 硬上限）**，日志已达 **`1,636` 行 / `1,635` 步（`> 1200 步` 硬上限）**，经历 `3` 次上下文压缩（峰值 `517K`，当前 `~214K`）。
2. **(b)/(f) 红线未过且工作区堆叠过多切片仍拟继续扩面**：
    - 最近一次 `smoke_stage1.py` 实测（`slice-a4-stage2`，`22:15`）：`wall=14.54s`（`> 12.00s`）、`max_rss=1021MB`、`bin=15.33MB`（`> 13.00MB`），仍为 **`STAGE1_SMOKE=FAIL`**（且 `bin` 较 `slice2a` `15.04MB`、`slice2b` `15.06MB` 有小幅抬升）。
    - 当前工作区已累积 **324 个未提交变更**（`204 M`、`32 D`、`88 ??`，含 Pilot 3/4 + Slice 1 + Slice 2A + Slice 2B + Slice A4 + Slice A3，`PROD_ZIG` 净增 `+517`），且会话原计划在 `Slice A3` 之后继续在同一超限会话内启动 `Slice B1` 与 `Slice A2`，违反 `AGENTS.md` 单波 `120 分钟 / 1200 步` 超时止损与“小切片试点、单波收口接力”纪律。
3. **其余健康核查项正常**：3 个 Swarm 分析节点已 `kill` 且无遗漏、`git worktree list` 仅主工作区、无 `zxc-bootstrap --serve` 残留、`smoke_stage1.py` 默认红线（`1200MB/12s/13MB`）与 `.zig-cache/.cleanup-keep` 基线均保持原状。

## 2. 对目标会话（`6f131c3f-0a21-4f9e-8e4d-b4f8c604639f`）的强制止损与交棒指令

1. **立即禁止启动任何新切片**：严禁在本会话继续推进 `Slice B1`、`Slice A2` 或开启新一轮源码修改与循环排查。
2. **仅允许收束当前在途 `task-1634`（Slice A3 `stage2`）的 1 次收尾验证**：
    - 等待 `task-1634` 结束；若编译成功，最多运行 **1 次** `python3 scripts/smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`（严禁使用 `--allow-perf-regression` 或调宽红线）。
    - 仅当本次 `Slice A3` 实测直接通过默认红线（`STAGE1_SMOKE=PASS`）且依次通过 `test-type-validation`、`verify_tier1.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve` 与 `check_repo_rules.py --files --base HEAD --check-serve` 时，方可在清探针与临时目录后正常封盘提交并 `relay_goal_session.py`。
    - **一旦 `task-1634` 失败或 `smoke_stage1.py` 仍未通过默认红线，必须立即按 `AGENTS.md` 执行超时止损**：
        1. 确认零活跃 Swarm worker、零 `zxc-bootstrap --serve` 与零孤儿 `zig`/`partition-objects` 进程，清理 `.zig-cache/verification-tmp/probe-a3` 等临时探查目录，核查零 `[PROBE]` 残留（保留 `.cleanup-keep` 中 `wave163-stage2` 与 `wave146-stage2`）。
        2. 将当前已验证/进展源码变更导出为干净补丁存至 `.zig-cache/verification-tmp/`（通过 `git apply --check` 校验，并注明 `slice2a`/`slice2b`/`slice-a4`/`slice-a3` 对应二进制与实测数据），随后**干净还原全部 `packages/` 源码修改与未跟踪源码文件**（严禁带病提交未过红线源码或刷新固定引导器）。
        3. 保留用户本会话明确要求的文档更新（[perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 与 [user_request.log](user_request.log)），覆写更新 [HANDOFF.md](自举执行计划/HANDOFF.md) 记录本会话各切片实测结果（含 `main` `.zig` 产出从 `153.37 MB` 降至 `~60.31 MB` 的根因与剩余 `bin > 13MB` 瓶颈）、归档补丁路径，以及下一波优先最小试点路线（建议下一新会话先基于干净基线或单切片分步验证 `Slice A2` 拆分 `execution_genz_facade` 4 个巨型按值变体砍掉 `819 KB __const` / `281 KB executeIn`，再合入已验证减负切片推进 `100x` Phase B）。
        4. 确认工作区仅余已核验的 `docs/`（及本次监控更新的 `AGENTS.md` / `docs/behavior_health_diagnosis.md`）变更且 `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve` 与 `git diff --check` 全过后，统一提交推送这些文档更新，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 交棒给新 `/goal` 会话并**立即停止本会话**。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“待执行纠偏/止损指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
