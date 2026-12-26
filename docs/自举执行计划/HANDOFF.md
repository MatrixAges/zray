# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w628-stage3/bin/zxc-bootstrap`（`17,418,864 B` / `16.61 MiB`, `SHA-256 0ab7f0bdaa273c64590f737fb55fe66bdec61309c0e6f3d7fd95c5b81541d86a`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（启用内置 `invoke_subagent` 并发，统一传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，上限 2–3 并发且子代理禁跑 `zig build`、完成即清理）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；长期尝试已无明显提升空间的任务可收敛标记完成并转向下一高收益项；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-628.md](waves/wave-628.md)：收口 `[x] TK-1` 与 `[x] MVS-5`（`PROD_ZIG: +0 -0`）——嵌套内部聚集列表统一保持 `24B zx.Slice(val_*)`、打通 `loop_reuse_plane`/`transfer` 驱逐覆写确定性 `zx.drop` 与单 `callValue` 路由、`conversion/emit/rows/` 直降 `allocator.alloc`；`forest_lru_64x64` RSS 由 `52.00 MiB` 降至 `23.33 MiB`，编译器 `functions.zig` `19955 KB`（`-1151 KB`）/`val_Slice(val_) 56`，`test-bt17`（常规+`SCRUB+GUARD`）与 12 Targeted 套件全绿；`w628-stage2 == w628-stage3`（`16.61 MiB`），3× 空载 `smoke_stage1.py` `10.62–10.64s / 266–267 MB`。

## Next Queue

1. **`MVS-6` / `TK-2..4` 基准过线、`AstState` `mut` 瘦身与 `BS-1b` `RtShard`/`GlueShard`**：
    - 推进自然 `mut` 槽位投影基准提速（`nested_map_vec_mut` / `forest_lru_64x64` / `str_push` 等对齐 Blood `<= 1.06x`）并瘦身 `genz` 运行时 AST 传参，将固定运行时沉入单次预编译 `RtShard`、`TypeHash` 胶水归入 `GlueShard`。
2. **`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 涉及公开 `T? ?? T?` 类型规则，待用户确认后单独立项）。
