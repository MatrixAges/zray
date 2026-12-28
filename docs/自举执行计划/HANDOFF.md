# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w671-stage3/bin/zxc-bootstrap`（`15,229,376 B` / `14.52 MiB`, `-Dgenerated-partitions=0`, `SHA-256 bcde6544e8f9da07701ca8ffa3733e8a3714f54cc3fef4bb3d5c15e09049f570`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-671.md](waves/wave-671.md)：合入 `plan-671` Milestone 1（`genz` 叶子 `u8[]` 内联/堆溯源/过程间边界消除 `nbody 0.93x`、`utf8_valid.zx 0.70x`、`std:compress/inflate` `gzip_dec_bin 0.73x`、`std:compress/deflate` `gzip_enc_text 0.66x` & `gzip_enc_bin 0.98x`；`BT-22` BVR `3/3`、`BT-12` BVR `9/9`；单分区 `ReleaseSmall` 三阶段不动点 `14.52 MiB` / `15,229,376 B`，3x `smoke_stage1 10.44–10.55s / 255–256MB`，`zxc_fast 31,337,472 B`，晋升 `w671-stage3` 为新 `stage0`）。

## Next Queue

1. **`plan-672`**：解决 `[ ] DX-88`（`packages/test` Debug 缓存暴涨/复用预编 `zxc`）并调整 `level_two_table_wide.zx` 惰性匹配阈值压降 `gzip_dec_text` 孤立字面量，关闭 `[ ] BT-22` 与 `[ ] BT-12`。
2. **后续队列**：`[ ] DX-86` 第一步、`[ ] DX-87`、`[ ] DX-84` 余项、`BT-13..20`/`BT-25..29`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
