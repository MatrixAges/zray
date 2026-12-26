# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w635-stage3/bin/zxc-bootstrap`（`17,435,616 B` / `16.63 MiB`, `SHA-256 51ead80052e921290c813bebc62d16e31f58d881ad34632923e5119192e57d09`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-635.md](waves/wave-635.md)：按 `AR-31` 封堵带 `mut` 参数 `Call` 的 `zx_scratch_allocator` 逃逸/悬空切片与 `drop-safe` 漏洞（修复 `@import(void)`），一并收口 `[x] DX-65`（`MutProject` 增长漏判/守卫 + 英文 `wave-*.md` 看板解析）与 `[x] DX-66`（`test-fs2b` 缺空行补齐及 `.spacing` 保护 + `place_step.zx` 收敛 3 处路径遍历 + 公有端口 `u8[][]` 测），`PROD_ZIG: +0 -0`，全部 11 项测试套件全绿并晋升 `w635-stage3`。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` 恢复落地 3 子系统试点并在 `w635-stage3` 扩面（Plan 636–637）**：
    - 从会话 `scratch/` 恢复已通过前置语义检查的 `ast/emit/`、`runtime_ast/mut/` 与 `page_region_runtime`/`parallel_map_runtime`/`vector_runtime` 试点在 `w635-stage3` 验收并提交，随后 3 路并发扩面至 `arena_runtime`/`mem_runtime`/`map_runtime`/`growth/declarations` 并收口 `MVS-6`/`AR-22`/`TK-4`。
2. **`MVS-7`、`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - Lint 引导与 4 语种文档同步（`MVS-7`）、预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
