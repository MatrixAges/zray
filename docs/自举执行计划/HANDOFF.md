# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w670-stage3/bin/zxc-bootstrap`（`15,212,960 B` / `14.51 MiB`, `-Dgenerated-partitions=0`, `SHA-256 50a49bc19dba453afdba67fa6811ebde693668696fbd7a1aa031ca9ed25b084f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-670.md](waves/wave-670.md)：完成 `[x] DX-85`（`cap_rewrite.zig` `615L -> 268L` 迁回纯 RX/ZX、`core` 单一事实源收敛与 26 处哨兵清理、`smoke_stage1.py` 按构建档位分组历史 RSS 曲线，干净缓存单分区 `ReleaseSmall` 三阶段不动点 `14.51 MiB` / `15,212,960 B`，3x `smoke_stage1 10.41–10.66s / 255–256MB`，`zxc_fast 31,305,504 B` 与全量测试全绿，晋升 `w670-stage3` 为新 `stage0`）。

## Next Queue

1. **后续基准与自举队列（`plan-671`）**：
    - 收口 `[ ] BT-12` 余项与 `[ ] BT-22`、`[ ] DX-84` 余项，随后 `BT-13..20`/`BT-25..29`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
2. **`DX-63` / `DX-68(2)`** 保持待用户确认。
