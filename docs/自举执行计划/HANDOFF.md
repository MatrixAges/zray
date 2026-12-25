# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w606-stage3/bin/zxc-bootstrap` (`16.66 MB`, `17,465,840 B`, `-Dgenerated-partitions=4` 默认；完成 `RSS-1a` 削平 `facts`/`basis` `parallelMap` 并发洪峰)
- **Offline Zig Archive**: `.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz`
- **SHA-256**: `1c46b825d6241950e8054e3218a493c0397e69a674af4402e207dd3770282760`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`。

## Latest Completed Wave

- [wave-606.md](waves/wave-606.md)：完成 `RSS-1a`（`arena_runtime` 页对齐与去重、`TransformKind.ParallelMap` worker `zx_scratch_allocator` 放置 + `workers/exit.zx` 保留请求、`collect.zx`/`run_layer.zx` `copy(...)` 上提与活跃集收敛、`Part`/`Basis` 无锁 `zx.Arena` 即释）；`w606-stage2 == w606-stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.52s`（vs `10.55s`）、`max_rss=428 MB`（`-192 MB` / `-31.0%`）**，`04->05b` **`170->203->199 MB`**，`Debug -p0/-p4`、`cli`、`pkgs` 与 14 项 `packages/test` 全绿。

## Next Queue

1. **第一大阶段内存削峰与预编译底座（`RSS-1b..1e` [方案](../zx_rss_optimal_execution_plan.md) + `BS-1a` [方案](../zx_build_speed_architecture_plan.md)，零降速硬红线）**：
    - `RSS-1b`（压低前端 `02a->03d->03e` `396–415 MB` 重叠尖峰至 `<= 240 MB`）→ `RSS-1c`（`05c` `318 MB` 工作池有界回卷）→ `RSS-1d`（`06b` 渲染尾页调优）→ `RSS-1e`（清一次性模式通用堆扣留空壳页至 `165–190 MB`）+ `BS-1a`（预编 `libzxc_rt_base.a` 压墙钟 `<= 8.0s`）。
2. **模块路径简化语法与关键缺陷收口（`MP-1..6` [方案](../zx_module_path_prefixes_plan.md) + `DX-48` + `DX-49`）+ `MVS-5..7` + `DX-44` + `BS-3` 32–64 稳定分片**。
3. **第二大阶段终局内存极限（`RSS-2a..2d` 协同 `BIR-0..4` / `BS-4..6` -> 12 核满速 `85–110MB` & `<= 3.5s`）及剩余架构与自举收口（`CZ-3..6`、`BT-12..29`、`AR-*`、`SH-2.2..FS-5`、`CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
