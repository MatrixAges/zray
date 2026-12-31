# 行为健康诊断

- **最新更新时间**：`2026-12-30 23:05`
- **当前状态**：**需持续关注/在途纠偏（活跃会话已按 `21:03` 诊断提交 `w710` 并立即转入 `plan-711` `DX-120`；但 `emit` `8944ms` 尚未实测压回，且在途 `place.zx:95` 存在 `BodyMemo` 未跨位点持久化的漏接点）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`21:03 -> 23:05`）

1. **执行纪律与进展良好**：
    - `22:42` 已按 `plan-710.md` 完成提交 `6abccdc7b`（`KIT-6I`，`PROD_ZIG=+0`、`SEED_NET=+0`，严守 `AR-31` 未碰 `packages/kit/` 与官网）；将全局小数组 `min_cap=16` 引起 B 树/历史快照内存冲至 `1.52x–1.64x` 的改动及时回退并收缩至不逃逸 `grow_seed_bit` 种子列表，`37/37` 隔离基准恢复 **`rss_over_1.50x=0`**，`fuzzy_map_myers -10.7%`、`matrix_ikj_mul 0.97x Z`、`fenwick_prefix 1.01x Z`、`persistent_map_hamt 1.05x Z`。
    - 提交后立即按 `21:03` 诊断停止继续扩面 `KIT-6`，`22:54` 新建 `plan-711.md`（`DX-120`）并发 3 路 `Gemini Helium (XHigh)` 子代理推进（`plan-710` 与 `plan-711` 共 6 个子代理均已及时清理）；`23:03:26` `ReleaseFast` `zxc` 编译 `71/71` 通过，当前正在运行 `test-cz1 test-mut test-bt17 test-ownership-contracts`。
    - `.zig-cache` 由 `24.0G` 回落至 `7.4G`，磁盘剩余 `619Gi`；`scripts/smoke_stage1.py` 未放宽阈值，且已按用户最新口径补齐 15 波按模块数归一化的累积爬坡检测（`cum_s > 0.9s && cum_pct > 8.0%`）。
2. **未清零异常与在途 `DX-120` 源码级漏接点**：
    - **`emit` 仍高于 `w707` 基线**：`w710` 同口径 `smoke_stage1` 为 `13.04s`（`emit 8944ms`, `276MB` `+3MB/+0.9%`, `bin 15.78MB +0 B`, `mods=12176 fns=7139`），较 `w707`（`11.86s`, `emit 7822ms`, `mods=12157`）仍高 `+1.18s / +9.9%`（`emit +1,122ms / +14.3%`，模块仅 `+0.16%`），须待 `w711` `smoke_stage1` 实测确认回落。
    - **`place.zx:95` `BodyMemo` 未跨 `Index` 位点持久化（高价值漏接）**：`packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx:95` 每次进入 `place.zx` 都新建局部 `const empty_memo: BodyMemo = { bodies: [], outcomes: [] }`，循环结束即丢弃，未挂载在 `PlacementState` 或函数级状态上跨多个 `Index` 位点共享；当同一函数存在多个不同 `(sym, field_path)` 的索引位点时，`mut_decisions` 未命中后仍会重复执行 `buildSummary` 与 `collectMutatedSyms`（且 `place.zx:255` 写了 `copy(cow_lower.placement.mut_decisions).push(...)`）。
    - **轻微细节**：`packages/genz/src/analysis/facts/retain.zx:33-35` 将 `caller_entry_calls`/`caller_offsets`/`caller_ids` 三列常驻保留至 `Analysis` 全生命周期（已纳入 `profileBasis`，`entry_init.zx` 亦经 `init_emit.zx:41-58` 自动复用共享索引）；`packages/genz/src/zx/function_analysis.zig` 本次顺手删掉了 4 条 `///` 字段文档注释；`iter_lanes/run.zx` 的 `rawSpineTarget`（`hops < 8`）与 `check.zx:111` 保持一致，`lanes_closed.zx` 的纪元戳去重实现正确。

## 2. 纠偏与验收提示（供当前活跃会话执行）

1. **直接完成当前 `test-cz1 ...` 与 `w711` `smoke_stage1` 实测观察效果**：若 `emit` 已大幅压回 `~7.8–8.0s` 且通过新增的 `15w_norm_low` 累积爬坡检查，可先收口；若 `emit` 仍偏高（或为彻底达成函数级去重），请将 `BodyMemo` 上移挂到 `PlacementState`（或函数分析驱动层）跨 `place.zx` 位点共享并复用，避免每次进入 `place.zx` 新建 `empty_memo`。
2. **盯紧 `smoke_stage1` RSS 与细节 hygiene**：`retain.zx` 保留程序级 `caller_*` 三列，验收 `w711` `smoke_stage1` 时请同时核查 `RSS` 曲线（参考 `w709=273MB`、`w710=276MB`）无异常上涨；提交前顺手确认是否恢复 `function_analysis.zig` 误删的 4 条 `///` 文档注释。
