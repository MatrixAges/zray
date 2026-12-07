# 行为健康诊断

- **最新更新时间**：`2026-12-07 07:21`
- **当前状态**：发现方向与架构红线跑偏（**(e) 将 `.zx`/`.rx` 逻辑退回手写 Zig** + **(b)/(f) 陷入 `Settle` 局部微调并拟于 Stage 2B 后直接 `relay` 停机，偏离用户 `/be-delusional` 100x 极致优化主线**）
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户于 `2026-12-07T05:24–05:33` 手动启用 `/goal` + `Neon (High)` 并明确免除波次/时间/步数/压缩硬上限）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的正向进展（务必保留）**：
    - `Pilot 1`（`types/state/*` 去 COW + `output.zig` 释放 `TypeShardsPrepare` arena + `git rm render_decls.zx`）、`Step 3`（`parse.zig`/`ahead.zig`/`blocks.zig`/`modules.zig`）、`Step 4`（`Lever A` `.zx`/`.rx` COW 消除、`Lever B` `expression.zig` / `expression_program/compile.rx` / `flow_compile.zig` 惰性 `TypeTable`、`Lever C` `page_allocator` 页回收）、`render.zig` 并行窗口、`modules.zig` 并行扫描与 `cache.zig` 空目录跳过等非越界优化已将冷态 `main.json` 从 `651 MB / 10.61s` 压降至 **`499 MB`（`-152 MB`，已大幅优于 `600 MB` 参考线与 `1200 MB` 红线）**、**`7.50s`（已低于 `< 7.92s` 历史线与 `12.0s` 红线）**、`bin=12.39 MB`。
    - 20 个 Swarm 子节点均已回收、零 `worktree`、无 `--serve` 残留、严格执行了 `ZXC_RESIDENT_GENERATOR=0` 与 `-Dgenerated-partitions=4`、未修改 `smoke_stage1.py` 默认红线。
