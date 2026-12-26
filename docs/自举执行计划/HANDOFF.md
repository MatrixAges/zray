# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w626-stage3/bin/zxc-bootstrap`（`17,534,624 B` / `16.72 MiB`, `SHA-256 cf8e679939d45df956a5c26db102a4a9d0bc10839b1e80c133bca2d3685d66af`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-626.md](waves/wave-626.md)：收口 `[x] CZ-3` / `[x] CZ-4` / `[x] CZ-6`（完成 `[x] CZ-1..6`）与 `[x] RSS-1a..1e` 总项——补齐循环 `in` 捕获借用、多层嵌套 `_ = lN:` 剥壳、解引用死捕获元组折叠及基于前序 `tick` 的循环后状态快照直接别名（`PROD_ZIG: +0 -0`），`main p0` 生成体积再降 `-126,717 B` 至 `23,130,357 B`（`22.06 MiB`），`cz1-tests` `65/65`；`w626-stage2 == w626-stage3`（`16.72 MiB`），3× 空载 `smoke_stage1.py` 均值 `emit 7493ms / wall 10.66s / max_rss 269.0 MB`（全过）。

## Next Queue

1. **`DX-62` 清零两项未跟踪既有失败套件**：
    - 修复纯栈 `FixedArray` 误发无用 `const zx_scratch_allocator`（`test-m2a(2)`）及 `test-native-generation` 冷构建计数漂移（`[4,0,0,4,0,0]` vs `[3,0,0,3,0,0]`）。
2. **`MVS-5..7` 统一 24B 单所有权布局与 `BS-1b` `RtShard`/`GlueShard` 收口**：
    - 将剩余运行时公共模板与双套 `val_*/viw_*` 结构税从架构层面合并消减，同步压降编译期 AST 与产物体积。
3. **`BS-3..6`、架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**。
