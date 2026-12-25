# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w607-stage3/bin/zxc-bootstrap`（`17,482,448 B` / `16.67 MB`, `SHA-256 4cf4a9ecc29044225c0b4f4efe6ef91dba494e5da63429d43221d233f09d8757`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=fast` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `fast` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`。

## Latest Completed Wave

- [wave-607.md](waves/wave-607.md)：完成 `RSS-1b`（`omit_bodies` 轻头解析 + 64B SIMD 词法快速路径、`ParseCache` 分块释放与快速重水合、流式 `uniqueness` memo 直写、`renderPureSlices` 256 行分块与 `loop_copy` 短命页池隔离）；`w607-stage1 == w607-stage2 == w607-stage3` 逐字节一致，3× 空载 `smoke_stage1.py` **`wall=10.51s`（vs `10.52s`）、`max_rss=326 MB`（`-102 MB` / `-23.8%`）**，`Debug -p0/-p4`、`cli`、`pkgs` 与全 14 项 `packages/test` 全绿。

## Next Queue

1. **第一大阶段内存削峰与预编译底座（`RSS-1c..1e` [方案](../zx_rss_optimal_execution_plan.md) + `BS-1a` [方案](../zx_build_speed_architecture_plan.md)，零降速硬红线）**：
    - `RSS-1c`（削平 `05c` `320 MB` `prepare_scratch` 鼓包：对 `uniqueness` worker 预处理即刻 `retain_with_limit` 回卷）+ `RSS-1d`（`06b` 尾页/分批微调）→ `RSS-1e`（清一次性模式通用堆扣留空壳页至 `165–190 MB`）+ `BS-1a`（预编 `libzxc_rt_base.a` 压墙钟 `<= 8.0s`）。
2. **模块路径简化语法与关键缺陷收口（`MP-1..6` [方案](../zx_module_path_prefixes_plan.md) + `DX-48` + `DX-49` + `DX-50` + `DX-51` + `MVS-5..7` + `DX-44` + `BS-3` 32–64 稳定分片）**。
3. **第二大阶段终局内存极限（`RSS-2a..2d` 协同 `BIR-0..4` / `BS-4..6` -> 12 核满速 `85–110MB` & `<= 3.5s`）及剩余架构与自举收口（`CZ-3..6`、`BT-12..29`、`AR-*`、`SH-2.2..FS-5`、`CB-3`）直至 `docs/todos_self_hosted.md` 100% 清零**。
