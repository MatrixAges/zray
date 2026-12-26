# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w630-stage3/bin/zxc-bootstrap`（`17,435,360 B` / `16.63 MiB`, `SHA-256 7f2da2ab6ee4f853aa716a6f96a3711f55239f5a62440199dcc1b8850fa14b87`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-631.md](waves/wave-631.md)：完成 `MVS-6b` 核心基准 `mut` 迁移并单独隔离实测对比（`AR-31`，`PROD_ZIG: +0 -0`）——`nested_map_vec_mut` `2.260ms / 10.44 MiB`（`0.45x` Blood）、`forest_lru_64x64` `8.141ms / 23.34 MiB`（`0.67x` Blood，保留 `zx.drop`）、`alloc_churn_mixed` `0.73x`、`map_count_words` `0.83x`、`str_push` `1.00x`、`ast_enum_fold` RSS 降至 `4.36 MiB`（`1.01x` Blood）；剩余 `interner_100k`（`2.10x` / `34.03 MiB`）/`map_insert_u64`（`1.21x`）/`ast_enum_fold`（`1.25x`）与 `MVS-6c` `AstState` 瘦身并入后续收敛。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` `AstState` 样板瘦身（Plan 632）**：
    - 将 `packages/genz/src/analysis/runtime_ast` 与 192 处调用方及 `growth/declarations` 收口为 `mut ctx: AstState` 短组合子（先小步试点验证效果后扩面），并收敛 `MVS-6` 剩余编译器通用性能差距（`interner_100k` 字符串键散列/初始化预估/`map_insert_u64`）后合关 `MVS-6`/`AR-22`/`TK-4`。
2. **`MVS-7`、`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - Lint 引导与 4 语种文档同步（`MVS-7`）、预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 涉及公开 `T? ?? T?` 类型规则，待用户确认后单独立项）。
