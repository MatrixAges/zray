# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w633-stage3/bin/zxc-bootstrap`（`17,435,600 B` / `16.63 MiB`, `SHA-256 0b9dc6f90a28a524b1e4464cd6c84f04a5ac4fd58196aab62f39469c4b99ed2e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-633.md](waves/wave-633.md)：按 `AR-31` 独立落地 `mut` 代码生成三项通用编译器修复（`entry/inlined.zx` 排除 `Mut*` 防爆分支预算、`state/element_storage.zx` 隔离 `internal_hidden` `Kind.List` 防误注 `OutOfMemory`、`state/grown_table.zx`+`duplicates.zx` 保留 `mut_owned` 宽结构体及 `mutation/dispatch.zx` 对齐右值 `Layout` 转换）并新增 3 项 `mut_lowering_test` 回归测试（`PROD_ZIG: +0 -0`），完成三阶段字节级一致并晋升 `w633-stage3`。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` 恢复试点与 `AstState` `mut` 样板瘦身（Plan 634）**：
    - 从会话 `scratch/` 恢复已通过前置语义检查的 `ast/emit/`、`runtime_ast/mut/` 与 `page_region_runtime`/`parallel_map_runtime`/`vector_runtime` 试点并在 `w633-stage3` 验证体积与耗时收益，随后扩面至 `arena_runtime`/`mem_runtime`/`map_runtime`/`growth/declarations` 并收口 `MVS-6`/`AR-22`/`TK-4`。
2. **`MVS-7`、`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - Lint 引导与 4 语种文档同步（`MVS-7`）、预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 涉及公开 `T? ?? T?` 类型规则，待用户确认后单独立项）。
