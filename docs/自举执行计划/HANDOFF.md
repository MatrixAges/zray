# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w624-stage3/bin/zxc-bootstrap`（`17,551,008 B` / `16.74 MiB`, `SHA-256 08db2756c6264f90daa48a96960c9259726f791cadae7e96a38262abefaac2c3`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-624.md](waves/wave-624.md)：推进 `CZ-3`/`CZ-4` 并保持 `PROD_ZIG: +0 -0`——`emit_empty.zx` 将空 `State` 列表直降 `val_XXXX{ }`（`fromSlice(comptime empty) 5,023->0`）、`external/finish.zx` 前置 `_ = allocator;` 折叠全 `121` 处 `native_result`、省略具体右值 `Vec` 绑定类型（`425->10`）、放行单跳板 `flatten` 与下标赋值临时内联，并按 `reachable_types` 剪除单入口死原生 `Vec*`；`w624-stage2 == w624-stage3`（`16.74 MiB`，`-296 KB`），`main` `p0` `23.17 MB`，`alloc_churn_mixed` `abi.zig` `25,953 B`，3× 空载 `smoke_stage1.py` `11.00s avg / 269.3 MB avg`。

## Next Queue

1. **`DX-61` 收回 `emit` 热路径耗时并清理重复实现**：
    - `scan_function.zx`/`block_plan.zx` 仅在块含赋值或 `.view()`/`@as` 候选时建 `forwarded`、恢复 `contains_borrowed.zx` `placementStorageFree` 快路径，将 `emit` 压回 `<= 7450ms`，并收敛单文件/捆绑双份 `extraRootTypes`。
2. **`CZ-4` / `CZ-3` / `CZ-6` 极简生成收口**：
    - 裁剪死 `val_* = Slice(...)`/`pub fn Slice`、无用 `pub fn call` 入口与死捕获/出口结构体，冲刺 `alloc_churn_mixed <= 12 KB` 与 `main p0 <= 18 MB`（`CZ-6`）。
3. **构建速度与统一布局主线（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）及终局 `SH-2.2..FS-5`**。
