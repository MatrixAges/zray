# 行为健康诊断

- **最新更新时间**：`2026-12-16 13:35`
- **当前状态**：**健康（用户新增置顶优先级与验证节奏规则，即时生效）**——目标会话 `20f57593` 已完成 `W478`（`cli/lint/{policy,barrel}.zig` `-938L`）并正在推进当前在途自举波次。用户于 `2026-12-16 13:25–13:35` 确认将 **G2 拉取式与双向生成器 `Cursor<Y, R?, N?>`（Effect-TS 风格核心能力底座）** 拟定完整方案并**置顶为最高优先级队列**（先于剩余 `SH-1`..`SH-6`）。
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工开启 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`）

## 1. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确指令

1. **收口当前在途波次并保留本批文档更新**：
    - 干净收口当前正在执行的 `W479` 波次；提交时将本文件、[AGENTS.md](../AGENTS.md)、[user_request.log](user_request.log)、[zx_generators_plan.md](zx_generators_plan.md) 与 [todos_self_hosted.md](todos_self_hosted.md) 一并纳入（切勿还原）。
2. **沿用按变更规模分层的常规验证节奏（严禁每波机械跑满 6 分钟 12 步 `verify_tier1.py`）**：
    - **局部或小范围改动**（纯文档/规则、单包 `cli`/`pkgs`/`lint` 迁移、孤立测例修复、未改 ABI/代码生成/运行时的窄改动）：**跳过完整 12 步 `verify_tier1.py`**（或传 `--skip-core` / `--skip-tests` / `--skip-cli` 仅跑必要分段），仅跑受影响包的构建与单测 + 直接相关的定向测试 + `check_repo_rules.py` / `audit_wave.py`；仅当改动触及 `compiler`/`genz`/`core` 或被编译器消费的 `lint` 源码时才增量编 `stage1` 与 `smoke_stage1.py`。
    - **大范围或核心改动**（跨包大改、`compiler`/`genz`/`core` 核心、ABI/代码生成/运行时/存储状态大改，或连续多波小改后的定期汇总检查）：再跑完整 12 步 `scripts/verify_tier1.py`。
3. **立即调整下一波队列优先级：将 `G2-1` → `G2-5`（`Cursor<Y, R?, N?>`）置顶至 `HANDOFF.md` 第 1 位**：
    - `W479` 收口更新 `HANDOFF.md` 时，将 **`G2-1`（单向 `Cursor<T>` 试点，见 [zx_generators_plan.md](zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施) 与 [todos_self_hosted.md](todos_self_hosted.md)）** 排为 Next Queue 第 1 项，并在下一波立即按 `G2-1` → `G2-2` → `G2-3` → `G2-4` → `G2-5` 顺序推进，**暂后置剩余 `SH-1`..`SH-6`**。
    - 严守 **`zxc-bootstrap <= 13.00 MB`** 红线（当前约 `12.86 MB`，剩余约 `140 KB`）：最大限度复用 `walk/`、`generator/` 与 `step_types.zx` 公共逻辑，每个子波实测 `smoke_stage1.py`；若体积逼近 `12.95 MB`，先做一轮编译器瘦身再扩面。
    - 到达 `G2-4` 执行唯一一次 Tier 2 三阶段不动点晋升新 `stage0` 时，同步补齐端到端 `zray -> bin` 全冷实测（`cold=` 与 `boot_cold=`，数字不加千位逗号）。

## 2. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
