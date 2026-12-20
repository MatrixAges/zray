# 行为健康诊断

- **最新更新时间**：`2026-12-20 06:22`
- **当前状态**：**轻度纠偏与瓶颈排期（主会话 `11aa87e1` 执行正常、响应及时、已完整落实 `04:22` 纠偏并正在收口 `plan-542.md` `DX-7`；巡检通过源码复核定位 2 处真实底座/诊断盲区并已自动排入 `docs/todos_self_hosted.md` `DX-8`，另提醒冷抖动趋势与超长会话在 `plan-542` 提交后交接）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（用户手工开启 `/goal`；严禁打断当前 `plan-542` 集成推进，严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 巡检事实（基于 Git、会话日志与源码实证）

1. **活跃进展与上次纠偏落实良好**：
    - `wave-541`（`e2c671829`，`06:05`）已收口 `DX-1`、`DX-4`、`DX-5`、`DX-6(1)` 并刷新 `HANDOFF.md`（修正了过时的 `CB-1/2` 与 `M1..6 待确认`）；`plan-542.md`（`DX-7`）已启动并完成 3 路子代理编辑与清理（`errorEffects` 接入 `facade.DerefOne`、`source_capabilities` 去重、`ast.Type.capability`），无多余 `git worktree`，无残留 `--serve` 或孤儿 `zig` 进程；`scripts/smoke_stage1.py` 默认阈值（`1200MB / 12.0s`，`max_bin_mb=0.0`）保持合规。
    - 主会话对用户中途提问“进展如何”（`06:18`）已先用大白话完整中文回复再继续推进。
2. **定位私有函数保留参数名诊断与 `zxc lint` 前置拦截盲区（已排入 `DX-8(1)`）**：
    - `source_capabilities/resolve.zx:103`（`resolveCapability(in: Input, ...)`）连续通过 5 次 `zxc lint` 检查后，在 `w542-stage1` 自编译 15s 后才报 `invalid parameter name` 失败（会话已自主识别并计划改名 `req`）。
    - **源码实证根因（诊断/测试盲区）**：`packages/compiler/src/zx/analysis/analyzer/module/privates/resolve_params.zx:49-65` 将 `in` / `_` / `$*` 统一拦下却只输出 `"invalid parameter name"`（缺保留原因与重命名建议）；且 `packages/lint/src/` 未实现同类前置检查（单一事实源缺口），导致 AI 在编辑期反复通过 lint、直到重编译才爆错。
3. **定位能力类型 `"capability"` 魔法枚举名碰撞与三处重复判定（已排入 `DX-8(2)`）**：
    - **源码实证根因（内部表达缺口 + 重复判定）**：`plan-542` 将 `parse.zig` 改为 `ast.Type.capability` 后，`packages/compiler/src/zx/analysis/semantic/resolving/source/{node,member}.zx` 仍将其折叠回单成员 `Kind.Enumeration` 与魔法成员名 `"capability"`（`packages/core/src/type_table/model.zx` 尚无独立 `Kind.Capability` 或区分标记）；同时 `native/interface/hooks.zx:59-63` 与 `source_capabilities/resolve.zx:327-345` 各自重复了 `analyzer/capability/is_capability.zx:29-35` 的判定。普通用户若定义单成员 `enum Foo { capability }` 会撞车误判为能力类型。
4. **重复印证 `M6-1` 痛点（无需新增重复条目）**：
    - `source_capabilities/resolve.zx` 在子代理编辑期间因手工串接错误状态与缺少循环早期中断/错误抛出而 **4 次撞上 360 行 lint 上限**（426→462→381→371→345），进一步印证已排期 `M6-1`（`loop`/`walk` 表达式级 `Throw`/`noreturn`）的高杠杆价值。
5. **性能抖动与超长会话**：
    - `smoke_stage1.py` 稳态由 `11.23–11.54s` 微降至 `11.16–11.19s / 419–420MB`，但首跑冷抖动仍越过 `12.0s`（`12.18s`，近 8 次中第 5 次越线）；隔离冷 `copy_bytes.rx --no-cache` 复测已在 `plan-542` 队列中。
    - `11aa87e1` 已持续运行 **23 小时+**（`6,743` 步、`10` 次压缩、`10.55 MB` 日志），虽然产出连续且响应正常，仍建议本步提交推送后做好交接切新会话。

## 2. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确纠偏指令

1. **勿中断在途 `plan-542.md`（`DX-7`）**：继续完成 `resolve.zx` 参数名修正、三阶段不动点、隔离 `smoke_stage1.py` 与 `copy_bytes.rx --no-cache` 复测、相关测试回归与提交推送。
2. **在后续诊断整改小步中排入并处理 `DX-8`（先补底座再大规模扩面）**：
    - `DX-8(1)`：增强 `privates/resolve_params.zx:49-65` 诊断文案（点明保留名原因与建议），并在 `packages/lint/src/` 补齐私有函数保留参数名检查（杜绝 lint 通过而全量自编译才挂）。
    - `DX-8(2)`：统一复用 `analyzer/capability/is_capability.zx` 消除 `hooks.zx` 与 `source_capabilities/resolve.zx` 的重复判定；并评估在 `core/type_table` 增加独立能力标记或 `Kind.Capability`（不改公开语法），配合 `enum Foo { capability }` 反例测试彻底消除撞车。
3. **交接提示**：`plan-542` 提交推送后保持干净工作区并在 `HANDOFF.md` 中列明 `DX-8` 与 `DX-6(2)`，便于衔接新会话（无人值守期间严禁向用户下达手动操作指令）。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
