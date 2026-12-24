# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w602-stage3/bin/zxc-bootstrap` (`16.51 MB`, `17,316,944 B`, `-Dgenerated-partitions=4` 默认；完成 `CZ-2`、`CZ-3` 打印侧零拷贝化简、`DX-45(2)(3)` 与三阶段晋升)
- **Offline Zig Archive**: `.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz`
- **SHA-256**: `89bcceadac734fbd26a3d2228eaaa70536500eb8eb5f48e6f3bc1c2e2c8ff57f`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `default` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-602.md](waves/wave-602.md)：完成 `CZ-2`（`ebN=0`、`@as -64.4%`）与 `CZ-3` 打印期零拷贝 AST 化简（`block_N -65.5%`、`.@"0" -44.8%`、`tmp_const -34.7%`）及 `DX-45` 第 2–3 项（`smoke_stage1.py` 34 文件 `ast-check` + `signatures.zig` 断言、`-Dgenerated-partitions=0` 按子包绑定 `zxc_standard`）并三阶段晋升；`main` 生成 `.zig` **`40.72 MB -> 32.47 MB`（累计较 60.64 MB 降 `-46.5%`）**、16 项套件与 `-Dgenerated-partitions=0` 全绿，2× 空载 `smoke_stage1.py` **`10.53s / 10.55s`**（`623 / 615MB`, `16.51MB`, `STAGE1_SMOKE=PASS`）。

## Next Queue

1. **Plan 603 — 独立性能与验证收口波：`BS-2`（单分片单文件 `shard_XX.zig` 与消 `original/` 双树）+ `DX-45(1)`（结构化常规调用边取代 `regular_calls/scan_one.zx`）+ `CZ-3` 剩余 `G6` 循环死捕获/死重赋清理（或 `BS-1a` 单次预编译 `libzxc_rt_base.a`）**：按 [zx_build_speed_architecture_plan.md](../zx_build_speed_architecture_plan.md) 将 7,300+ 生成小文件收口为按分片聚合写入，并进一步压低 `smoke_stage1.py` 耗时与 `tmp_const`。
2. **随后推进 `mut` 后端直降、三阶段自举晋升与统一 24B 布局（`MVS-3..7`；[方案](../zx_mut_mutable_value_semantics_plan.md)）+ `DX-44` 验证卫生**：
    - `MVS-3`（`mut` `*T` 单寄存器可变指针直降 + `Map.getPtr`/`getOrPutDefaultPtr` 槽位投影）→ `MVS-4`（三阶段晋升 `stage0`）→ `MVS-5..7`（24B 统一 ABI、消双套 `val_*`/`viw_*`、`AstState` 瘦身）；
    - `DX-44`（`conformance-frontend` 210/6,693 + `test-private-functions` 2/13）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `BT-12` / `BT-16` / `DX-42` → `BIR-0..4` / `GBIR-0..5` → `AR-6` / `AR-1..3` / `AR-8` / `AR-24` / `AR-28`；
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
