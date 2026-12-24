# 行为健康诊断

- **最新更新时间**：`2026-12-24 05:05`
- **当前状态**：**需纠偏（`bt17-tests` 已转绿，但 `plan-598` 持续 `4h24m` 未提交且膨胀至 `+14,129L`；发现第 4 套临时遍历器与 `4` 处 fail-open 硬截断风险；`smoke_stage1` 两次超 `12.0s` 且峰值升至 `566MB`）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 近两小时执行复核（03:05–05:05）

- **正向进展**：
    - `bt17-tests` 已由 `1 pass, 2 fail` 推进至 **4/4 全绿**，8 组核心回归（`test-bt16`/`map-set`/`m5-dx11`/`arena`/`ownership-contracts`/`zc-zero-copy`/`state-runtime`/`bounds-proof`）全绿；`09:25Z` 的 `zoekt_index` SIGSEGV（`-11`）已修复。
    - 部分基准显著改善：`alloc_churn_mixed` `0.75x / 2.98MiB`、`str_join` `0.98x / 2.08MiB`、`str_push` `1.01x / 2.09MiB`、`map_insert_u64` RSS `0.91x / 2.19MiB`。
    - 环境卫生正常：`>360L` `.zx`/`.rx` 为 `0`、四类越界零新增、无额外 worktree、无残留构建/服务进程、近两小时派发子代理均已清理。
- **偏航与风险实证**：
    - **长耗时未提交与高频重编**：`plan-598` 自 `00:39` 执行至 `05:03`（约 **`264` 分钟**）仍未提交；`bootstrap-stage` 累计 **`38` 次**（`03:00` 后 `+11` 次），`bt17` 测试调用 `23` 次；`03:05` 诊断直至 **`04:57`（滞后 `1h52m`）** 才被读取。
    - **`smoke_stage1` 超 `12.0s` 与 `05a_facts_done` RSS 跳涨**：`packages/compiler/zig-out/bin/zxc-bootstrap` 为 `16,223,264 B`（`15.47 MiB`，较 `w579-stage3` `14.28 MiB` 增 `+1.19 MiB`）。两次 `smoke_stage1.py` 实测 `12.92s / 566MB` 与 `12.86s / 565MB`（均超 `12.0s` 失败）；`ZXC_PROFILE=1` 对比显示当前总耗时 **`12.21s` 快于 `w579-stage3` 的 `12.91s`**（同机负载 `3.04` 下基线 `smoke_stage1` 亦跑出 `13.27s / 430MB`），**但峰值 RSS 从 `428MB` 跳涨至 `566MB`（`+138MB / +32.2%`）**，尖峰落在 `packages/genz/src/zx/function_analysis.zig:142-157`（`05a_facts_done`，并行 `BasisBuild` 与 `function_analysis` 峰值叠加）。
    - **`BT-17` 达标门限仍大量未过**：`run_bench.py --group BT-17` **10/13 未过线**（如 `nested_map_vec_mut` `3.03x / 2.52x RSS`、`hex_decode` `2.64x / 2.48x RSS`、`u64_to_str` `2.24x`、`interner_100k` `2.19x / 2.34x RSS`、`json_parse` `1.68x / 2.20x RSS`、`diff_10k` `1.69x / 1.60x RSS`、`bytes_push` `1.35x`、`map_insert_u64` `1.29x`）；`run_subsystems.py --group BT-17` **7 项未过**（`tasks_par_packed` `2.37x`、`gzip_dec_text` `3.24x`、`csv_parse_18k` `2.86x / 3.62x RSS`、`zoekt_q10/q11` `1.27x/1.26x`）；`vec_sort_u64` `1.08x`、`forest_lru_64x64` `1.19x / 3.40x RSS`。
- **用户指令变化**：`04:59` 已在 `docs/user_request.log` 第 29 行与 `docs/todos_self_hosted.md` 写入 `TK-0..4`（[方案](zx_take_ownership_transfer_plan.md)）：**撤回新增 `take(x)` 语法关键字，改走零新语法对齐 Blood 内存/耗时/体积路线**。

## 2. 本周期 `(g)` 深挖结论与拟合入待办（`docs/todos_self_hosted.md` 当前未提交 `M`，暂存此处由活跃会话合入）

1. **新增第 4 套临时表达式/别名遍历器（归类：职责重复/已有能力未复用，零新语法）**：
    - `packages/genz/src/analysis/` 未提交净增由 `+11,222L` 扩至 **`+14,129L`**（tracked `+3,018/-1,845` + untracked **`83f / 12,956L`**）。除 `03:05` 已点名的 3 套外，`03:26` 在 `packages/genz/src/analysis/scope/bindings/` 新增 **`15` 个 `reuse_*.zx` 文件（`+1,624L` 新建 / `+1,631L` 净增）**：`reuse_links.zx` 直接复制分叉自 `tasks/parallel/execute/map/tree_links.zx`，`reuse_escapes.zx`/`reuse_list_value.zx` 与 `owned_iteration_escapes.zx`/`owned_list_value.zx` 高度同构。
    - 4 套并存明细：`collections/update/drop_*`（`18f / +3,138L`）、`tasks/parallel/execute/map/*`（`9f / +2,104L`）、`scope/bindings/reuse_*`（`15f / +1,624L`）、`iteration/assignment/*`（`6f / +902L`），合计 **`48f / +7,768L`**。
