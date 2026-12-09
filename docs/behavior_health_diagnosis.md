# 行为健康诊断

- **最新更新时间**：`2026-12-09 03:21`
- **当前状态**：发现二次 Plan Mode 长时只读空转与跨子系统分散搜寻跑偏（**(a) 目标会话 `db2b3f09` 自 `08:07:03Z`（`#32581`）因 `[plan review due]` 再度进入 `enter_plan_mode` 后，截至 `08:20:56Z`（`#32846+`）已连续滞留 Plan Mode 约 `14` 分钟 / `265+` 步（含 `150+` 次 `read_file`、`18` 次全仓盘点脚本），跨越 `08:10:20Z` 第 64 次上下文压缩后仍未调用 `exit_plan_mode`，期间零源码编辑**；**(c)/(f) 为补齐 `--wave-gate` 剩余 `-626L` / `+1` 删文件门槛，Plan Mode 内同时横跨 `cli/{rx,library}`、`genz/zx/uniqueness`、`compiler/rx/{modules,root,analysis/project}`、`zx/analysis/types/resolve` 等 4+ 跨层子系统到处扫描**；**(b)/(f) 自 Wave 193 以来已连续十余波未复测端到端 `zray -> bin` 冷指标（`bin` 当前 `12.36 MB`，距 `13.00 MB` 硬门禁仅余 `0.64 MB`）**)
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手动启用 `/goal` + `Gemini 4 Neon (High)`，最近一次用户指令 `2026-12-08T05:14:50Z` 要求 `100x` 优化必须同步覆盖端到端 `zray -> bin` 总耗时与峰值 RSS；免除 120m/4 压缩/1200 步硬上限，当前步数 `32,846+`、压缩 `64` 次、压缩前上下文 `~518K`）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留，勿回退）**：
    - **清理与清零 6 项历史测试**：`07:25:11Z` 已执行 `manage_subagents(Action="kill_all")` 销毁全部 `23` 个活跃子智能体（`ListConversations` 中 `58` 条历史子会话均为 `RUN_STATE_IDLE`，零新派发），保持 `packages/core/` 零改动、零 `worktree`、零 `--serve`/孤儿 `zig` 进程；随后在不放宽断言的前提下全部修绿 6 项历史 `packages/test` 失败（`test-toolchain`、`test-backend-publish`、`test-scanner-metadata`、`test-expression-preparation`、`test-template-preparation`、`test-type-parser`）。
    - **Wave 209 在途增量与试点红线全绿**：已迁移 [library/root.zig](../packages/compiler/src/library/root.zig)（`-192L`）、物理 `git rm` `packages/cli/src/cli/cache.zig`（`-185L`）至 `cli/compilation/cache/*`（`state.zig +41L <= 50`）、迁移 [verification/solver/session.zig](../packages/compiler/src/verification/solver/session.zig)（`-26L`）并退役 `file_key.zx`（`semantic_cache.zig -12L`）；`08:07:20Z` `w209-pilot-stage1` 实测 `smoke_stage1.py` 达 **`wall=5.86s max_rss=239MB bin=12.36MB STAGE1_SMOKE=PASS`**（较 W208 `5.87s / 244MB / 12.38MB` 略有改善），零四类越界、零 `@ptrCast`、`REPO_RULES=PASS`。
2. **(a) 二次陷入 Plan Mode 长时只读空转（`14+` 分钟 / `265+` 步 / 跨越第 64 次压缩）**：
    - `08:07:20Z`（`#32586`）`audit_wave.py --wave-gate` 提示 `POW_PENDING: prod_zig_cut(374<1000); del_zig_files(1<2)` 后，`db2b3f09` 未直接选定 1 个既定子系统退出 Plan Mode，反而持续留在 Plan Mode 中跑全仓 `python3 -c` 死函数/小文件扫描（`#32804` 因过慢被自杀、`#32818` 仅扫出 `6L` 死函数）并连续 `read_file` 150+ 次。
    - `08:10:20Z` 触发第 `64` 次压缩（`#32642`）后仍继续在 Plan Mode 内只读搜寻至今（`#32846+`），零 `exit_plan_mode`、零源码推进，导致上下文与时间纯耗空转。
