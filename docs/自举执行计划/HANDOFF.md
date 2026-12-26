# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w640-stage3/bin/zxc-bootstrap`（`14,802,528 B` / `14.12 MiB`, `SHA-256 8b80ddd3d556c5779aaeb6dbc210a03266cf92f91cddec63d24f00102e14e3b9`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-640.md](waves/wave-640.md)：实现 `Map.withCapacity(n)` 全链路（`PROD_ZIG: +0 -0`）、SwissTable `7/8` 负载阈值降至 `131072`、与 `zx.Arena` 7 档 `(32 KiB, 4 MiB]` `large_cache`（上限 `8 MiB`）及 3 项 `bt17` 单测；`map_insert_u64` 由 `1.22x` 反超 Blood 至 **`0.80x / 0.97x`**（页回收 `74,047 -> 24,910`），`interner_100k` 压至 `0.515ms / 15.64 MiB`，6/7 项非 1BRC `MVS-6` 基准达标，`smoke_stage1` **`10.16–10.21s / 252–253 MB`**，全 12 组测试全绿并晋升 `w640-stage3`。

## Next Queue

1. **`Plan 641`：闭环 `MVS-6`（`interner_100k` / `brc_10m` `BT-24`+`BT-25`）与 `DX-68(1)` 后推进 `MVS-7`**：
    - 消除 `interner_100k` warmup/iteration 双重分配与 `BT-14` 短串 SSO 差距，打通 `brc_10m` `BT-24`/`BT-25`，收敛 `DX-68(1)` `branchCols` 副本，全部达标后勾选 `MVS-6` 并推进 `MVS-7`（Lint 引导、`lineCol` 复用 `LineMap` 与 4 语种文档同步）。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
