# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w643-stage3/bin/zxc-bootstrap`（`14,851,776 B` / `14.16 MiB`, `SHA-256 0d2155e94ba7583d7c455e7903922f91dedc8e3958e22d4620f3c1cb4d9998a2`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-643.md](waves/wave-643.md)：交付 `BT-21`/`BT-24(3)`/`BT-25(1)+(1b)` 所需编译器/运行时/`std` 能力（`Arena.MappedNode` + `fs.mapFile`/`mapFileBytes` + `std:simd.{boolMask32,loadU32Le,loadU64Le}`、`[][]T` 循环零重建、`collections/slice` ASCII 边界省略 + `@/analysis/ir/lookup` 下沉收口 `[x] DX-70`）及 `@/ast/emit/branchIf` + `ParallelPool` 精确 `epochs[32]` 唤醒（`DX-69(1)+(2)`；保留 `[ ] DX-69` 待补 `(2a)/(3)`）；同步修复 `<State>` 拆模 ABI 裁剪、`txn_sym` scratch 逃逸与 `listeners.zig` `SCRUB` 释放顺序，三阶段逐字节一致（`14.16 MiB`）且全部 14 套回归与 `SCRUB+GUARD` 全绿，晋升 `w643-stage3`。

## Next Queue

1. **`Plan 644`：`brc_10m` 重写与 `MVS-6` / `BT-21` / `BT-24` / `BT-25` 隔离达标验证**:
    - 在 `skills/blood-as-teacher/subsystems/zray_sub/{dispatch_more.zx,rows/brc_10m.zx}` 启用 `fs.mapFileBytes`、`std:simd`、零重建 `[][]T` 循环与 ASCII `string.slice` 快路径，跑通隔离 `run_subsystems.py --assert-target` 并收口 `[x] MVS-6`、`[x] BT-21`、`[x] BT-24`、`[x] BT-25`。
2. **`DX-69(2a)/(3)`、`MVS-7` 与后续 `BT-*`/`BS-*`/`RSS-*`**:
    - 补齐 `WorkerSlab` 尾页复用及 `16 KiB`/`>64 B` 对齐测试关闭 `DX-69`，推进 `MVS-7`（Lint 引导、`lineCol` 与文档）、`BT-12..13`、`BS-1b`、`RSS-2a..2d` 与 `AR-*`/`SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
