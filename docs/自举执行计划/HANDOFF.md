# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w665-stage3/bin/zxc-bootstrap`（`15,114,448 B` / `14.41 MiB`, `-Dgenerated-partitions=0`, `SHA-256 290adf85e6713acdd1b511c94388af4984bfd5e8a1a566d587f4f63c6c3ca748`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-665.md](waves/wave-665.md)：完成 `[x] DX-83`（`seed.tar.gz` 回退告警、`generate_parser`/`resident/service` 阶段错误上下文、`build.zig` `conformance` `stage0` 透传）与 `DX-84` 首阶段及跨清单缓存键修复；单分区 `w665-stage2 == w665-stage3`（`14.41 MiB`，3x 冒烟 `10.24–10.30s / 254–255MB`，同口径 `w663` 为 `14.29 MiB / 254.3MB`），`ReleaseFast ./zig-out/bin/zxc`（`31.16 MB`）与全量 16 项测试通过。

## Next Queue

1. **紧邻待办规划（`plan-666`）**：
    - 收口 `BT-12` 余项（`nbody`、`analysis/entry/`）与 `[ ] BT-22`（纯叶子自动内联 + 循环不变 SIMD LUT 提升，打通 `utf8_validate_16mb` / `hex_decode` / `compress_gzip` 解码）。
    - 视收益推进 `[ ] DX-84` 余项（`ast_slices.zx` 语义直传、`bounds/` 深度收敛与 `bounds_seed.zx` `FactKind` 编码化简）及 `[ ] PW-1..4`。
2. **后续基准与自举队列**：
    - 剩余 `BT-13..20`/`BT-25..29`，随后 `SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
