# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w630-stage3/bin/zxc-bootstrap`（`17,435,360 B` / `16.63 MiB`, `SHA-256 7f2da2ab6ee4f853aa716a6f96a3711f55239f5a62440199dcc1b8850fa14b87`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-630.md](waves/wave-630.md)：完成 `MVS-6a2` 编译器与 Lint 修复（`PROD_ZIG: +0 -0`，遵循 `AR-31`）——豁免 `mut ... ??` 顶层绑定 Lint、对齐 `getOrPutDefaultSlow` 扩容节奏、修复 `drop_mut_safe`/`ir_index` 活跃作用域与 `none_id` 守卫、`copy(storageFree[])` 与循环捕获 `TupleField` `HeapEmpty` 识别（`bt17` 14/14 常规+`SCRUB+GUARD` 与全部 12 核心套件全绿，`w630-stage2 == w630-stage3` `16.63 MiB`，3× 空载冒烟 `10.68–10.71s / 265–270 MB`，清理回收 `36.89 GiB`）。

## Next Queue

1. **`MVS-6b` 基准 `mut` 迁移（Plan 631）与 `MVS-6c`/`AR-22`/`TK-4` `AstState` 瘦身（Plan 632）**：
    - 恢复 `.zig-cache/verification-tmp/{mvs6b_bench.patch,build_ast_node.zx}` 并将 `forest_lru.zx` miss 负载迁至 `copy(in.backing.slice(...))`，完成 `zxc lint` 与独立隔离 `run_bench.py` 全量验收并单独提交；随后推进 `runtime_ast` 与 192 处调用方及 `growth/declarations` `mut` 瘦身，合关 `MVS-6`/`AR-22`/`TK-4`。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 涉及公开 `T? ?? T?` 类型规则，待用户确认后单独立项）。