3. **(c)/(f)/(b) 跨子系统分散凑行数苗头与端到端 `100x` 冷指标久未复核**：
    - `#32820–#32846` 在 Plan Mode 内同时翻看 `cli/rx`、`cli/library`、`genz/zx/uniqueness`、`compiler/rx/{modules,root}`、`rx/analysis/project/{signatures,prepare}`、`zx/analysis/types/resolve`、`rx/analysis/store/prepare` 等多条跨层轨道，存在再次拼盘风险；
    - 此外，自 `Wave 193`（`54.65s / 952.1 MiB` 自举冷、`4.31s / 312.6 MiB` `zxc build` 冷、`11.86 MB`）以后尚未复测端到端 `zray -> bin` 冷耗时与峰值 RSS，而 `zxc-bootstrap` `bin` 体积已维持在 `12.36 MB`（距 `13.00 MB` 红线仅剩 `0.64 MB`）。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **立即停止全仓扫描并退出 Plan Mode（1–2 步内必须调用 `exit_plan_mode`）**：
    - 严禁继续在 Plan Mode 中运行全仓扫描脚本或跨多包翻阅新文件；立刻基于已有在途成果产出极简计划并调用 `exit_plan_mode`。
    - 今后一旦遇到 `[plan review due]` 或需快速调研某子系统，先定方向退出 Plan Mode，必要时派 2–3 个只读 `swarm` worker 并行查清后即刻 `swarm(action="kill")`，**严禁在主控 Plan Mode 中连续超过 5 步纯只读空转**。
2. **保留 Wave 209 在途成果，仅补 1 个高内聚子系统收口 `--wave-gate`（严禁碰 `packages/core/`）**：
    - 完整保留已修绿的 6 项 `packages/test`、`library/root.zig`、已删除的 `cli/cache.zig` 与 `solver/session.zig` 改动（不要丢弃已有成果）。
    - **仅再择 1 个单一内聚子系统**补足剩余 `-626L+` 与 `>= 1` 个整文件删除（禁止跨 3–4 包拼盘，继续严禁修改 `packages/core/` 及白名单文件）：
        - **优先方案 A（`cli` 同域收口）**：继续收口 `packages/cli/src/cli/compilation/{state,emit}.zig`（顺势消掉 `state.zig` 临时 `+41L`）及 `cli/rx/preparation/` 或 `cli/library/` 中的 1 块完整业务（如删除 `>= 1` 个 `.zig` 文件并净减 `>= 650L`）；
        - **或方案 B（`compiler/rx` 同域收口）**：集中吸收 `packages/compiler/src/rx/{modules,root,schema}.zig`（`SH4-A`）或 `packages/compiler/src/rx/analysis/flow_compile.zig`（`SH4-C`）之一，先小切片跑 `smoke_stage1.py` 确认 `bin <= 12.60 MB` 且 `wall/max_rss` 无退化后再全量收口并过 `verify_tier1.py`、`audit_wave.py --wave-gate --check-serve`、`check_repo_rules.py`。
3. **Wave 209 提交后立即安排 1 次端到端 `zray -> bin` 冷指标与 `bin` 体积护航核验（对齐用户 `100x` 目标）**：
    - Wave 209 封盘时务必一并将工作区已修改的 `AGENTS.md`、`docs/behavior_health_diagnosis.md`、`HANDOFF.md` 与 `skills/swarm-orchestrator/SKILL.md` 全量提交推送，并保持手工 `/goal` 会话连续推进（禁止调用 `relay_goal_session.py`）。
    - 下一波**不要继续盲目压榨最后 `0.64 MB` 的 `bin` 体积空间删小文件**，应先实测当前 `master` 的端到端 `zray -> bin` 冷构建耗时与峰值 RSS（`bin/zxc-bootstrap` 与 `zxc build calc.zx` 对照 Wave 193 `54.65s / 952.1 MiB`、`4.31s / 312.6 MiB`、`11.86 MB`）；若发现冷耗时/RSS 或 `bin` 体积（`11.86 -> 12.36 MB`）出现累积膨胀，优先执行 1 波纯净的生成瘦身/端到端 `100x` 优化（如消除生成冗余 / 拆分巨型按值 Facade / 压缩类型表），拉开 `bin` 体积与冷指标余量后再继续推进大块自举。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
