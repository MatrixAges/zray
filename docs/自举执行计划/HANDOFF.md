# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w636-stage3/bin/zxc-bootstrap`（`17,419,056 B` / `16.61 MiB`, `SHA-256 82a9890ed1d437154f5acfaa372e63cd5fb36093518af49d4145b91b991d5f78`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-636.md](waves/wave-636.md)：在 `w635-stage3` 上正式落地 `packages/genz/src/ast/emit/` 与 `analysis/runtime_ast/mut/` 试点并迁移 `page_region_runtime`、`parallel_map_runtime`、`vector_runtime`（TRACKED `-1,189` 行、`PROD_ZIG: +0 -0`），完成三阶段字节级一致并实现首波体积双降（`zxc-bootstrap` `-16,560 B`、`zxc` `-26,192 B`、`16.61 MiB`），全 11 项测试套件全绿并晋升 `w636-stage3`。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` 并行扩面与收口（Plan 637–638）**：
    - 3 路并发迁完 `arena_runtime/`（7.8K 行）、`mem_runtime/`（11.8K 行）与 `map_runtime/`（14.4K 行）至 `ast/emit/` + `runtime_ast/mut/` 并物理删空过时的按值 `runtime_ast/*.zx`，随后迁完 `growth/declarations/`（10.9K 行），复测全量体积、`smoke_stage1.py` 与 `MVS-6` 隔离基准并收口 `MVS-6`/`AR-22`/`TK-4`。
2. **`MVS-7`、`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - Lint 引导与 4 语种文档同步（`MVS-7`）、预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
