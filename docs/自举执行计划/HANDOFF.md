# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w634-stage3/bin/zxc-bootstrap`（`17,435,600 B` / `16.63 MiB`, `SHA-256 9f07bdc50005d96f5c798862fba94a79c6146d42d78d8cf5d4d4ee25d112df0b`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-634.md](waves/wave-634.md)：按 `AR-31` 在 `packages/genz/src/analysis/state/element_storage.zx` 以 `markIndexedMut` 替代过宽 `closure(placeRoot)` 并移除标量子列表误标（`PROD_ZIG: +0 -0`），补齐 2 项 `mut_lowering_test` 回归测试，先用 `stage1` 验过 `test-mut` 再完成三阶段字节级一致并晋升 `w634-stage3`。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` 恢复落地 3 子系统试点并在 `w634-stage3` 扩面（Plan 635–636）**：
    - 从会话 `scratch/` 恢复已通过前置语义检查的 `ast/emit/`、`runtime_ast/mut/` 与 `page_region_runtime`/`parallel_map_runtime`/`vector_runtime` 试点在 `w634-stage3` 验收并提交，随后 3 路并发扩面至 `arena_runtime`/`mem_runtime`/`map_runtime`/`growth/declarations` 并收口 `MVS-6`/`AR-22`/`TK-4`。
2. **`DX-65`、`DX-66` 与 `MVS-7`**：
    - 补齐 `test-fs2b` 缺空行恢复 9 条 `MemoryOrder` 负测 + 3 处 `mut` 路径链收敛 + 公有端口 `u8[][]` 索引测（`DX-66`），补 `MutProject` 增长判定与看板解析（`DX-65`），同步 Lint 引导与 4 语种文档（`MVS-7`）。
3. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d`、`BT-12..13` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
