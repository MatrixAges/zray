# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w605-stage3/bin/zxc-bootstrap` (`16.67 MB`, `17,482,288 B`, `-Dgenerated-partitions=4` 默认；完成 `BS-2` 单文件分片与跨 Arena 暂存区修复)
- **Offline Zig Archive**: `.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz`
- **SHA-256**: `f3b654ea17e8021739c96d2e24090883a390c60b81380a1481b85a203a59142b`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`。

## Latest Completed Wave

- [wave-605.md](waves/wave-605.md)：完成 `BS-2`（单文件 `functions.zig` / `part_k/functions.zig` 合流、`mod_*.zig -> 0`、`original/ -> 0`、`zxc_comptime` 清理）并修复 `placement/cross_arena.zx` 跨 Arena 暂存区逃逸健全性；`w605-stage2 == w605-stage3` 逐字节一致，`main.pkg.yaml` 四分区输出 `7,382 -> 182` 文件、`cli`/`pkgs`/`Debug -p0/-p4`（`395/395`）与 13 项测试套件全绿，2× 空载 `smoke_stage1.py` **`10.50s / 10.56s`**、`621 / 620MB`、`write=280ms`、`ast_check=PASS`、`STAGE1_SMOKE=PASS`。

## Next Queue

1. **第一大阶段内存削峰与预编译底座（`RSS-1a..1e` [方案](../zx_rss_optimal_execution_plan.md) + `BS-1` [方案](../zx_build_speed_architecture_plan.md)，12 核零降速硬红线）**：
    - `RSS-1a..1d`（削平 `617MB`/`407MB`/`310MB` 洪峰与渲染保留尾页，压破 `<= 245MB`）→ `RSS-1e`（清一次性模式通用堆 `~70MB` 扣留页至 `165–190MB`）+ `BS-1a`（预编 `libzxc_rt_base.a` 压墙钟 `<= 8.0s`）。
2. **`DX-48`（修复 `partitions == 0` 绕过 `type_shards` 摇树消除 `+5.04 MB` 死类型）+ `MVS-5..7`（统一 24B ABI 与 `mut` 收口，[方案](../zx_mut_mutable_value_semantics_plan.md)）+ `DX-44` + `BS-3` 32–64 稳定分片**。
3. **第二大阶段终局内存极限（`RSS-2a..2d` 协同 `BIR-0..4` / `BS-4..6` -> 12 核满速 `85–110MB` & `<= 3.5s`）及剩余架构与自举收口（`CZ-3..6`、`BT-12..29`、`AR-*`、`SH-2.2..FS-5`、`CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
