# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w608-stage3/bin/zxc-bootstrap`（`17,482,480 B` / `16.67 MB`, `SHA-256 3fb4d32ffcb178281d468bb8f57d07d36338873b6a5c27599d4115b844b5e5f8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；迭代期一律仅重编 `stage1` 过门禁，封口前仅跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-608.md](waves/wave-608.md)：完成 `RSS-1d` 并落地 `RSS-1c`/`RSS-1e` 前半程主切口（零拷贝 `Cache.adopted_arenas`、`zx.Arena` 16 KiB 页对齐与原地缩容、`uniqueness` 无锁池+借用计划、`03f` 前端页池整退及 RX `type_suffix`）；`w608-stage1 == w608-stage2 == w608-stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.49s`（vs `10.51s`）、`max_rss=310 MB`（`-16 MB`，`03f 125MB`/`05c3 279MB`/`06b 255MB`）**，`Debug -p0/-p4`、`cli`、`pkgs` 与全 15 项 `packages/test` 全绿。

## Next Queue

1. **第一大阶段内存削峰收官与预编译底座（`RSS-1c`/`RSS-1e` 收口 → `BS-1a` [方案](../zx_build_speed_architecture_plan.md)，零降速硬红线 `avg wall <= 10.49s`）**：
    - 拆解 `03e`（`+219 -> +307 MB` 瞬态尖峰）、`05c3`（`279 -> <= 245 MB`）与四分区 `06c_sigs_done`（`+360 MB` 尖峰），将全冷烟测与默认模式峰值压至 `<= 240–250 MB`（`165–190 MB` 终局第 1 档），随后推进 `BS-1a` 预编 `libzxc_rt_base.a`。
2. **模块路径简化语法与关键缺陷收口（`MP-1..6` [方案](../zx_module_path_prefixes_plan.md) + `DX-48..52` + `MVS-5..7` + `DX-44` + `BS-3` 32–64 稳定分片）**。
3. **第二大阶段终局内存极限（`RSS-2a..2d` 协同 `BIR-0..4` / `BS-4..6` -> 12 核满速 `85–110MB` & `<= 3.5s`）及剩余架构与自举收口（`CZ-3..6`、`BT-12..29`、`AR-*`、`SH-2.2..FS-5`、`CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
