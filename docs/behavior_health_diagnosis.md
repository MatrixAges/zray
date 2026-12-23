# 行为健康诊断

- **最新更新时间**：`2026-12-23 15:05`
- **当前状态**：**轻度偏航（`(b)` `smoke_stage1` 耗时逼近红线 + `(d)/(g)` `standard-bitset` Debug 差分测试拖爆 `600s` 超时；无卡死、进展强劲，勿重开会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上轮纠偏执行与阶段成果复核

- **上轮（`13:06`）纠偏已完整落实**：`78ee757f4`（`13:09`）按要求拆开收口了 `DX-37`（调试运行时统一 + `core/memory` 归并 `debug_rt.zig` + `audit_wave.py` 内聚豁免），保持 `DX-38` 为 `[ ]`，并全面补齐 `-Dzig-archive` 与 `-Dgenerated-partitions=4`；`d00a63b9b`（`14:48`）也收紧了 `same_dir_consolidation` 阈值并补齐单测。
- **`BT-10`（`d00a63b9b`）核心成果过硬**：`zoekt_q8` 从 `2,459.17 us` 压降至 **`254.96 us`（`0.65x` Blood `391.61 us`，12/12 全致）**，`zoekt_build RSS=217.41 MiB`，`test-ownership-contracts` (165/165) 与 `test-bytes-index` (61/61) 全绿；`field_masks.zx` 在字段数 `>= 63` 时正确 `wide=true` 保守降级。
- **用户指令与子代理纪律正常**：`10:16`「关闭codex委托者」持续生效，两轮共 6 个内置 `Gemini Hydrogen (High)` 子代理均已及时 `kill` 回收；`plan-591` 正在按用户最新决策完成 `DX-38`（`enter.zx:55-75` 仅增强诊断提示并保留边界；经 `spread.zx` 与 `bt8_security_test.ts:304-316` 核实，当前 `find_subsequent_ref.zx` 对 `{ ...r, b: 1 }` 展开有显式 `Field(r, 0)` 保底，`secure_map` 9 处 `copy(...)` 确属保留旧快照语义）。

## 2. 本轮实证异常（`(b)` + `(d)` + `(g)` 源码定位）

1. **`(b)` `smoke_stage1.py` 冷启动耗时裕量连续收窄至 `0.23–0.28s`**：
    - `w579`（`stage3`）：`11.37–11.39s / 427MB` → `w589`：`11.60s / 425MB` → `w590`（`BT-10`）：**`11.77s / 427MB`**（单波 **`+0.17s`**，距 `12.0s` 仅余 **`0.23s`**）→ `plan-591` 在途：`11.72s / 426MB`（余 `0.28s`）。内存与体积稳定（`424–429MB` / `14.60MB`），需在后续 `BT-11..25` 扩面前排查 `slots/{facts,layout}.zx`（`+406L`）、`return_only_types.zx`（`+271L`）与 `field_masks.zx`（`+116L`）带来的编译耗时增量。
2. **`(d)/(g)` 测试盲区导致 `BT-10` 验证期 3 次中断、资源套件耗时 `17m32s`**：
    - `plan-590` 期间出现 `task-34273`（组合测试 `exit 137`、`1m9s`）、`task-34337`（`packages/cli` 构建 `exit 124`、`600s`）、`task-34439`（`test-m4 test-standard-resources` `exit 124`、`600s`）。
    - **根因定位（`测试盲区`）**：`packages/test/build/standard_bitset.zig:43,93-103` 将调用方 `optimize`（默认 `Debug`）直接传入 `standard-bitset` 测试二进制（不同于同文件第 76 行 `bench_opt = .fast`），致使 `packages/test/tests/standard/bitset/execution_test.zig:660,688` 的 `"300-case deterministic PRNG differential fuzz parity"` 在 `Debug` 下全密度跑 300 组差分比对，拖累 `test-standard-resources` 单独耗时 **`17m32s`**。
3. **在途小项观测（`find_subsequent_ref.zx` 防御性与复杂度）**：
    - `packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx:57-85` 对每个 `Object` 节点增加 `val_slots.includes(eval_raw)` 嵌套扫描（`O(eval_count × field_count)`），且第 `129–130` 行读取 `in.expressions.kinds[in.expressions.lhs[s.idx]]` 缺少 `lhs < count` 边界保护。

## 3. 纠偏指令（完成后顺手合入，勿打断在途 `plan-591`）

1. **正常完成 `plan-591` 收口**：待当前 `task-34762` 及剩余 `DX-38` 验证全绿后按原计划提交（顺便评估为 `find_subsequent_ref.zx:129-130` 补 `lhs < count` 保护并核对 `smoke_stage1` 不超过 `12.0s`）。
2. **安全合入以下待办至 `docs/todos_self_hosted.md`（因该文件正被本会话修改，监控员未直接改写）**：
    - **建议归入 `DX-*` 章节（`DX-39`）**：`- [ ] DX-39：修复 standard-bitset 300 组 PRNG 差分测试在 Debug 下拖爆超时，并收回 BT-10 引入的 smoke_stage1 耗时增量（零新公开语法；归类：测试盲区 + 编译器分析性能开销）：（1）packages/test/build/standard_bitset.zig:43,93-103 直接沿用 Debug optimize 编译 packages/test/tests/standard/bitset/execution_test.zig:660,688 的 300 组差分 fuzz，导致 test-standard-resources 超 600s 并在放宽后耗时 17m32s；应在不削弱任何断言的前提下将该差分测试单独编译为 ReleaseSafe（或拆为独立步骤 test-standard-bitset-fuzz），保持默认 test-standard-resources 可在数分钟内完成；（2）隔离剖析 BT-10（slots/{facts,layout}.zx、return_only_types.zx、field_masks.zx）及 find_subsequent_ref.zx:57-85 新增 Object 扫描导致的 smoke_stage1 耗时漂移（11.37s → 11.77s，距 12.0s 仅余 0.23s），将空闲隔离 cold wall 拉回 <= 11.4s 裕量安全区（同时在 find_subsequent_ref.zx:129-130 补 lhs < count 越界保护）。`
3. **验证纪律**：后续避免把 `packages/test` 5+ 长套件塞进单条 `600s` 命令；严守 `smoke_stage1.py` `1200MB / 12.0s` 硬门限不放宽。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
