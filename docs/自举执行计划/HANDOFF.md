# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w604-stage3/bin/zxc-bootstrap` (`16.69 MB`, `17,499,168 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-47`/`DX-46`/`DX-45(1)`/`DX-42`，解锁无文本回扫约束的 `BS-2`)
- **Offline Zig Archive**: `.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz`
- **SHA-256**: `b967da9117c534d1b6356aad1aa6fd74e3e64908fbc484e365ef73c1c502280b`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `default` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-604.md](waves/wave-604.md)：完成 `DX-47`（`mut_mask` 位 31/31 参数单一事实源与上限报错修正）、`DX-46`（结构化 `constant_synthetic` 标记取代前缀猜测并拆分 `expand_chunks`/`scan_function`）、`DX-45(1)`（`PureAstBundle.collectRegularCalls` 结构化调用边取代 `regular_calls` 文本扫描）与 `DX-42`（`SKILL.md` `FixedArray` 示例与 `bounds/` 槽位收敛）；三阶段逐字节一致，`cli`/`pkgs`/`Debug p0` 与 12 项核心套件全绿，2× 空载 `smoke_stage1.py` **`10.69s / 10.73s`**、`630 / 625MB`、`ast_check=PASS`、`STAGE1_SMOKE=PASS`。

## Next Queue

1. **Plan 605 — `BS-2`（单分片单文件 `shard_XX.zig` 与消除 `original/` 双树，现已由 `DX-45(1)` 解锁）**：按结构化调用边做单文件分片汇总并做严格隔离 A/B 实测，压降冷构建小文件与墙钟耗时。
2. **随后推进统一 24B ABI 与 `Mut`/所有权收口（`MVS-5..7`；[方案](../zx_mut_mutable_value_semantics_plan.md)）+ `DX-44` 验证卫生**：
    - `MVS-5`（24B `{ ptr, len, cap }` 统一布局、消双套 `val_*`/`viw_*` 与 `.call`/`.callValue` 胶水）→ `MVS-6`（确定性 `zx.drop` + `zx.Arena` 贯通 + `AstState` 瘦身）→ `MVS-7`（标准库/基准/核心热路径迁用 `mut`）；
    - `DX-44`（`conformance-frontend` 210/6,693 + `test-private-functions` 2/13）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `BS-1` / `BS-3` / `CZ-4..6` / `BT-12` / `BT-16` → `BIR-0..4` / `GBIR-0..5` → `AR-6` / `AR-1..3` / `AR-8` / `AR-24` / `AR-28`；
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` → `SH-6` → `FS-4` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
