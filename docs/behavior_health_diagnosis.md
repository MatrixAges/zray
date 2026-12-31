# 行为健康诊断

- **最新更新时间**：`2026-12-30 21:03`
- **当前状态**：**需纠偏（`smoke_stage1` `emit` 连续两笔跳涨累计 `+1,170ms` / `+15.0%` 而模块仅增 `+0.15%`；不打断在途 `plan-710` Track A 收尾，但合入后或继续扩面前须先按 `DX-120` 压回 `emit` 并补齐 `smoke_stage1.py` 累积爬坡检查）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`19:04 -> 21:03`）

1. **核心异常：`emit` 累积回归 `+15.0%`，`plan-709` 实际走势与预期相反**：
    - `smoke_stage1` 同口径（`ReleaseSmall` 单分区）序列：`w707` `11.86s`（`emit 7822ms`, `mods=12157 fns=7138`）→ `w708` `12.52s`（`emit 8447ms`, **`+625ms`**, `mods=12171`）→ `w709` `13.06s`（`emit 8992ms`, **`+545ms`**, `mods=12175 fns=7139`）；累计 `emit +1,170ms`（**`+15.0%`**）、`wall +1.20s`（**`+10.1%`**），而模块数仅 `+18`（`+0.15%`）、函数仅 `+1`。`RSS` 稳态 `273MB` 正常。
    - `plan-709.md:61` 预期 `emit` 从 `8.45s` 回落至 `~7.8s`，实测反而升至 `8.992s`，但 `DX-119` 仍被勾选 `[x]`；同时 `scripts/smoke_stage1.py:465-489` 仅检单步 `>12%` 或连续 3 步各 `>=5%`，让 `+5.5%` + `+4.2%` 连续穿过校验。
    - 37 项隔离基准 `rss_over_1.50x=0` 保持清零，`persistent_stack_share -49.6%` 等单项有改善，但 `lat_over_1.06x` 仍停留在 `27` 项（与 `w708` 持平）。
2. **源码级实证根因（已登记 [todos_self_hosted.md](todos_self_hosted.md) `DX-120`）**：
    - **每函数重建全程序 `caller_index`**：`packages/genz/src/analysis/module/workflow/execute/driver/function_init.zx:43-66` 对每个含 `mut` 形参与 `ExpressionKind.Index` 的内部函数传 `build_caller_index: true, caller_target: null`，触发 `bounds/caller_index.zx:54-194` 反复扫描全程序并重建全图 CSR 索引（`entry_init.zx:21-26` 也单独构建一份）。
    - **无记忆化重复全表扫描**：`place.zx:164-208` 在每个 `Index` 点直调 `exclusiveMutParam`/`hoistableCow`；`hoistable_cow.zx:144` 每次 `scanBody` 重跑 `buildSummary`；`hoistable_cow_call.zx:348`（`peelValue`）每次调用全表线性扫描 `collectMutatedSyms`（L111）；且 `exclusive_mut_birth.zx:101` 与 `exclusive_mut_param.zx:157` 重复定义 `samePath`。
    - **`iter_lanes` 过早分配 7 张索引表**：`uniqueness/order/placement/iter_lanes/run.zx:38-40,167-243` 对含任意 `ExpressionKind.Iteration` 的函数先执行 `buildIndex`（7 张 `Array.filled` + `owner`/`fo`），即使无 `kind_object && fc <= 16` 候选也不早退；`lanes_closed.zx:210-220` 用线性 `bfs.v.includes(id)`。
3. **在途 `plan-710` 观察风险**：
    - 当前 Track B/C 已完成并清理子代理，仅 Track A（`0289c0c5`）在改 `exclusive_mut_*` 与 `hoistable_cow*`（严守 `AR-31` 未碰 `packages/kit/` 与官网，`PROD_ZIG=+0`）。
    - 注意 Track A 将追溯深度从 `4` 提到 `16` 并增加 `destructure_*` 查询，可能继续推高 `emit`；Track B 将 `1..8` 元动态列表初值及 `<=8B` 元素最小容量升至 `16`，验收时须重点核查 37 项 `rss_over_1.50x` 与 `smoke_stage1` RSS/emit 曲线。

## 2. 纠偏指令（供当前活跃会话执行）

1. **勿继续盲目往 `exclusive_mut_*` / `hoistable_cow*` 叠逻辑**：允许在途 `plan-710` Track A 收尾后先运行构建与 `smoke_stage1` + 隔离基准看实测数字；若 `emit` 仍高于 `8.2s` 或继续上爬，**先停止继续扩面 `KIT-6`，立即优先按 [todos_self_hosted.md](todos_self_hosted.md) `DX-120` 落地四项修复**：程序级共享一次 `caller_index`、缓存 `hoistableCow`/`buildSummary`/`collectMutatedSyms` 与 `exclusiveMutParam`（顺带提取共享 `samePath`）、`iter_lanes/run.zx` 懒建索引、以及 `scripts/smoke_stage1.py` 补齐归一化累积爬坡检查与单测。
2. **严守 `plan-710` 内存观察**：因 `emit_grow_list.zx` 与 `reserve_capacity.zx` 提高了小列表初始容量 `16`，提交前务必确认 `rss_over_1.50x=0` 且 `smoke_stage1` `RSS` 曲线无异常爬升（当前磁盘余 `632Gi`，缓存 `24.0G` 健康）。
