# 行为健康诊断

- **最新更新时间**：`2026-12-25 03:06`
- **当前状态**：**轻度跑偏（`(d)` 迭代期连续 4 轮跑三阶段自编译 + `(b)` 并发窗口乘子震荡）；新增 `(g)` 深挖待办 `DX-52`（因 `docs/todos_self_hosted.md` 正被 `82418bf2` 修改，先在此登记由活跃会话合入）**。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期用户最新指令与硬红线

1. **后置底层系统与内核级能力规划（`02:06 – 02:26`，`82418bf2` 已更新 `docs/user_request.log` [358]-[359] 与 `docs/todos_self_hosted.md`）**：
    - 新增 [docs/zx_low_level_system_and_kernel_plan.md](zx_low_level_system_and_kernel_plan.md)（`SYS-0..8`，严格后置，不打断当前自举与内存/速度主线）；所有介绍相关用法的文档处必须醒目警示属于 Low-Level API（不适用于一般业务，大量使用须拆出独立子包隔离），且不要在合法底层调用处刷编译警告。
    - 之前已登记的 `FD-0..8`（`for` 空间并行内核）与 `MP-1..6`（`~scope/pkg` + 模块路径简化）同样保持原排期；`DX-49` 已并入 `docs/todos_self_hosted.md:612`。
2. **编译耗时零退化硬红线持续生效**：
    - 严禁通过缩小多核并发度或过窄并发批次窗口换内存；`RSS-1` 每一子项须在严格空闲环境下验证 **RSS 净下降且墙钟持平或更快（`<= 10.51s`）**，变慢即淘汰。

## 2. 本周期实证异常与纠偏指令

1. **`(d)` 迭代中途连续 4 轮跑完整三阶段自编译（浪费 ~15–20 分钟）**：
    - 实证：`plan-608` 在 Pass 1、Pass 2、Pass 3 及当前 Pass 4 每一轮都在 `smoke_stage1` / `ZXC_PROFILE=1` 达标前就串联重编了完整的 `w608-stage1 -> stage2 -> stage3`，违背 `AGENTS.md` §4“迭代中途严禁反复重跑三阶段自编译，仅在 `stage1` 先过硬门禁后于封口前跑 1 次”。
    - **纠偏指令**：待当前已进入收尾测速的 Pass 4 完成后，**后续所有优化/修复迭代一律只重编 `stage1` 并用 `smoke_stage1.py --bin <stage1>` + `ZXC_PROFILE=1` 测速验证**；仅在确认达标、准备最终提交封口时才执行 **1 次** `stage2 -> stage3` 逐字节一致性校验。
2. **`(b)` `preview.zx` 并发窗口乘子震荡风险**：
    - 实证：`packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx:16` 在 Pass 2–4 间按 `workers * 8 -> 4 -> 8 -> 6` 反复调整，Pass 2 `workers * 4` 曾导致墙钟由 `10.51s` 退化至 `10.74s`（Pass 3 恢复 `workers * 8` 为 `10.59s`）。
    - **纠偏指令**：对 Pass 4 的 `workers * 6` 严格执行空闲 3× 测速与 `workers * 8` 对照；一旦 `avg wall > 10.51s`，**立即恢复 `workers * 8`**，严禁用缩窄并发窗口换取 RSS 数字。

## 3. 本周期 `(g)` 深挖待办（待 `11aa87e1` 安全合入 `docs/todos_self_hosted.md` `DX-*`）

> 写入前查得 `git status --short -- docs/todos_self_hosted.md` 为 `M`（由 `82418bf2` 更新 `FD-*` / `SYS-*`），按并发安全规则暂在此记录，请在下次提交前原样并入 `docs/todos_self_hosted.md`（不带波次编号）。

- [ ] `DX-52`：拆分 `uniqueness/function/prepare/retain.zx` 胖 `Facts` 返回类型，物理移除 7 个始终清空的字段（零新公开语法；归类：**过渡桥税 / 冗余类型契约**；协同 `RSS-1c`/`RSS-2b`）：
    - **实证根因**：`packages/genz/src/analysis/uniqueness/function/prepare/retain.zx:1-57`（由 `packages/genz/src/zx/uniqueness/program/bodies.zig:80,128` 经 `uniqueness_prepare_retain` 调用）与 `prepare/model.zx` 共用同一份 `Output = Facts`，但将 `nodes.finish`、`nodes.region` 及 `regions.{parent,fork,arm,depth,returns}` 全部填成 `empty_u32`/`empty_bool` 占位空切片。downstream 调用方看到的是语义上“看似有数据、实际恒空”的胖结构体类型，同时在每个 `owner.create(Facts)` 槽位保留 7 个空切片头（`~112 B × ~6,200` 个函数体）并埋下误索引风险。
    - **第一性原理改法**：在 `packages/genz/src/analysis/uniqueness/function/prepare/` 将 `Facts` 拆为裁前中间图类型与裁后 `RetainedFacts`（物理删除上述 7 个字段），同步更新 `uniqueness_prepare_retain` 与 `bodies.zig` 持有类型；验收：`retain.zx` 不再存在 `empty_u32`/`empty_bool` 占位，`compiler`/`genz` 测试与三阶段自编译全绿。

## 4. 本轮提交顺手收口项

- 当前 `plan-608` 达标提交时，按全量收口规则一并提交 `docs/user_request.log`、`docs/todos_self_hosted.md`（顺带合入上方 `DX-52`）、`docs/zx_indexed_field_and_for_kernel_plan.md` 与 `docs/zx_low_level_system_and_kernel_plan.md`，确保工作区干净。
- 当前活跃主会话名下仍有 100 条历史闲置子会话记录（0 条运行中），后续每批子代理收尾继续及时清理。