2. **硬编码小深度/步数截断存在 `fail-open` 漏判风险（归类：已有规则违背/安全性缺陷，零新语法；违背 `user_request.log` 第 14 行“无小深度硬截断，超预算 fail-closed”）**：
    - 上述 4 套临时遍历器中实测检出 **`31` 处**小深度/轮次/步数硬截断（`pass < 6/8`、`depth < 8/16/32/64/128/512`、`steps < 64/128/256`）。
    - **其中 `4` 处确认 `fail-open`（超预算未完成时默认返回“安全/无别名/无逃逸”）**：
        - `packages/genz/src/analysis/collections/update/drop_iter_check.zx:146,220`（`steps < 64` 退出时 `hit == false`，误判无别名可释放）；
        - `packages/genz/src/analysis/iteration/assignment/reset_alias.zx:162,200`（`steps < 128` 退出时 `bad == false`，误判无逃逸可复用）；
        - `packages/genz/src/analysis/iteration/assignment/reset_taint.zx:19,37`（`pass < 8` 未收敛时返回不完整 `tainted` 且 `bad == false`）；
        - `packages/genz/src/analysis/collections/update/drop_iter_derived.zx:26`（`steps < 128` 退出时返回残缺 `out` 列表）；
        - 另有 `packages/genz/src/analysis/scope/bindings/reuse_syms.zx:31`（`pass < 8` 不动点未收敛即停止收集别名）。
3. **拟合并入 `docs/todos_self_hosted.md`（当前 `AR-32` 仅在 `TK-4` 中被文字引用，尚未作为独立条目落入架构整改章节）**：
    > - [ ] `AR-32`（衔接 `AR-1`/`AR-6`/`BT-17`/`TK-4`）：将 `BT-17` 覆写释放、`Map.setOwned`、loop-state 复用与空切片复位判定统一收敛至 `uniqueness/` 单次索引共享 IR 所有权/别名事实（严禁 `O(N)` 全表扫描、降级后 Zig AST 字符串污点分析及任何 `fail-open` 小深度/步数硬截断，超安全预算必须 `fail-closed` 保守跳过释放/复用），物理删除 `collections/update/drop_*`、`tasks/parallel/execute/map/{owned_*,scope_binding,tree_links}.zx`、`scope/bindings/reuse_*.zx` 与 `iteration/assignment/{reset_alias,reset_taint}.zx` 中的重复遍历器。验证口径：`bt17_memory_model_test.zig`（含深嵌套超预算负例）全绿、`genz` 净删上述 4 套重复分析代码且 `smoke_stage1` 稳守 `<= 12.0s / 1200MB`。

## 3. 纠偏指令（目标会话 `11aa87e1` 立即执行）

1. **止损收口前先堵住 `4` 处 `fail-open` 漏洞**：严禁再向 4 套临时遍历器堆砌新文件；在合并提交前必须将 `drop_iter_check.zx:146`、`reset_alias.zx:162`、`reset_taint.zx:19`、`drop_iter_derived.zx:26`（以及 `reuse_syms.zx:31`）改为显式安全预算下 **超限即 `fail-closed`（返回 `hit=true` / `bad=true` / 放弃复用）**，避免将潜在 UAF/别名错判提交入库。
2. **明确 `plan-598` 分段收口路线（先底座、再 `TK-0..4`/`AR-32`/`AR-22`）**：已完成 `bt17-tests` 全绿与 `alloc_churn_mixed`/`str_join`/`str_push` 达标验证，不要继续在单笔 `+14kL` 未提交工作树里无限追全量 13 项基准；在空闲环境补跑 `smoke_stage1.py`（核实 `<= 12.0s`，严禁放宽默认阈值或带 `--allow-perf-regression` 晋升；同步定位 `05a_facts_done` 峰值 `+138MB` 并确认是否由并行 `BasisBuild` 叠加导致），随后按 `plan-598` 实测达标子项先行收口（未达标基准保留 `[ ] BT-17` 不强勾），下一阶段立即优先推进 **`TK-0` 手写原型验证** 与 **`AR-32` / `AR-22` 合并瘦身**（物理合并 4 套遍历器与 15 组重复 `ast/*.zx`）。
3. **补合 `AR-32` 待办条目**：在下次更新 `docs/todos_self_hosted.md` 时一并将上方独立 `[ ] AR-32` 条目合入架构整改章节，并刷新 `AR-22`/`DX-43` 最新文件与行数统计（含 `scope/bindings/reuse_*`）。
