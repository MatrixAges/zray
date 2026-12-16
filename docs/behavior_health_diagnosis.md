# 行为健康诊断

- **最新更新时间**：`2026-12-16 13:06`
- **当前状态**：**健康（用户新增验证节奏规则，即时生效）**——目标会话 `20f57593` 已完成全部历史测试积压修复并进入自举删 Zig（当前正推进 `W478` `cli/lint/{policy,barrel}.zig`）。但用户于 `2026-12-16 13:05` 明确指出：“**6分钟常规验证是要看代码变更规模和必要性的**”，不得每次小改都机械跑满 12 步约 6 分钟的 `verify_tier1.py`。
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工开启 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`）

## 1. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **保留当前 `W478`（`cli/lint/{policy,barrel}.zig`）工作并随下次提交一并纳入本批规则更新**：
    - 继续完成当前 `packages/lint` 与 `packages/cli` 迁移并收口；下次提交时将本文件、[AGENTS.md](../AGENTS.md)、[user_request.log](user_request.log) 与 [ORCHESTRATOR.md](../skills/codex-executor/ORCHESTRATOR.md) 一并提交推送（切勿还原）。
2. **立即执行用户新规则：按代码变更规模与必要性选择常规验证范围（严禁每波机械跑满 6 分钟 12 步 `verify_tier1.py`）**：
    - **局部或小范围改动**（纯文档/规则、单包 `cli`/`pkgs`/`lint` 迁移、孤立测例修复、未改 ABI/代码生成/运行时的窄改动）：**跳过完整 12 步 `verify_tier1.py`**（或传 `--skip-core` / `--skip-tests` / `--skip-cli` 仅跑必要分段），仅跑受影响包的构建与单测 + 直接相关的定向测试 + `check_repo_rules.py` / `audit_wave.py`；仅当改动触及 `compiler`/`genz`/`core` 或被编译器消费的 `lint` 源码时才增量编 `stage1` 与 `smoke_stage1.py`（纯 `cli`/`pkgs` 跳过 bootstrap）。
    - **大范围或核心改动**（跨包大改、`compiler`/`genz`/`core` 核心、ABI/代码生成/运行时/存储状态大改，或连续多波小改后的定期汇总检查）：再跑完整 12 步 `scripts/verify_tier1.py`。
3. **非阻断度量提醒**：
    - 后续到达 Tier 2 / 新 `stage0` 晋升波时，补齐端到端 `zray -> bin` 全冷实测（`cold=` 与 `boot_cold=`，数字不要加千位逗号以免性能看板正则漏采）。

## 2. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
