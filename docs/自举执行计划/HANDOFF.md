# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (`14.28 MB`, `14,978,352 B`, `-Dgenerated-partitions=4` 默认；完成 `EX-1` + `EX-2` ZX `const expression` 列表语法、格式化与三阶段晋升)
- **Offline Zig Archive**: CLI 与测试构建涉及 `packages/std` 变更时务必带 `-Dzig-archive=.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz` 避免 `bundle-zig` 网络重拉耗时超时。
- **SHA-256**: `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `default` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-600.md](waves/wave-600.md)：完成 `MVS-1` 与 `MVS-2`（ZX `mut` 形参/尺度 A 透传、`mut v = m.get(k) ?? init` 槽位投影、`core` IR 扩展与指纹编解码、RX `E5` 守卫、`zxc format` 与 `mut_check/` `E1..E4` 独占律检查器，全仓彻底 `inout -> mut` 改名、收敛 `mut_check`/`mut_lower` 碎片、纯 ZX 优化 `heap/provenance` 预计算 `SlotCounts` + 脏工作表、并行 `FunctionFactsPart` 并登记 `DX-44`）；`compiler`/`cli`/`test-mut`/`test-ownership-contracts`/`test-bt17` 与 9 套件全绿，2× 空载 `smoke_stage1.py` **`11.67s / 11.56s`**（`648 / 639MB`, `15.87MB`, `STAGE1_SMOKE=PASS`）。

## Next Queue

1. **紧随开独立性能优化波落地 `BS-1a` / `BS-2` / `CZ-1`**（遵照 `docs/behavior_health_diagnosis.md` 纠偏指令与 [zx_build_speed_architecture_plan.md](../zx_build_speed_architecture_plan.md) / [zx_compact_zig_codegen_plan.md](../zx_compact_zig_codegen_plan.md)，先进一步压低 `smoke_stage1.py` 至 `< 8.5s` 并削减生成 `.zig` 冗余，严禁与功能波混编）。
2. **随后推进 `mut` 后端直降、三阶段自举晋升与统一 24B 布局（`MVS-3..7`；[方案](../zx_mut_mutable_value_semantics_plan.md)）+ `DX-44` 独立验证卫生清零波**：
    - `MVS-3`（`genz` 将 `mut` 参数/局部槽位投影/`mutWrite` 降为 `*T` 单寄存器可变指针与 `Map.getOrPutDefaultPtr` 单次探测）→ `MVS-4`（`dispatch.zx:177` 改名并三阶段晋升 `stage0`）→ `MVS-5..7`（24B 统一 ABI、消双套 `val_*`/`viw_*`、`AstState` 瘦身 `AR-22`/`DX-43`、`mut_check/e3.zx` `LineMap` 与 `BT-17` 全绿）；
    - `DX-44` 独立波清理 `conformance-frontend`（`210/6,693`）与 `test-private-functions`（`2/13`）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `BT-12` / `BT-16` / `DX-42` → `BIR-0..4` / `GBIR-0..5` → `AR-6` / `AR-1..3` / `AR-8` / `AR-24` / `AR-28`；
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
