# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w644-stage3/bin/zxc-bootstrap`（`14,868,192 B` / `14.18 MiB`, `SHA-256 19c0cc0c4076c52e753f19791bbbd40c1a7ed3e580c50dba60cdc9e9cd6c1a6e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；重测试拆批并用 `run_bounded.py` 防超时。

## Latest Completed Wave

- [wave-644.md](waves/wave-644.md)：修复 `MutProject`/`MutWrite` `proven_bounds` 省略越界检查、`Kind.List` OOM 效应与 `bounds` 非索引 `mut` 健全性，收口 `[x] DX-69`（`WorkerSlab` 跨调用尾页复用与 `16 KiB`/`>64 B` 边界测试）及 `[x] DX-71`（拆模 `<State>` ABI 死类型裁剪、`standard_abi.zig` 全量原生函数保留、`Request.claim_lock` 根治 `S2-multi-root-b2` 并发 `Thread.zig:751` 崩溃），并登记 `[ ] DX-72`；三阶段逐字节一致（`14.18 MiB`）且全部 18 套 `packages/test` + `compiler`/`pkgs`/`cli` + `SCRUB`/`SCRUB+GUARD` + 3× 闲置 `smoke_stage1.py`（`10.22–10.34s / 253MB`）全绿，晋升 `w644-stage3`。

## Next Queue

1. **`Plan 645`：`brc_10m` 纯基准提交与 `BT-21` / `BT-24` / `MVS-6` 隔离达标收口（`AR-31`，零编译器改动）**:
    - 将暂存的 7 份 `brc_10m` 基准源码还原至 `skills/blood-as-teacher/subsystems/zray_sub/`，在完全空闲状态下单独运行 `run_subsystems.py --assert-target`（`BT-21`、`BT-24`）与 `run_bench.py --group BT-21 --assert-target` 并收口 `[x] BT-21`、`[x] BT-24`、`[x] MVS-6`。
2. **`DX-72`、`MVS-7` 与后续 `BT-*`/`BS-*`/`RSS-*`**:
    - 修复 `DX-72`（常量移位越界编译期诊断），推进 `BT-25`（`std:csv`/`std:json/ondemand`/`std:compress`）、`MVS-7`（Lint 引导、`lineCol` 与文档）、`BT-12..23`、`BS-1b`、`RSS-2a..2d` 与 `AR-*`/`SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
