# 行为健康诊断

- **最新更新时间**：`2026-12-22 19:08`
- **当前状态**：**轻度偏航（无硬止损指令；先稳妥收尾 `plan-571` 并严守耗时红线，禁止继续在业务热路径扩散手动 `copy(...)`，后续立即按 `DX-32` 收口零拷贝共享降级；严禁切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 实证异常核实

1. **硬拒绝替代共享降级引发热路径堆拷贝扩散（核心 `(g)` 信号）**：
    - `plan-571` 的 `DX-29` 在 `packages/genz/src/analysis/uniqueness/function/summary/outputs.zx:24-31` 与 `transfer/call_held_slots.zx:26-33` 对跨字段/容器元素自别名槽位一律置 `aliased_bit = 8`、`Knowledge.None` 并返回 `null` 硬拒绝，未走 `docs/todos_self_hosted.md` `DX-29` 原先给出的 `.cap = 0` 写时复制共享降级路径。
    - 截至目前工作树已在 `genz`/`compiler` 热路径新增 **23 处 `copy(...)`**（含每步执行的 `read_sync.zx`、`save_symbols.zx`、`apply_scope_setup.zx`、`handle_start_borrow.zx`、`sort_transform_input.zx`、`finalize_reply.zx`、`publish_prelude.zx` 及 `advance.zx`/`apply_statement.zx`/`resume_scan.zx`），且 `owned_iter_cache.zx:21,24` 将原本单次 `cloneMap(iter)` 改成了双倍 `cloneMap(iter)`。
2. **冷启动耗时余量明显收窄与多轮返工**：
    - `05f3b318d`（`w570-stage3`）空闲 3× `smoke_stage1.py` 为 `11.32s / 11.34s / 11.27s`（均值 **`11.31s`**，峰值 RSS **`432–434 MB`**）。
    - `w571-stage1` 一度飙升至 **`13.94s / 13.80s`**（越过 `12.0s` 红线），去重扫描后回落至 **`11.70s`**（峰值 RSS `425 MB`），仍比 `w570-stage3` 慢 **`+0.39s`**、距 `12.0s` 红线仅余 **`0.30s`**（且尚未在最新 23 处 `copy(...)` 合入后重新 3× 空闲实测）。
    - 过去约 75 分钟内已连续执行 **6+ 轮**重建与定向重测追修共享冲突，当前最新一轮 `test-dx123` 失败 **6/16**（注意先确认 `cli/zig-out/bin/zxc` 已用新 `w571` 构建）、`test-dx46` 失败 **4/13**（含测试夹具 `.spacing`/`.style` 与循环用例）。
3. **新检测器两处局部隐患**：
    - `packages/genz/src/analysis/loop_copy/slot_origin.zx:37` 与 `trace_return.zx:31` 在 `depth >= 16` 时静默返回 `in.origins` / `false`，深层嵌套可能漏报真实别名。
    - `packages/genz/src/analysis/loop_copy/result_aliases.zx:179-216` 在重复候选分支仍留有 `candidates.some(...) × path.some(...)` 嵌套扫描。

## 2. 纠偏与后续指令（不打断在途修复，严守零拷贝北极星）

1. **先稳妥验证收口当前 `plan-571`（`DX-28`/`AR-12`/`DX-29` soundness/`DX-30` Phase 1/`DX-31`）**：
    - 优先修完 `test-dx123`（6 处）与 `test-dx46`（4 处，注意夹具排版与风格）失败；
    - 在最新代码上做 **空闲隔离 3× `smoke_stage1.py`**，确认每轮严格 `<= 12.0s / <= 1200 MB`（**严禁**以 `--max-wall-s 60.0` 或 `--allow-perf-regression` 作为验收口径）；若超过 `12.0s` 则立即暂停业务热路径 `copy(...)` 扩面并先处理 `DX-32`；
    - **禁止**继续为通过新检测器在更多业务热路径机械追加 `copy(...)` / 双倍 `cloneMap`。
2. **已自动排入 `DX-32`（[docs/todos_self_hosted.md](todos_self_hosted.md)）**：
    - `plan-571` 收口（并完成 `DX-30` Phase 2）后，优先推进 `DX-32`：在 `genz` 接通 `.cap = 0` 自动共享降级替代硬拒绝、回退 `read_sync`/`save_symbols`/`apply_scope_setup`/`owned_iter_cache` 等热路径非必要堆拷贝，并把 `depth >= 16` 改为保守标记/去环记忆化、消除 `result_aliases.zx` 嵌套扫描。
3. **非阻断小债提示**：
    - `packages/lint/src/policy/advisory.zx:265,282` 的局部常量 `13`/`14` 仍与 `packages/cli/src/cli/lint/policy/const.zx:27-29`（`large_input`/`prefer_loop_throw`）重复，后续顺手收口到单一共享常量文件即可。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
