# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w603-stage3/bin/zxc-bootstrap` (`16.67 MB`, `17,482,688 B`, `-Dgenerated-partitions=4` 默认；完成 `MVS-3` `mut` `*T` 后端直降、SwissTable 槽位投影与 `MVS-4` 三阶段晋升，解锁自举/标准库/基准使用 `mut`)
- **Offline Zig Archive**: `.zig-cache/verification-tmp/zig-aarch64-macos-0.17.1.tar.xz`
- **SHA-256**: `aac49841bc734fbd26a3d2228eaaa70536500eb8eb5f48e6f3bc1c2e2c8ff57f`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on` / `CODEX_SPEED_TIER=default` / `CODEX_CONCURRENT=6`（Codex worker 使用 `gpt-6.3-astra` `high` + `default` 档，已移除 Codex research，深度研究由主控亲自负责；worker 经轻量 `flash_lite` `codex-worker` 转发调用 `run_codex.sh` 且禁跑 `zig build`，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-603.md](waves/wave-603.md)：完成 `MVS-3`（`genz` `mut` `*T` 指针形参/Scale A 直传、SwissTable `getPtr`/`getOrPutDefaultEntry`/`getOrPutDefaultPtr` 桶内原地更新、`state_elements` 支持可变 `List<Object/Tuple>` 保留 `val_*` 状态容器及索引槽位写保护）与 `MVS-4` 三阶段逐字节晋升（`16.67 MB`，`test-mut` `19/19`，`packages/cli` + `packages/pkgs` + `-Dgenerated-partitions=0` + 12 项核心套件全绿，2× 空载 `smoke_stage1.py` **`10.72s / 10.80s`**，`626 / 625MB`，`ast_check=PASS`，`STAGE1_SMOKE=PASS`）。

## Next Queue

1. **Plan 604 — 构建速度/工具链卫生专项：`BS-2`（单分片单文件 `shard_XX.zig` 与消 `original/` 双树）+ `DX-45(1)`（结构化常规调用边取代 `regular_calls/scan_one.zx`）+ `DX-46`/`DX-47`（消除打印器临时前缀猜测与收敛 `mut_mask` 位 31 单一事实源 + 诊断文案修正）**：可并发正交拆分推进，压降构建小文件与冷编译耗时并清理诊断/打印器耦合。
2. **随后推进统一 24B ABI 与 `Mut`/所有权收口（`MVS-5..7`；[方案](../zx_mut_mutable_value_semantics_plan.md)）+ `DX-44` 验证卫生**：
    - `MVS-5`（24B `{ ptr, len, cap }` 统一布局、消双套 `val_*`/`viw_*` 与 `.call`/`.callValue` 胶水）→ `MVS-6`（确定性 `zx.drop` + `zx.Arena` 贯通 + `AstState` 瘦身）→ `MVS-7`（标准库/基准/核心热路径迁用 `mut`）；
    - `DX-44`（`conformance-frontend` 210/6,693 + `test-private-functions` 2/13）。
3. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `BS-1` / `CZ-4..6` / `BT-12` / `BT-16` / `DX-42` → `BIR-0..4` / `GBIR-0..5` → `AR-6` / `AR-1..3` / `AR-8` / `AR-24` / `AR-28`；
    - `SH-2.2` / `SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` → `SH-6` → `FS-4` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
