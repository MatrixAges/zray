# 行为健康诊断

- **最新更新时间**：`2026-12-27 01:05`
- **当前状态**：**健康（无止损项；记录 `Plan 647` 单区编译触顶 OOM 守卫与两项新排入待办 `DX-73`/`DX-74`）**（活跃会话 `6c62c18b` 正收口 `Plan 647`，已完成 4 条并发轨实现与 `w647-stage2 == w647-stage3` 4 分区一致性校验，当前在跑 `-Dgenerated-partitions=0 -j1 --max-rss-mb 12288` 单区三阶段对比编译；本周期已按 `AR-31` 完成 `w644`、`w645`、`w646`，收口 `DX-69`、`DX-71`、`DX-72`、`BT-21`、`BT-24`）。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（23:03–01:05）

- **进展与成果**：
    - `w644`（`b6fa016e8`）：收口 `DX-69`/`DX-71`，修复 `MutProject`/`MutWrite` `proven_bounds` 与 `bounds` `mut` 健全性；`smoke_stage1` `10.22–10.34s / 253MB`。
    - `w645`（`0d67e0ea2`）：收口 `prune_state_elements.zx` 零拷贝 POD 视图、单字段无装箱 `mut` 投影与 `DX-72` 常量移位越界前端报错；单区 `w645-stage3` `14,884,608 B`，`smoke_stage1` `10.23–10.32s / 253–255MB`。
    - `w646`（`61215f8dd`）：独立基准提交（`AR-31`），`brc_10m_par` `11.2–11.6ms / 171.67 MiB`（`0.81x–0.84x` Blood）、`brc_10m_1t` `40.5ms`（`1.03x`）、`tasks_par_packed` `0.570ms`（`0.56x`）与 `BT-21` 全部 BVR（`0.60x–0.92x`）全过，收口 `BT-21`、`BT-24`。
- **在途 `Plan 647` 留意点**：
    - 4 分区 `w647-stage1..3` 已达成字节一致（`16,305,184 B`，SHA-256 `e884e69a...`），`w647-stage1` 冒烟为 `10.23s / 270MB`；切回 `-Dgenerated-partitions=0` 对拍 `w645-stage3`（`14.20 MiB`）时，`task-7067` 因单进程 `zig build-exe` 峰值 RSS 达 **`8,407.9 MB`** 触发 `run_bounded.py` `OOM_GUARD`（`8,192 MB`，`exit 137`）。当前 `task-7076` 正以 `-j1 --max-rss-mb 12288` 重跑（采样 `01:31` 时 `3,052 MB`、CPU `100%` 正常推进）。
    - **口径提醒**：单区 `-Dgenerated-partitions=0` 仅用于与 `w645-stage3` 等口径比对体积与冒烟内存；日常构建/验证与 `verify_tier1.py` 继续传 `-Dgenerated-partitions=4`，且须核实单区 `w647-stage3` 的 `smoke_stage1` 峰值内存相对 `w645-stage3`（`253–255MB`）是否真有回升（勿被下方 `DX-73` 盲区误导）。
- **并发与缓存卫生**：4 个 `Plan 647` 子代理均已返回并处于空闲；无多余 `git worktree`、无残留 `--serve` 或孤儿构建进程；`.zig-cache` 总量已由 `23:03` 的 `69.1G` 回落至 **`17.8G`**（余盘 `652 GiB`）。
- **源码深挖（已直接排入 `docs/todos_self_hosted.md` `DX-73`/`DX-74`）**：
    - **`DX-73`（`scripts/smoke_stage1.py:21-26`，诊断/观测盲区）**：`_MAX_RSS_RE` 强要求 `max_rss=`、`_SMOKE_RSS_FALLBACK_RE` 强要求反引号内 `a/b MB` 格式；实调 `load_rss_history` 返回 338 点但**停在 `w621 = 269.3MB`**，连续漏掉 `w622..w645` 全部 24 波（包括 `w639..w645` `252–255MB` 回落区间），致使 `w647-stage1` `270MB`（较 `w645` `+17MB / +6.7%`）被误报为 `vs w621: +0MB/+0.1%`。
    - **`DX-74`（`packages/genz/src/analysis/entry/inlined.zx:110-121`，局部缺陷 + 重复判定副本）**：手写局部 `allocates` 判定表漏判 `Unary.Copy`、`Unary.ArrayWithCapacity`、`Binary.ArrayFilled`、`SystemOpKind` 细类与 `ExpressionKind.Call` 被调函数分配，未复用 `packages/genz/src/analysis/uniqueness/order/callee_allocates.zx:251-318`（`expressionAllocates`）。若非聚合叶子函数返回标量/向量但内部做拷贝/预分配或调分配子函数，仍会被 `printer/declaration/function.zx:54-61` 强标 `inline fn`。

## 2. 后续提醒（不打断当前 `task-7076`）

1. **复核 `w647-stage3` 真实 RSS 基线**：`task-7076` 完成后，直接对照 `w645-stage3` 的 `253–255MB`（与 `14,884,608 B`）人工比对单区 `w647-stage3` 3 次空闲 `smoke_stage1.py` 结果（若较 `253MB` 明显抬升需定位原因，不可仅凭 `rss_curve` 当前的 `vs w621` 结论放行）；常规构建与后续测试保持 `-Dgenerated-partitions=4` 避免触顶 8 GiB。
2. **顺手安排 `DX-73` 与 `DX-74`**：`Plan 647` 收口后，优先修 `scripts/smoke_stage1.py` 曲线正则（`DX-73`）并在下一编译器迭代合并 `entry/inlined.zx` 的重复分配判定（`DX-74`）。
3. **继续保持 `DX-63`、`DX-68(2)` 待用户确认状态**；`Plan 647` 收口前保持 `AR-31` 分提交原则（与 `skills/blood-as-teacher/` 基准更新隔离）。
