# 行为健康诊断

- **最新更新时间**：`2026-12-27 21:03`
- **当前状态**：**健康（无止损项；`MVS-6/7` 与 `DX-81/82` 已高质量收口，勿中断当前 `plan-664` 的 `BT-12` 排查；但须在提交 `plan-664` 前按下方 3 条实证纠偏收紧在途改动，并随后安排 `DX-83`）**。
- **目标会话**：`fa2c8bf9-7b2c-44d0-9c53-a563aec769e0`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（19:03–21:03）

- **进展与成果**：
    - `0392f33c2`（19:11）：完成 `MVS-6/7`（共享 `LineMap`、`mut` 陷阱 lint 规则与四语种文档同步，37 文件 `+1647/-401`）。
    - `dea1e0a07`（19:44）：严格落实上周期诊断建议，完成 `DX-81`/`DX-82`、`genz` `AstState` `mut` 构造收尾、`sameSpan` 去重与双表体积符号补齐（53 文件 `+637/-1529`，净删 **892 行**）；`w663-stage1` `14.29 MiB`，3x 冒烟 **`10.08–10.18s / 254–255MB`**。
    - 响应用户 20:38 新提问（“怎么还需要追踪 是不是报错信息不够完善”）：已先用中文正面回复，定位 `cli` 漏传 `-Dstage0` 退回旧 `seed.tar.gz`，并为 `generate_parser.zig` 与 `resident/modules.zig` 补上了部分阶段报错上下文。
    - 本周期派发 6 个子代理已全部清理（32 个历史子会话均已空闲，无闲置挂起）；零多余 worktree、零残留 `--serve` / 孤儿 `zig` 进程。
- **实证问题与风险（触发 `(g)` 源码分析）**：
    1. **`reduction/lower.rx` 未向 `condition.zx` 传入 `proven_bounds`**：`emit_assembly.rx:66-70` 已将 `proven_bounds` 传入 `lower.rx`，但 `lower.rx:15-24` 未传给 `condition.zx`（`condition.zx:15-21` 的 `Input` 亦无该字段），仅传给了 `body.zx:32`。当前 `test-simd-vectors` **4 pass / 3 fail**（早期曾 `SIGABRT`），诊断中 `v1_lim_len`/`v2_lim_direct`/`v3_elem_direct`/`v4_in_n`/`v6_lim_in_state` 均 `Vector=0`、`v2_lim_direct` `IOB=3`。
    2. **`bounds/` 在途膨胀 22 个新 `.zx` 文件且存在无索引全程序扫描与微碎片**：`packages/genz/src/analysis/bounds/` 从 `85` 增至 **`107` 个文件**，含 9 个 27–81L 微碎片（`entry_scan_has_call.zx` 27L、`entry_intersect.zx` 47L、`entry_scan_utils.zx` 59L、`entry_rel_find.zx` 67L、`sum_sub.zx` 67L、`entry_rel_slots.zx` 73L、`entry_scan_intersect.zx` 74L、`preserves_call.zx` 74L、`entry_rel_merge.zx` 81L）；`entry_facts.zx:41,72-110` 对每个内部函数重复扫描全程序所有函数（上限 `16384`），`entry_scan_has_call.zx` 线性无索引扫全表，`entry_intersect.zx` 嵌套 `O(N*M)`，且 `bounds_elimination_test.zig` 新增 `nbody`/`heapsort` 仍 **2/2 失败**（`nbody_7_two_energy_b0` `IOB=4`）。
    3. **`Track 3` 偏离计划且 `bt17` 新增用例未过**：`plan-664.md` 计划评估并启用 `packages/genz/src/analysis/entry/` 的单调用点小纯辅助 `inline fn`，但当前 `analysis/entry/` **零改动**；`placement.zx` + `ephemeral_rewind.zx` 在 `bt17_memory_model_test` 实测 `peak_live_bytes >= 3 MiB` 失败，且 `ephemeral_rewind.zx:85-119` 仍用旧按值 `identifier`/`method` 构建组合子而非 `mut ctx` 的 `@/ast/emit`。
    4. **构建回退静默无提示与残留裸错误（已登记 `[ ] DX-83`）**：`packages/compiler/build/bootstrap_tool.zig:3-27` 在未传 `-Dstage0` 时静默解包旧 `bootstrap/seed.tar.gz`（无任何告警），`generate_parser.zig` `main()`（`L26-43`）、`cloneFinalizeStage`/`materializeInterfaces`（`L196,203,214`）及 `resident/service.zig:30-31` 仍为裸 `try`。
    5. **缓存小幅增长**：`.zig-cache`（根 `7.2G`、`compiler` `15G`、`cli` `12G`、`test` `17G`、`pkgs` `200M`）合计约 **`51.4G`**（较 19:03 的 `47G` `+4.4G`；磁盘剩余 `614 GiB`，32% 已用）。

## 2. 给活跃会话的纠偏与衔接建议

1. **先打通 `lower.rx -> condition.zx` 的 `proven_bounds` 并修完 6 项在途红灯**：核查 `bounds_soundness_test.zig:466` 的 `@reduce(.Add` 断言边界，先用最小复现修通 `vec_sum_i64` / `bitset_and` / `nbody` / `heapsort` 与 `bt17`（排查 `ephemeral_rewind.zx` 为何峰值仍 `>= 3 MiB`，并尽量改用 `@/ast/emit` 的 `mut ctx` 组合子）。
2. **提交 `plan-664` 前收敛 `bounds/` 微碎片与全程序重扫**：合并无独立职责的 27–81L 小文件，评估将 `entry_facts.zx` 的逐函数全程序重扫改为模块级一次性预建调用索引；若 `analysis/entry/` 的 `inline fn` 留待下一独立计划，请同步更新 `plan-664.md` 与验收说明（勿悄悄漏项）。
3. **收口 `plan-664` 后推进 `[ ] DX-83`**：为 `bootstrap_tool.zig` 回退 `seed.tar.gz` 补 stderr 显式告警，并补齐 `generate_parser.zig` `main()`/`Compile` 及 `resident/service.zig` 剩余裸错误的阶段/文件路径上下文（已排入 `docs/todos_self_hosted.md`）。
4. **保持隔离基准与 `AR-31` 节奏**：`BT-12` 必须单独隔离实测达标后才勾选 `[x]`；严禁漏传 `-Dstage0` 触发旧 `seed.tar.gz`。
