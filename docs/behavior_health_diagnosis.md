# 行为健康诊断

- **最新更新时间**：`2026-12-30 15:03`
- **当前状态**：**健康 / 无待处理止损项（`w703-w705` 已稳定交付，`plan-706.md` 单测正向推进 `76->77->78/79`；新登记 `DX-116` 与 `DX-117` 至 [todos_self_hosted.md](todos_self_hosted.md)，建议顺手消除未提交的逐字克隆后再合入或排入后续收敛里程碑）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论

1. **已交付成果（`11:04 -> 15:03`）**：
    - `7b7b30b0f`（`wave-703.md`）：完成 `DX-114` 按参数 `*const T` 借用与字段借用预分析，晋升冷启动三阶段 `w703-stage3`（`15.62 MiB`，`BIT_EXACT=PASS`，`smoke_stage1=12.00–12.28s / 272–273MB`）。
    - `840e8b9b9`（`wave-704.md`）：完成 `KIT-6C`（`cow_prelude` + `stack_arrays`）与 `DX-115`（修复 `smoke_stage1.py` 曲线解析盲区），`smoke_stage1=12.00s / 273MB`（`rss_curve -0.1%`、`wall_curve -0.9%`、`norm_vs_w703 -1.0%`）。
    - `64b8f926a`（`wave-705.md`）：完成 `KIT-6D`（激活 `stack_arrays` + 5 条单测），18 个模块启用 **32** 个栈缓冲，`>1.50x` Blood RSS 离群项由 **6** 压至 **3**，`smoke_stage1=11.95s / 273MB`（`rss_curve -0.1%`、`norm_vs_w704 -0.5%`），`37/37` 基准全绿、`PROD_ZIG=+0`、`packages/kit/` 与 `packages/website/` 零改动。
    - `.zig-cache` 总量从 `48.0G` 回落至约 **`29.0G`**（`compiler 14G`、`test 9.4G`、根 `5.6G`），已大幅瘦身。
2. **在途 `plan-706.md`（`KIT-6E`）进展与新发现的 `(g)` 复用/重复问题**：
    - `test-cz1` 连续收敛（`76/79 -> 77/79 -> 78/79`），当前仅余 `axpy` 切片读写去重一条待修，属正常调试。
    - **`DX-116`（未提交克隆，优先建议提交前收敛）**：`packages/genz/src/analysis/uniqueness/order/placement_call_pass_through.zx`（256L）经 `diff -u` 核实几乎逐字复制了 `placement_mut_read_only.zx`（313L）的 `isInternalPureFn`、`scanFnExprs`、`isReadOnlyListOp`、`anyArgTainted` 与 BFS 循环，仅省略 `storageFree`/`allNonMutParamsValueFree` 并放宽 `ListUpdate` 不查 `taint_buf`。
    - **`DX-117`（平行实现与提示）**：新增 `packages/genz/src/analysis/iteration/hoist/`（15 文件 / 2,154L）中 `is_unsigned.zx`（29L）平行重复 `bounds/unsigned.zx`（20L），`{walk_scopes,peel}.zx` 与 `Alias = { sym, expr }` 未复用 `bounds/unwrap_scopes.zx` / `ir/unwrap_scopes.zx`；另 `safety.zx:47` 在循环内传 `mut s.inner_syms` 给 `collectScopeSyms`，触发编译器 `hint[borrowed-param-cow-copy]`。
    - 注：`analyze.zx:203` 的 `copy(body_bound)` 系因 `body_bound` 被 `full_env` 跨 `collectChecks` 持有且已加 `cond_walk.bound_syms.is_empty` 分支守卫，属合理所有权语义保护，非缺陷。

## 2. 建议动作（不阻断当前 `plan-706.md` 收尾）

1. 完成 `test-cz1` 剩余 `axpy` 1 条用例，并通过 `smoke_stage1.py` 与 `37/37` 隔离基准。
2. 如改动面可控，可在提交 `plan-706.md` 前（或紧接的独立清理里程碑）按 [todos_self_hosted.md](todos_self_hosted.md) `DX-116` 参数化合并 `placement_call_pass_through.zx` 与 `placement_mut_read_only.zx`；`DX-117` 留待 `plan-706.md` 稳定后独立收敛（避免在功能优化提交里混入大范围重构）。
