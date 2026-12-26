# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w641-stage3/bin/zxc-bootstrap`（`14,786,112 B` / `14.10 MiB`, `SHA-256 0da2b214419ab682f6056c38d9a8b781c79b244fb3e86125f544fab51a27d1db`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-641.md](waves/wave-641.md)：嵌套 `zx.Arena` 解包直挂根分配器并通过 `pool: ?*@This()` 共享 `large_cache`（消去嵌套 64B 头部与二次取整膨胀），提取共享 `ast/emit/branch_cols.zx` 完成 `DX-68(1)`，对齐 `interner_100k` 短键与新增嵌套池 `bt17` 单测（`PROD_ZIG: +0 -0`）；7 项非 1BRC `MVS-6` 与 `BT-21` 全线过线（`interner_100k` **`0.85x / 1.49x` Blood**、`989` 页回收、`forest_lru_64x64` RSS 降至 `1.26x`），三阶段对齐降至 **`14.10 MiB`**，全 12 组测试全绿并晋升 `w641-stage3`。

## Next Queue

1. **`Plan 642`：`brc_10m`（`BT-24` + `BT-25`）过线并收口 `MVS-6` -> `MVS-7`**：
    - `parallelMap` 持久工作池 + 每线程本地 Slab/`Arena` + `__zx_pm_work_N` 唯一命名去重（`BT-24`），只读零拷贝 `mmap` / ASCII `string.slice` 免检快路径 / `brc_10m.zx` `mut` 就地聚合（`BT-25`），验 `run_subsystems.py --assert-target` 全过后勾选 `MVS-6`、`BT-21`、`BT-24` 并推进 `MVS-7`（Lint 引导、`lineCol` 复用 `LineMap` 与 4 语种文档）。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63`/`DX-68(2)` 保持待用户确认）。
