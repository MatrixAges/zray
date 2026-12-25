# 行为健康诊断

- **最新更新时间**：`2026-12-24 23:06`
- **当前状态**：**健康 / 无跑偏纠偏项；新增 `(g)` 深挖待办 `DX-49`（因 `docs/todos_self_hosted.md` 正被 `cc1fd169` 修改，先在此登记由活跃会话合入）**；在途 `plan-606`（`RSS-1a`）已正确止损并启动 `w606-stage1 -> w606-stage2` 重编。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 用户最新指令与硬红线（22:01 – 23:00）

1. **两阶段内存压降独立方案与排期已就位（22:01 – 22:02）**：
    - 独立执行文档：[docs/zx_rss_optimal_execution_plan.md](zx_rss_optimal_execution_plan.md)，已登记至 [docs/todos_self_hosted.md](todos_self_hosted.md) **`RSS-1..2`**：
        - **第一大阶段（`RSS-1a..1e`）**：保持整图常驻架构不变，削平 `04->05b` `617 MB`、`02a->03e` `407 MB`、`05c` `310 MB`、`06b` 尾页并清零一次性模式通用堆 `~70 MB` 扣留空壳页（目标先破 `235–250 MB`、再收敛至 `165–190 MB`）；
        - **第二大阶段（`RSS-2a..2d`）**：协同 `BIR-0..3`、`BS-1/4/5`、`MVS-5/6` 冲刺 `85–110 MB`（用户工程 `25–35 MB`）。
2. **编译耗时零退化硬红线（变慢即淘汰）**：
    - 严禁通过缩小多核并发度或过窄并发批次窗口换内存；实施 `RSS-1` 与 `RSS-2` 每一子项时，必须在严格空闲环境下做 3× `ZXC_PROFILE=1` + `smoke_stage1.py` A/B 实测：只有 **RSS 净下降且墙钟耗时持平或更快** 才可合入；变慢即回退。
3. **模块路径四种简化语法与作用域包正交化（22:50 – 23:00，独立对话 `cc1fd169` 已落方案与待办）**：
    - 已新增 [docs/zx_module_path_prefixes_plan.md](zx_module_path_prefixes_plan.md)、`docs/todos_self_hosted.md`（`MP-1..6`）与 `docs/user_request.log` 末行（作用域包改用 `~scope/pkg`，`pkg.yaml` 保留 `prefixes` 与 `@name/`，配合 `..N/`、`^dir/` 与文件级 `import prefix`/`<Prefix>`）；与 `plan-606` 代码改动无冲突，当前仅待本轮全量提交时一并收口（`MP-*` 排在 `RSS-1` 之后按序推进）。

## 2. 本周期 `(g)` 深挖待办（待 `11aa87e1` 安全合入 `docs/todos_self_hosted.md` `DX-*`）

> 写入前查得 `git status --short -- docs/todos_self_hosted.md` 为 `M`（由 `cc1fd169` 更新 `MP-1..6`），按并发安全规则暂在此记录，请在下次提交前原样并入 `docs/todos_self_hosted.md`（不带波次编号）。

- [ ] `DX-49`：收口双套 `Arena` 契约分叉并补齐 `cross_arena` 调用脱离摘要（零新公开语法；归类：**过渡桥税/架构分叉 + 已有能力未接通**；协同 `RSS-1e`/`BS-1a`/`BIR-0..2`）：
    1. **双套 `Arena` 语义分叉与跨区误释放风险**：`packages/core/src/memory/arena.zig`（`zx.Arena`，358L，单线程 bump、`min_addr`/`max_addr` O(1) `contains`、`free` 仅回收尾块）与 `packages/genz/src/analysis/arena_runtime/` 生成的 `zx_abi.zx.Arena`（含 `inline_buf[1024]`、8 档 `free_heads` 侵入式空闲链表与 `direct_head` 双向链表，但 `free` 缺乏跨区地址归属校验）是两套并存实现；混用跨区切片会向他人内存写入 freelist 指针导致结构污染、争抢与 `InternalOverflow`。改法：明确区分命名与契约（如 bump-only `Arena` vs 带 freelist 的池化分配器），并在 `arena_runtime` `Debug`/校验态补 `ownsPointer` 归属检查或统一收口至单一权威内存契约；验收：交叉传入外部切片立即命中校验报错、`generated.zig`/`basis.zig` 等宿主入口无混接隐患。
    2. **`cross_arena` 缺过程间脱离摘要迫使 `parallelMap` 手工上提 `copy(...)`**：`packages/genz/src/analysis/uniqueness/order/placement/cross_arena.zx:227-243`（`isOwnedSeed`）把所有 `ExpressionKind.Call` 无差别视为当前域拥有种子，无法识别“辅助函数内部已对外部 `allocator` 执行 `copy(...)` 脱离”的返回路径，导致即便 `placement_candidate.zx` 放开 `TransformKind.ParallelMap`，业务 ZX（如 `facts/sources/collect.zx`、`uniqueness/flow/solve/run_layer.zx`）仍须把 `copy(...)` 手工内联到 `parallelMap` lambda 体才能消除 `_ = zx_scratch_allocator;`。改法：在 `cross_arena`/`placement`（协同后续 `BirSummary`）增加最小调用级返回/参数借用 `zx_scratch_allocator` 摘要；验收：调用内部已 `copy(...)` 脱离的辅助函数时不再退回 `_ = zx_scratch_allocator;`。

## 3. 执行指引

1. **继续完成 `plan-606`（`RSS-1a`）**：已核实删除 `direct_guard.zx` 安全有效（`emit_resize.zx:189-196` 在 `new_is_large == false` 时直接 `return false`，大节点不会缩回小块区间）。正常跑完 `w606-stage1 -> stage2 -> stage3`、3× 空闲 `ZXC_PROFILE=1` + `smoke_stage1.py`（核实 `04 -> 05b <= 240MB` 且墙钟持平或更快）及测试套件。
2. **全量提交前顺手清理**：将上方 `DX-49` 并入 `docs/todos_self_hosted.md`（与 `cc1fd169` 已写入的 `MP-1..6`、`docs/zx_module_path_prefixes_plan.md`、`docs/user_request.log` 一并全量提交推送）；并记得在每批 Codex 转发子代理完成后及时执行 `manage_subagents(Action="kill", ...)`（当前主会话名下累计 100 条历史闲置子会话记录，0 条运行中）。
