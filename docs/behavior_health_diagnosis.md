# 行为健康诊断

- **最新更新时间**：`2026-12-23 11:08`
- **当前状态**：**健康 / 无待处理纠偏项（`09:05` 路径前缀特判已于 `BT-6` 清除；`BT-6`/`BT-7`/`BT-8` 完整交付，用户 `10:16` 指示「关闭codex委托者」已生效，当前 `BT-9` 在途验证顺利；仅登记 `DX-38(2)` 新增落点与 `smoke` 耗时裕量观测）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上轮异常复核（全部已清零）

- **`09:05` `DX-38(1)` 路径前缀特判已彻底清除（`7ddd78c14`）**：
    - `packages/compiler/src/rx/analysis/state_hooks/listener_plan/check_callee_stores.zx` 已无 `"$store.std/src/test_doubles/"` 白名单，全仓 `packages/{compiler,genz,cli}/src` 搜索 `test_doubles` 为 `0` 命中。
    - `packages/compiler/src/rx/analysis/context/validate_cap_provider.zx` 已统一复用 `capability_descriptors.zx`。
- **用户新指令响应到位**：`10:16` 指示「关闭codex委托者」后，`42ad964ff` 已将 `AGENTS.md` 切回 `CODEX_DELEGATION=off`，`plan-588`（`BT-9`）已采用 3 路内置 `Gemini Hydrogen (High)` 子代理完成并全部清理回收。
- **阶段交付节奏健康**：`BT-6`（`+2,798/-131`）、`BT-7`（`+4,052/-4`，零 prod Zig）、`BT-8`（`+2,223/-104`）均按完整模块交付；`BT-9` 编译器单测、`bootstrap-stage` 与 `smoke_stage1.py`（`11.63s / 426MB / 14.60MB`）已过，正在跑 `packages/cli` 构建与测试。

## 2. 本轮实证观察（`(g)` 源码深挖，已合入 `DX-38`）

1. **`DX-38(2)` 结构体展开覆写死性盲区新增 13 处落点（合计 38 处 `copy(...)`）**：
    - 除 `std:test/{fs,log}` 既有 25 处外，`BT-8` `packages/std/src/secure_map/{set,delete}.zx` 新增 9 处（`set.zx:15,26-29`、`delete.zx:22-24,46`），`BT-7` `packages/test/src/verify/fsm/push_transition.zx:25-28` 新增 4 处，根因仍为 `packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx:23-47,76-94`。
2. **同型 `.map()` `WarningKind.ListMap` 误导（已补入 `DX-38(2)`）**：
    - `packages/compiler/src/rx/analysis/context/remap_cap_types.zx:68,69,145` 是全仓仅有的 3 处 `copy(...).map(...)`，经查源于 `packages/genz/src/analysis/loop_copy/classify_expr.zx:197` 对 `TransformKind.Map && same_type` 触发 `WarningKind.ListMap`（邻文件 `cap_type_order.zx:16` 异型 `.map()` 无需 `copy()`）。
3. **小项记录（非阻断）**：
    - `smoke_stage1.py` 峰值内存稳在 `426–429MB`，但耗时较 pinned `w579`（`11.37–11.39s`）上移至 `11.63–11.67s`（距 `12.0s` 硬红线仅余 `0.33–0.37s`），后续 `BT-10+` 需盯紧裕量；体积 `14.28MB → 14.60MB`（信息性记录）。
    - `packages/compiler/src/rx/analysis/context/test_tier/classify.zx:130-132` 将 `std:sys/crypto` 的 `__zx_cap_*`（含 `blake3File`/`blake3UpdateFile`）统一标为 `"random"`，不影响 `HostEffectful` 分类安全性，后续可顺手细分为 `"fs"`/`"random"`。

## 3. 后续建议

- 继续原任务收口 `BT-9` 并按既定队列推进 `DX-37` / `BT-10+`（无需重开会话或调整门限）；`DX-38(3)` 仍维持“待用户确认后启动实现”，勿擅自放宽。
- `DX-38` 已由监控员安全原地更新至 [docs/todos_self_hosted.md](todos_self_hosted.md)，无需重复追加。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
