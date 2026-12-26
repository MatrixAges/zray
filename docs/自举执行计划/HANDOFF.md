# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w625-stage3/bin/zxc-bootstrap`（`17,534,528 B` / `16.72 MiB`, `SHA-256 7a1646bf1761ae196ef18249887933ffef637f4d2e852bbc39fe21708f48fc35`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-625.md](waves/wave-625.md)：闭环 `DX-61` 并净删生产 Zig——新增 `borrowing/regular_outputs.zx` 将返回值强根收窄到 `regular` 可达调用链，恢复 `execution` 增长驱动状态内 `ProgramContext` 等只读大结构的 `*const` 借用；同步补齐 `contains_borrowed.zx` O(1) 叶节点/32 位惰性去重、`printer/simplify/` O(1) 空集合与 `decodeUtf8` 门控，并将 7 源 `extraRootTypes` 统一至纯 ZX `collect_root_types.zx`（彻底删除 `modules.zig` 中 Zig 重复函数）；`w625-stage2 == w625-stage3`（`16.72 MiB`，`-16.1 KB`），3× 空载 `smoke_stage1.py` `emit` 压回 `7419/7415/7393ms`（avg `7409ms`）、`wall` 压回 `10.57s avg / 269.0 MB avg`。

## Next Queue

1. **`CZ-4` / `CZ-3` / `CZ-6` 极简生成收口**：
    - 裁剪死 `val_* = Slice(...)`/`pub fn Slice`、无用 `pub fn call` 入口与死捕获/出口结构体，冲刺 `alloc_churn_mixed <= 12 KB` 与 `main p0 <= 18 MB`（`CZ-6`）。
2. **`MVS-5..7` 统一 24B 布局与 `BS-1b` `RtShard`/`GlueShard` 收口**：
    - `Slice`/`List` 统一 24B `[ptr, len, cap]` 并消除双套 `val_*/viw_*` 结构体生成。
3. **`BS-3..6`、架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**。
