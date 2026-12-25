# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w610-stage3/bin/zxc-bootstrap`（`17,515,568 B` / `16.70 MB`, `SHA-256 969566b33e8d9b6a1c556bff5cba8b3f943a59dbc200f68cd2b8b303400a304f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-610.md](waves/wave-610.md)：完成 `BS-1a`（预编译静态归档 `libzxc_rt_base.a` 仅编译链接一次、分区 `build-obj` 切至 `partition_standard.zig` / `partition_memory.zig` 纯 `extern` 薄头、`parser.zig` 零 `addCopyDirectory` 并通过 `adapter.zig` 零拷贝复用单一 `host_standard`）；`w610-stage1 == w610-stage2 == w610-stage3` 逐字节一致（`16.70 MB`），3× 空载 `smoke_stage1.py` **`wall=10.41s`（`10.40/10.40/10.42s`）、`max_rss=269.3 MB`（vs `272.7 MB`）**，`compiler Debug -p0/-p4`、根包、`pkgs`、`cli` 与 18 项 `packages/test` 目标全绿。

## Next Queue

1. **轻量诊断与结构消减先行（`DX-48`、`DX-53`）或直接进入 `MP-1..6` 模块路径前缀简化**：
    - `DX-48` 修复单分区绕过 `type_shards` 可达摇树（`types/` `7.51 -> 2.47 MB`）；`DX-53` 拆分 `executeCanonical` 分析期草稿区压降 `03e`。
2. **构建速度下一跳与统一布局（`BS-1b` + `MVS-5..7` + `BS-3` 32–64 稳定分片 + `CZ-3..6`）**：
    - `BS-1b` 沉降固定容器至 `RtShard`、`TypeHash` 去重 `GlueShard` 消 `N=16` 膨胀（实测 `+8.78%`），随后 `BS-3` 解除 `CAP=4`。
3. **第二大阶段终局内存极限（`RSS-2a..2d` 协同 `BIR-0..4` / `BS-4..6` -> 12 核满速 `85–110MB` & `<= 3.5s`）及剩余架构与自举收口（`BT-12..29`、`AR-*`、`SH-2.2..FS-5`、`CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
