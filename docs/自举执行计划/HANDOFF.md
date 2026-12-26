# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w638-stage3/bin/zxc-bootstrap`（`16,321,920 B` / `15.57 MiB`, `SHA-256 2e12de868b6c5a2f6910b98170476143675fdf1299d23e98a3736a024e57918d`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-638.md](waves/wave-638.md)：在 `w637-stage3` 上补齐 `checked`/`errdefer`/`unreachable`/`tupleType`，完成 `map_runtime/declarations/`（`13,574 -> 9,632L`）与 `growth/declarations/`（`10,887 -> 8,710L`）迁移、删去 9 份 `.rx` 线性编排并物理 `git rm` 全部 19 份过时按值 `runtime_ast/*.zx`（总净删 `6,735` 行、`PROD_ZIG: +0 -0`），三阶段字节级一致并实现体积再降 `-664,272 B`（`15.57 MiB`）、`./zig-out/bin/zxc` 再降 `-1.02 MiB` 且 `smoke_stage1` 提速至 `10.17–10.20s` / `264 MB`（`15w` 新低），全 12 组测试全绿并晋升 `w638-stage3`。

## Next Queue

1. **`MVS-6` / `AR-22` / `TK-4` 基准验收与收口 + `MVS-7`（Plan 639）**：
    - 单独隔离运行 `MVS-6` 关联 Blood 基准对照（`nested_map_vec_mut`/`alloc_churn_mixed`/`map_insert_u64`/`str_push`/`forest_lru_64x64`/`interner_100k`/1BRC 等，≤ 6% 耗时误差与 ≤ 1.50x RSS），核查并移除剩余无用按值 `ast/context/*.zx` 死路径（若 `unref` 允许），评估勾选 `MVS-6`/`AR-22`/`TK-4`，随后推进 `MVS-7`（Lint 引导、`lineCol` 复用 `LineMap` 与 4 语种文档同步）。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
