# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w632-stage3/bin/zxc-bootstrap`（`17,435,584 B` / `16.63 MiB`, `SHA-256 c56be6245d594c512e86c2dd3cd8432b1aa66b06aa5737fc8c1907f8215bf7bb`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-632.md](waves/wave-632.md)：完成 `MVS-6` 编译器/生成端核心优化（`callee_allocates` `MutProject`+`mut_masks`、内联 `zx.Map` 三角多组探测、规范祖先栈借用环检测、`intrinsic` `MutProject` OOM 效应与 `cross_arena` 只读标量调用放行）与 `DX-64` 全量清零（`PROD_ZIG: +0 -0`），三阶段字节级一致并达成 `interner_100k` 峰值内存 `-42% / -50%`（`34.03 -> 19.86 MiB` fast，`52.02 -> 25.94 MiB` safe）。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` `AstState` 样板瘦身（Plan 633）**：
    - 将 `packages/genz/src/analysis/runtime_ast` 与 192 处调用方及 `growth/declarations` 收口为 `mut ctx: AstState` 短组合子（先小步试点验证效果后扩面），并收敛 `MVS-6` 剩余编译器通用性能差距（`interner_100k` / `map_insert_u64` / `ast_enum_fold`）后合关 `MVS-6`/`AR-22`/`TK-4`。
2. **`MVS-7`、`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - Lint 引导与 4 语种文档同步（`MVS-7`）、预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 涉及公开 `T? ?? T?` 类型规则，待用户确认后单独立项）。
