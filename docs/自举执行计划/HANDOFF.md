# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w639-stage3/bin/zxc-bootstrap`（`14,786,112 B` / `14.10 MiB`, `SHA-256 37af0a59ece646ee779682545839bcaf4327328e64e0fe43d9eea7e741b05950`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-639.md](waves/wave-639.md)：新增 `ast/emit/continue_loop.zx` 并放宽 `result.zx`（`u32?`），物理删除 `mem_runtime/stmt/` 14 份过渡包装并将 62 份 `mem_runtime/**/*.zx` 迁至 `RuntimeState` + `@/ast/emit/`；迁 `rt_debug_flags` 与 `ast/declarations/table/variable.zx` 为原地 `mut` 并消除 `flags.zx` 与 `fold_branches.zx` 两处循环缓冲；厘清 `genz` 线性 `mut` `build.zx` 边界并勾完 `DX-67`/`AR-22`。三阶段字节一致降至 **`14.10 MiB`（`-9.41%` / `-1.46 MiB`）**、`smoke_stage1` 压至 **`252–253 MB` / `10.19s`**，全 12 组测试全绿并晋升 `w639-stage3`。

## Next Queue

1. **`MVS-6` Blood 基准审计与优化 + `MVS-7`（Plan 640）**：
    - 单独隔离运行 `blood-as-teacher` 基准对照（聚焦 `map_insert_u64`/`interner_100k`/`brc_10m` 等与 Blood 对齐 ≤ 6% 耗时误差与 ≤ 1.50x RSS），移除确认死路径的剩余旧按值包装后评估勾选 `MVS-6`，随后推进 `MVS-7`（Lint 引导、`lineCol` 复用 `LineMap` 与 4 语种文档同步）。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
