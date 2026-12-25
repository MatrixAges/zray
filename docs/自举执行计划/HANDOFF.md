# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w615-stage3/bin/zxc-bootstrap`（`17,631,920 B` / `16.82 MB`, `SHA-256 4d33b00ff4cca7e7453741e7f49527b276e06a23059f9c16cbdfcef2f667af39`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-615.md](waves/wave-615.md)：落地 `types/shared/decide.zx` 直出 `zx_abi.typ_YYYY` 路由（`main/types/abi_*.zig` **`2.69 -> 2.33 MB`**、`val_aliases` `1,314 -> 350`）、非分配入口 `arena.allocator()` 直传与保守 `program_needs_arena` 裁剪（`read.zx` `abi.zig` **`18,075 -> 589 B` / `-96.7%`**），以及 `operand_N -> oN` 无碰撞短名压缩与 `Compact`/`Readable` 打印通路（`main/part_{0..3}/functions.zig` **`27.57 -> 25.78 MB`**、`-1.71 MB`）；`stage2 == stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.43s` / `max_rss=267.0 MB`（低点 `264 MB`）**，全量测试与仓规全绿。

## Next Queue

1. **轻量诊断与紧凑代码生成深度收尾（`DX-53` + `CZ-4` Slice/`Arena` 细粒度裁剪 + `CZ-5` 全家族短名与 CLI `--zig-format`）**：
    - `DX-53` 拆分 `generated.executeCanonical` 瞬时草稿区压降 `03e` 峰值（定位 `traversal/cursor/request.zx` 与 `...` 扩展热点）；`CZ-4` 继续裁剪 `alloc_churn_mixed` 冗余 `Arena`/Slice/unused `pub fn call`；`CZ-5` 推进 `vN`/`sN`/`lN`/`lsN` 安全短名与 `--zig-format` 参数并完成 `CZ-6`。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
