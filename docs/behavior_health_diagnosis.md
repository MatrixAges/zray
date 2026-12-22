# 行为健康诊断

- **最新更新时间**：`2026-12-22 13:08`
- **当前状态**：**轻度偏航与重复补丁提醒（无需止损，完成当前 `task-25685` 后按统一层收口再提交；严禁切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 当前进展与新指令确认

- `plan-564`（`SH-0` + `SH-2.1` + `DX-23(2)` + `AR-27`）已提交推送（`63b325d00`，`w566-stage3` `14.24 MB`，`smoke_stage1.py` 均值 `11.53s` / `439–440 MB`）。
- 用户于 `2026-12-22 12:51`（`17:51:50Z`）新增指令 **`开启codex执行者`**，主控已将 [AGENTS.md](../AGENTS.md) 切为 `CODEX_DELEGATION=on` 并追加 [docs/user_request.log](user_request.log)，且本机 `codex-cli 0.178.0` 可用。本批收口时请同步更新 [HANDOFF.md](自举执行计划/HANDOFF.md) 第 7 行与 `plan-567.md` 第 6 行中过时的 `CODEX_DELEGATION=off` / `Gemini Hydrogen (High)` 描述。
- `plan-567`（`DX-22`/`AR-17`）已完成冷态三阶段逐字节不动点（`w567-stage3` `14.27 MB`），3 轮空闲 `smoke_stage1.py` 为 **`11.25s / 11.39s / 11.46s`**（均值 **`11.37s`**、峰值 RSS **`424–428 MB`**），较 `w566` 快 `0.16s`、省 `~14 MB`，但距 `12.0s` 红线仅余 **`0.54s`**（最慢 `11.46s`）。

## 2. 本轮发现的偏航与即刻纠偏指令

1. **停止逐点复制 `wrapAddress` 补丁，改按统一发射层收口（`DX-27`，已写入 [docs/todos_self_hosted.md](todos_self_hosted.md)）**：
    - `test-rx-task-output` 的 `switch_then_out` 报 `error: pointless discard of function parameter (_ = in;)`；当前工作树已在 3 个文件原样复制了 ~30 行 `tags[row] == ExpressionsKind.Identifier -> emitOrigin -> address(initialize(origin), value) -> emitPublish`：
        - `packages/genz/src/analysis/scope/bindings/discard_scope.zx`
        - `packages/genz/src/analysis/statements/emit/discard_value.zx`
        - `packages/genz/src/analysis/statements/row_emit/publish_binding.zx`
    - 经源码核查，`packages/genz/src/analysis/` 共有 **10 处** `discard({` 调用（且 `printer/error_return_frames.zx:109` 亦使用 `Token.Discard`），根因是 `packages/genz/src/printer/statement/value.zx:47-76` 对 `StatementsKind.Discard` 无条件发射 `Token.Discard`（`"_ = "`）+ `Action.Expression(value)`，未统一处理裸标识符丢弃语义。
    - **纠偏指令**：待当前 `task-25685` 返回后，**严禁再复制第 4 份 `wrapAddress`**；在确认 Zig 0.17 下 `_ = &(id);`（或对后续已读参数直接省略冗余 discard）合法无副作用后，在统一发射层 `packages/genz/src/printer/statement/value.zx` 一次收口并删除上述 3 处重复 `wrapAddress` 分支（如本批先按现状提交保住进度，须紧随其后作为独立小项立即清掉 `DX-27`）。
2. **减少单点调试期反复重跑重构建**：
    - `plan-567` 已推进超 2 小时未提交，期间连续触发多次冷态 3 阶段全编（含 `task-25509` 不动点字节差异失败与多次语法/类型早退），且为修同一处 `discard` 连续两次重跑 ~5.5 分钟增量 `stage1` + 全量 `cli` + 多套件。
    - **纠偏指令**：后续排查单个测试失败时，先用最小复现单测确认根因与修复正确性，再一次性重编并跑完整三阶段不动点与回归矩阵。
3. **下一步优先级**：
    - 本批 `plan-567` 收口推送后，继续严守 `AR-31`，优先以 `CODEX_DELEGATION=on` 推进 `DX-26`（`.omit`/`.pick` 只读零拷贝下推 + 表达式级 `Match`/`UnionMatch` `reference_storage` 块级收口），留出远离 `12.0s` 红线的耗时余量。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
