# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w654-stage3/bin/zxc-bootstrap`（`14,950,224 B` / `14.26 MiB`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-654.md](waves/wave-654.md)：完成 `[x] DX-79`（统一 `bound_step_core.zx` + `bound_step_types.zx`、精简 `upper_step`/`witness_step` 并物理删除 5 个重复/微碎片文件、清零 3 处单轮假 `loop`、收紧 `writes.zx` `MutWrite` 写根并补齐 `mut_lowering_test.zig` 外层循环正反例）与 `[x] DX-80`（补齐 `SKILL.md`/`rules/代码规范.md` `mut` 文档与 `test-doc-examples` `70/70`、对齐 `packages/test/` `.fast` `.strip` 消除 LLVM `-Ofast` SEGV、对齐 5 处 `build.zig` `.fast` 默认 4 分片）；单区 `w654-stage2 == w654-stage3`（`14,950,224 B`），默认 `ReleaseFast` `80.29s / 2.15 GiB`，3x `smoke_stage1.py` `10.00–10.08s / 252MB`。

## Next Queue

1. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-22`/`BT-25`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
2. **`DX-63` / `DX-68(2)`** 保持待用户确认。