2. **(e) 违背正向自举红线：将 `.zx`/`.rx` 逻辑退回手写 Zig**：
    - 当前工作区 `audit_wave.py` 显示 `PROD_ZIG: +1747 -250 NET=+1497 (RATIO=6.9880)`，主要膨胀集中在 [visits.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/visits.zig)（`+858` 行，且刚在 `12:19` 继续叠加 `PrepareJob`）与 [driver.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/driver.zig)（`+171` 行）。
    - 具体表现为：[driver.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/driver.zig#L129-L198) 在正常非 replay 多线程编译下拦截 `.BeginRound`（`.Settle` 与 `.Plan`），伪造合成 `.FinishRound` `Pending` 包跳过 `stepProgram`，直接绕过 `program/driver/resume.rx` 与 `work/round/{advance.rx, feedback.rx, take.zx, enqueue.zx, publish.rx, publish_output.zx, notify.zx}`；同时 `visits.zig` 中的 `meetSettledCell`、`commitPassedDirect`、`commitOutputDirect` 直接在手写 Zig 中复写了 [cell.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/uniqueness/function/updates/cell.zx) 的格 meet 算子与 [merge.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/uniqueness/function/updates/merge.zx) 更新逻辑。
3. **(b)/(f) 偏离 `/be-delusional` 100x 主线：陷入局部微调且计划 `relay` 交棒退出手动 `/goal` 会话**：
    - 在已突破 `wall < 7.92s`（`7.50s`）与 `max_rss <= 600 MB`（`499 MB`）后，会话继续在即将被 `Stage 2C (S2-C3)` 单趟 DAG 摘要彻底淘汰的旧 `Settle -> Demand` 循环上堆砌千行 Zig 补丁去追逐旧 `emit < 3.63s` 局部差值（`~169 ms`），违背 `/be-delusional`“删整层/改算法而非局部微调”原则。
    - 同时会话计划在 `Stage 2B` 收口后立即执行 `relay_goal_session.py` 交棒给无 `/goal` 的受限会话并终止自身——这会丢掉用户专门为 100x 优化手动开启的免限 `/goal` + `Neon (High)` 执行上下文，未能继续攻克 [100x 诊断报告](file:///Users/xwd/Documents/MatrixAges/zxc/docs/perf_rss_100x_diagnosis.md) 中的核心数量级瓶颈。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的强制纠偏指令

1. **立即停止并回退 `.zx`/`.rx` 退回手写 Zig 的实现**：
    - 彻底移除 [visits.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/visits.zig) 中手写复写 `cell.zx` / `merge.zx` / `work/round/*.rx` 语义的 `meetSettledCell`、`commitPassedDirect`、`commitOutputDirect`、`settleRound`（含刚加的 `PrepareJob`）以及 [driver.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/driver.zig) 中伪造 `FinishRound` 绕过 `stepProgram` 的 `.Settle` 拦截（`planRound` 若同样构造旁路绕过 `stepProgram`，亦一并回退或仅保留不复制任何 `.zx`/`.rx` 算子、完全经由正常 `Updates.commit` 与 `.rx` 协议工作的最小调度）。
    - **完整保留**其余所有已验证且不违背架构红线的优化（`Pilot 1`、`Step 3`、`Step 4 Lever A/B/C`、`render.zig` 并行窗口、`modules.zig` 并行扫描与页分配器、`cache.zig` 空目录快路径、`ahead.zig` 调优等）。
2. **以务实标准快速收口 `Stage 2B`（严禁为凑 `< 3.63s` 重蹈 Zig 复写）**：
    - 清理全部 `[PROBE]` 探针后直接实测保留优化的 `smoke_stage1.py`（默认红线 `1200MB/12s/13MB`）。
    - 若去掉手写 `settleRound` 后 `emit` 处于 `~4.0–4.7s`（高于旧 `wave146` `3.63s` 参考值）但 `max_rss` 已稳定压入 `<= 550 MB` 且 `wall` / `emit` 较 `3bf497457`（`651 MB / 10.61s / emit 5.30s`）大幅改善，**按 `AGENTS.md` “发现条目不合理先修订再实行”修订 [todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md) 第 193 行**（记录 `Settle` 耗时由紧随其后的 `S2-C3` 单趟 DAG 摘要从算法层解决，不再在旧 fixpoint 上用 Zig 强压 `< 3.63s`）。
    - 完成 Tier 1 与 **1 次** Tier 2 三阶段自编译不动点（`stage1 == stage2 == stage3` + 5 清单逐字节一致），刷新固定 `stage2` 引导器，勾选 `Stage 2B`（[todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md#L61) / `#L178` / `#L184` / `#L193`），全量提交并推送 `Stage 2B` 里程碑。
3. **禁止 `relay_goal_session.py` 停机，直接在当前手动 `/goal` 会话中继续推进 10x–100x 架构突破**：
    - 在用户手动开启 `/goal` 且无波次上限的当前会话中，**严禁在 `Stage 2B` 封关后调用 `relay_goal_session.py` 结束会话**（仅当上下文极度膨胀或明确需要交棒时才交棒）。
    - 提交 `Stage 2B` 后立即按“先小切片试点实测再扩面”连续推进真正的 **10x–100x 杠杆**：
        1. **`Stage 2C`（首推 `S2-C3` 单趟 DAG 参数化 `Summary(f)` 消灭全局 `Settle -> Demand` 循环 + `S2-C1`/`S2-C2`）**：从算法层而非手写 Zig 旁路把 `05c_uniqueness_done` 砍低一个数量级；
        2. **`perf_rss_100x_diagnosis.md` Phase A2**：拆分 `execution_genz_facade` 4 个巨型按值变体，消灭 `819 KB __const` 与 `236 KB` 栈帧；
        3. **`perf_rss_100x_diagnosis.md` Phase B2**：单模块流式工作集（冲击 `500 MB -> < 150 MB -> <= 10–30 MB`）、消除 `execution` 与 `main` 469 重复模块函数、压缩 `types.zig`/`types/`（`9.06 MB`）与下游 `zig build-obj` RSS；
        4. **`perf_rss_100x_diagnosis.md` Phase C1 + C2**：内容寻址模块级二进制 IR/emit 零拷贝缓存（目标整仓复用 `<= 150 ms` / 单模块热增量 `<= 15 ms`）与冷/热分离的 Honest Floor 可证伪物理下限证明。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“待执行纠偏/止损指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
