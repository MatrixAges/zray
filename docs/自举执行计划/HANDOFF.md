# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w621-stage3/bin/zxc-bootstrap`（`17,847,040 B` / `17.02 MB`, `SHA-256 66098d918143f5a71f4bc0db0c0c186b5cfe690a00094349cb9e058e501bce8f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-621.md](waves/wave-621.md)：完整闭环 `[x] DX-59`——纯 ZX `collect_root_types.zx` 取代 `modules.zig` 手写 `collectRootTypes`（生产 Zig 净 `-12 L`）、删除 64 位 FNV-1a `typesHash` 改由 `.types` BLAKE3 直接哈希 `reachable_types`、统一 `library.zig` `prune_types`、将 `mem_runtime` 拷贝门控细分为 `{ copy, copy_bytes, copy_fixed }` 按需剪除冗余 `copyBytes*` 并补全内联嵌套列表与缓存回归测试；`stage2 == stage3` 一致，3× 空载 `smoke_stage1.py` `10.57s avg / 269.3 MB avg`，全包测试与门禁全绿。

## Next Queue

1. **`CZ-4` / `CZ-3` / `CZ-6` 极简生成收口**：
    - `CZ-4`：按需裁剪 `zx.Arena` / Slice、`mem.copyBytesLarge` 与未调用 `pub fn call`（冲刺 `alloc_churn_mixed <= 12 KB`）。
    - `CZ-3`：继续消除 `functions.zig` 中剩余 `const_as`、`binop_rhs @as` 与冗余局部临时绑定（冲刺 `CZ-6` `main <= 18 MB`）。
2. **构建速度与统一布局主线（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，配合 `MVS-5..7` 统一 24B ABI 并解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
