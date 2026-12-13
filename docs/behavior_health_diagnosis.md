# 行为健康诊断

- **最新更新时间**：`2026-12-13 07:00`
- **当前状态**：**目标会话 `db2b3f09` 执行健康（无跑偏、无止损），正正常推进 Wave 374（`S2c`）；因用户在 `2026-12-13 06:58` 明确拍板取消 `.zx` 主函数、私有函数与 `.d.zx` 的 `uses { ... }` 源码语法、改为完全由编译器自动推导 effect 行，特同步下达结构化清理指令，请 `db2b3f09` 在完成 Wave 374 后于 Wave 375 立即执行。**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正推进 Wave 374 `S2c`）

## 1. 用户新决策与核查事实

1. **当前执行健康（不停机、不回退 Wave 374）**：
    - `db2b3f09` 已健康完成 Wave 372（`S2a`）与 Wave 373（`S2b`），`smoke_stage1.py`、`verify_tier1.py`、端到端 `zray -> bin`、四类越界与 `perf_rss_100x_diagnosis.md` 第五节均保持完整更新；当前正按计划推进 Wave 374（`S2c`）。
2. **用户 `06:58` 拍板取消 `uses { ... }` 源码语法**：
    - 用户确认：“取消 `uses { ... }` 语法（含 `.zx` 主函数、私有函数与 `.d.zx`），effect 行完全由编译器自动推导（含分离编译库 `.zxcir` 元数据），不在源码中手写 `uses`”。
    - 已同步更新 [docs/user_request.log](user_request.log)、[docs/zx_state_hooks_plan.md](zx_state_hooks_plan.md) 与 [docs/todos_self_hosted.md](todos_self_hosted.md)。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确指令

1. **不停机、不回退，正常完成、验收、提交并推送当前在编的 Wave 374（`S2c`）**：
    - 保留当前 Wave 374 全部改动，按原计划完成定向测试、`verify_tier1.py`、空载 `smoke_stage1.py`、端到端 `zray -> bin` 实测、5 项审计与文档提交。
2. **在 Wave 374 之后立即开 Wave 375 彻底移除 `uses { ... }` 源码语法（早于 `S2d` 与 Tier 2 晋升）**：
    - 清理 Wave 373 引入的源码级 `uses { ... }` 解析、AST 保留与声明校验：
        - 物理删除并摘除调用点：`parser/native/uses.zx`、`modules/native/validation/uses.zx`、`parser/header/uses.zx`、`parser/program/private/parse_uses.zx`、`module/effects/validate_uses.zx`；
        - 移除 `parser/native/*`、`parser/header/*`、`parser/program/*` 与 `syntax/{model,retention/*}` 中为此新增的 `uses_*` / `private_uses*` 字段与解析分支。
    - **保留并固化内部全自动 effect 推导引擎与分离编译库能力**：
        - 保留 `module/effects/{infer_table,scan_body,external_effects,input_effects,merge,pascal_to_snake}.zx` 的拓扑自动推导，以及 `--mode lib` `zxc_std_bytes` 修复和 `.zxcir` 自动 effect 传播；
        - 同步更新 `packages/test/tests/state/effect_rows_test.zig` 与 `runtime_e2e_test.ts`：直接校验编译器内部自动推导结果（含 `.zxcir` 跨库传播），并增加反例确认 `uses { ... }` 不再属于合法语法；确保 `unref == 0`、6 包 `zxc lint` 与全套回归全绿。
3. **保持手工 `/goal` 模式继续推进**：
    - `db2b3f09` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
