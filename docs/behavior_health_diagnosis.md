# 行为健康诊断

- **最新更新时间**：`2026-12-15 22:47`
- **当前状态**：**目标会话 `20f57593` 主线方向健康（已于本周期完成 `W440`–`W447` 全部 `GW-5` 8 协议与 `GW-6a/6b/6c` 本地及四端交叉编译验收并切入 `HANDOFF` 队列第 1 项 `B1` `std:cli`）。严禁回退 `B1` (`std:cli`) 已有改动，亦严禁停止手工 `/goal` 会话。但巡检发现 1 项正在显著拖慢迭代的校验低效（`(d)`）及 2 项度量收口隐患：**
    1. **连续 7 次漏传 `-Dgenerated-partitions=4`**：`test-standard-cli` 从 `22:28` 起连续 7 次仅传 `-Dstage0="$STAGE1" -Dzig-archive="$ZIG_ARCHIVE"` 而漏传 `-Dgenerated-partitions=4`；由于 [packages/test/build.zig#L8](../packages/test/build.zig#L8) 默认 `partitions = 0` 且 [standard.zig](../packages/compiler/build/standard.zig) 对 `packages/std/src/cli/*.zx` 注册了内容依赖，每次小改都在 `packages/test` 内按单 TU 重编整份 `compiler`（实测 `zig` 进程峰值 `~2.42 GB`、单轮耗 `2–3.5` 分钟，已累计空耗 `~17` 分钟）才报出普通 `InvalidAnalysis` 语法/规范错。
    2. **波次记录漏写结构化键值且 `zray -> bin` 已连续 13 波未测**：`W440`–`W447` 在 `wave-NNN.md` 中省去了 `wall=` / `max_rss=` / `bin=` 字段前缀，导致性能看板脚本 `parse_docs.ts` 将本周期 8 个波次全部漏计并回退显示 `W439`；此外 `W447` `smoke_stage1` 墙钟升至 `10.53s`（`B1` 试点 `10.48s`，此前 `W435`–`W443` 为 `9.17s`–`9.29s`），且距 `W434` 已有 13 波未复测 `calc.zx` 与 `boot_cold` 端到端冷构建。
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工开启 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；关联会话 `9b4555ba` 已于 `20:52` 完成 `--mode ceiling` 压测脚本升级并停止，无并发冲突）

## 1. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **保留当前 `B1` (`std:cli`) 工作区全部改动并继续推进，切勿回退或重清缓存**：
    - `packages/std/src/cli/` 纯 ZX 结构（零 `zig:*` / 零注释 / 零 `mutable_opaque`）与源码型 `std:*` 加载架构方向正确，保留现有变更继续完成 `B1`。
2. **立即修复 `(d)`：`packages/test` 全程补传 `-Dgenerated-partitions=4` 并先跑秒级前检**：
    - 后续所有 `zig build test-standard-cli`（及任何 `packages/test` 目标）必须显式附带 **`-Dgenerated-partitions=4`**，命中分区对象缓存而非重编单体 `compiler`（可与编译 `stage1` 一致的 `w434-stage3` 或增量 `stage1` 配合缓存）。
    - 修改 `packages/std/src/cli/**/*.zx` 或测试夹具后，优先直接调用已编好的 `zxc format --write` / `zxc lint` / `zxc check` 在秒级抓出导入、导出与参数命名报错，确认 0 报错后再触发 `zig build test-standard-cli -Dgenerated-partitions=4`；提交前同步用 `zxc format --write` 修正当前未格式化的 [deliver.zx](../packages/compiler/src/rx/analysis/project/source_graph/references/deliver.zx)。
3. **收口 `B1` 时按 Tier 2 补齐全冷端到端闭环与规范化 `wave-NNN.md` 指标**：
    - `B1` 涉及新增源码型 `std:*` 机制并需晋升新 `stage0`，收口时按规范执行 **1 次** Tier 2 全冷三阶段验证（`stage1 == stage2 == stage3` + `smoke_stage1` + `calc.zx` 冷/暖/热 + `boot_cold`），同时核实 `smoke_stage1` 墙钟（`10.48s–10.53s` vs 此前 `9.20s`）仅属首次执行冷 AMFI 开销还是由新增 `standard_source_catalog` 引发（若属实退化需先定位压回）。
    - 自 `W448` 起 `wave-NNN.md` 务必使用结构化键 **`wall=...` `max_rss=...` `bin=...`**（及 `boot_cold=...` / `cold=...` / `calc_bin=...`），确保性能看板正常解析本周期每一波。
    - 提交时将本文件与 [AGENTS.md](../AGENTS.md) 更新日期一并纳入（勿还原）；后续适时复检 GitHub Actions 状态，待外部 `startup_failure` 恢复后补跑 `GW-6` 四端测试与 `--mode ceiling` 上限压测。

## 2. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
