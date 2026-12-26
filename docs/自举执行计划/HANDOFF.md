# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w629-stage3/bin/zxc-bootstrap`（`17,418,848 B` / `16.61 MiB`, `SHA-256 b1f3af12b1deb96451591b5c17d5d20ddcca2e5bac4793c321bd06fe117d60a1`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-629.md](waves/wave-629.md)：完成 `MVS-6a` 编译器与运行时底座（`PROD_ZIG: +0 -0`，遵循 `AR-31`）——补充循环内 `MutProject`/`MutRef`/`MutWrite` 清理健全性检查并允许安全标量投影保持驱逐 `zx.drop`，消除 `setWithCap` / `getOrPutDefaultEntry` 假碰撞慢路径回退（`map_insert_u64` `15.680ms -> 14.576ms`、`nested_map_vec_mut` `10.492ms -> 10.108ms`），全部 12 项核心套件、`bt17` 12/12（常规+`SCRUB+GUARD`）、`w629-stage2 == w629-stage3`（`16.61 MiB`）与 3× 空载冒烟（`10.67–10.77s / 266–269 MB`）全绿。

## Next Queue

1. **`MVS-6b` 基准 `mut` 迁移（Plan 630）与 `MVS-6c`/`AR-22`/`TK-4` `AstState` 瘦身（Plan 631）**：
    - 将 `nested_map_vec_mut`、`forest_lru`、`interner_100k`、`build_ast`、`eval_ast`、`ast_enum_fold` 迁至自然 `mut` 语法并测满 7 项 `MVS-6` 指标（`<= 1.06x` Blood）；随后将 `runtime_ast` 与 192 处调用方及 `growth/declarations` 收口为 `mut ctx: AstState`，合关 `MVS-6`/`AR-22`/`TK-4`。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 涉及公开 `T? ?? T?` 类型规则，待用户确认后单独立项）。
