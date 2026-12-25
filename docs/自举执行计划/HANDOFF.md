# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w616-stage3/bin/zxc-bootstrap`（`17,665,024 B` / `16.85 MB`, `SHA-256 b9cb744c8d67df5c5a654e8976d024097e37f74594ea3dcd3e6fbe8ea8002f48`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-616.md](waves/wave-616.md)：完成 `[x] CZ-5`（`--zig-format compact|readable` 全链路与缓存隔离、`{o,v,s,d,k,l}` 全家族安全短名）、`CZ-3`（`.view().len` 内联与 `T.fromSlice(s, 0).view().len -> s.len` 折叠）及 `CZ-4`（分片 `types/abi_*.zig` 残余 `val_aliases`/`viw_aliases` `350 / 2 -> 0`），`main` 生成 `.zig` **`28.64 -> 25.76 MB`**、`functions.zig` **`25.21 -> 22.32 MB` (`-2.89 MB`)**；`stage2 == stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.50s` / `max_rss=267.0 MB`（低点 `264 MB`）**，全量测试与仓规全绿。

## Next Queue

1. **架构净化与紧凑代码生成深度收尾（`DX-57` + `DX-53` + `CZ-3`/`CZ-4`/`CZ-6`）**：
    - `DX-57`（行为诊断新增）：在 AST 构造端写入结构化来源/调用标记替换 `printer` 内名称前缀猜测，前移 `fromSlice`/`view` 化简并消除 `in.compact` AST 分叉，拆分贴顶 `block_plan.zx`/`children.zx`/`scan_function.zx`，顺带收回 `emit` `+60ms` 开销。
    - `DX-53` 拆解 `generated.executeCanonical` 瞬时草稿区压降 `03e` 峰值；`CZ-4` 裁剪 `alloc_churn_mixed` 冗余 `Arena`/Slice/unused `pub fn call`；`CZ-6` 全量闭环。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀，随后 `BS-3` 解除 `CAP=4`。
3. **终局内存极限与全栈收口（`RSS-2a..2d` / `BIR-0..4` / `BS-4..6` / `BT-12..29` / `AR-*` / `SH-2.2..FS-5` / `CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
