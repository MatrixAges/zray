# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w627-stage3/bin/zxc-bootstrap`（`17,534,672 B` / `16.72 MiB`, `SHA-256 6990d55a6da985fa9edf641c956d2d483ad0886f2010f474273f447b20112311`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-627.md](waves/wave-627.md)：清零 `[x] DX-62` 与 `[x] DX-44` 并修复单函数缓存指纹漏算堆来源导致跨清单碰撞隐患（`PROD_ZIG: +0 -0`）——`placement_{candidate,prefilter}.zx` 排除纯栈 `kind_fixed_array`（`test-m2a` **`9/9`**）、同步 `native_test.ts` 与 210 条 `conformance-frontend` 清单（**`6,693/6,693`**、`test-private-functions` **`13/13`**、`check-catalogs`、`test-module-generation` **`28/28`**、`test-cz1` **`65/65`**、`native_test.ts` `1/1`、`runtime_test.ts` `3/3` 全绿）；纯 ZX `heap_flags.zx` 纳入单函数与被调指纹后 `w627-stage2 == w627-stage3`（`16.72 MiB`），3× 空载 `smoke_stage1.py` 均值 `emit 7496ms / wall 10.67s / max_rss 267.3 MB`。

## Next Queue

1. **`MVS-5` 统一 24B 单所有权布局与 `BS-1b` `RtShard`/`GlueShard`**：
    - 统一结构体/数组/`Map` 嵌套容器 `24B { ptr, len, cap }` 布局并消减双套 `val_*/viw_*` 结构税，将类型无关容器/内存池运行时沉入单次预编译 `RtShard`、`TypeHash` 胶水归入 `GlueShard`。
2. **`MVS-6..7` 基准全过与 `AstState` 瘦身、`BS-3..6`、`RSS-2a..2d`**：
    - 用 `mut` 组合子收敛运行时 AST 膨胀并继续推进分片缓存与拓扑流式流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**。
