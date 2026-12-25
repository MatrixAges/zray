# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w618-dx58-stage3/bin/zxc-bootstrap`（`17,764,320 B` / `16.94 MB`, `SHA-256 cffc01411f963320e5ddfd07d0cf1c9e16f75b9d08e2dd5d2f1b0c6dc4b0ca9e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-618.md](waves/wave-618.md)：完成 `[x] DX-53`、`[x] DX-58` 零新语法收口并推进 `CZ-4`（`PROD_ZIG=+92/-18`），扁平化 `traversal/` 序列/对象栈消除 `O(N^2)` 复制（`top_zx: 14,815 -> 6,415 KB`, `-56.7%`）、落地可达函数过滤与多维度运行时/外部函数裁剪（`alloc_churn_mixed` `abi.zig` `47,422 -> 25,063 B`, `-47.1%`）、恢复 `.types` 指纹缓存（`TypesState` + 24-bit `runtime_needs`）并删除 10 份 `vector_runtime/emit_*.rx`；`stage2 == stage3` 一致，3× 空载 `smoke_stage1.py` `10.62s avg / 266.3 MB avg`（`w617-stage3` `10.69s / 271 MB`），`test-module-generation` `26/26` 与 `test-cz1` `44/44` 全绿。

## Next Queue

1. **继续推进 `CZ-4` / `CZ-3` / `CZ-6` 极简生成收口**：
    - `CZ-4` 按需裁剪 `Arena`/Slice 与 `copyBytesFixed/Large`，合流裁剪未调用 `pub fn call`（冲刺 `alloc_churn_mixed <= 12 KB`）；`CZ-3` 补齐栈内只读装箱与死重赋清理；`CZ-6` 全量闭环。
2. **构建速度与统一布局主线（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，配合 `MVS-5..7` 统一 24B ABI 并解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
