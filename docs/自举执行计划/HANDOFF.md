# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w601-stage3/bin/zxc-bootstrap` (`16.32 MB`, `17,117,840 B`, `-Dgenerated-partitions=4` 默认；完成 `CZ-1`、`CZ-2` 打印侧、`CZ-5` 零缩进空行态与三阶段晋升)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `b307f67f34c155c14a6d4663eb4bbf38d06556cc20b8d7ea551f44e03748718b`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `default` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-601.md](waves/wave-601.md)：完成 `CZ-1`（Zig 14 级优先级表 + `else if` 平铺）、`CZ-2` 打印侧（`<=16B` 小负载直返 `return error.*` + IEEE-754 十六进制浮点字面量）与 `CZ-5` 零缩进零空行紧凑密度，修复 `signature/initialize.zx`、`type_shards/scope/scan.zx`、`dispatch.zx` `used_scratch` 与 `mixed/cutoff` `Blake3State` 等自举隐患并三阶段晋升；`main` 生成 `.zig` **`60.64 MB -> 40.72 MB`（`-32.8%`）**、括号 **`3,398,717 -> 479,756`（`-85.9%`）**、15 项套件全绿，2× 空载 `smoke_stage1.py` **`10.76s / 10.81s`**（`609 / 617MB`, `16.32MB`, `STAGE1_SMOKE=PASS`）。

## Next Queue

1. **继续独立性能优化波落地 `BS-1a` / `BS-2`（单分片单文件）与 `CZ-2` 剩余项 / `CZ-3`**：按 [zx_build_speed_architecture_plan.md](../zx_build_speed_architecture_plan.md) 与 [zx_compact_zig_codegen_plan.md](../zx_compact_zig_codegen_plan.md) 消除 7,300+ 小文件 I/O 税与结构化 AST 单次临时变量/空转 `block_N`，进一步压低 `smoke_stage1.py` 与下游 Zig 编译耗时。
2. **随后推进 `mut` 后端直降、三阶段自举晋升与统一 24B 布局（`MVS-3..7`；[方案](../zx_mut_mutable_value_semantics_plan.md)）+ `DX-44` / `DX-45` 验证卫生与自举收口波**：
    - `MVS-3`（`genz` 将 `mut` 参数/局部槽位投影/`mutWrite` 降为 `*T` 单寄存器可变指针与 `Map.getOrPutDefaultPtr`）→ `MVS-4`（三阶段晋升 `stage0`）→ `MVS-5..7`（24B 统一 ABI、消双套 `val_*`/`viw_*`、`AstState` 瘦身）；
    - `DX-44`（`conformance-frontend` 210/6,693 + `test-private-functions` 2/13）与 `DX-45`（消除 `scan_one.zx` 文本回扫、烟测 `ast-check`、单分区 `std:sys/crypto` ABI）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `BT-12` / `BT-16` / `DX-42` → `BIR-0..4` / `GBIR-0..5` → `AR-6` / `AR-1..3` / `AR-8` / `AR-24` / `AR-28`；
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
