# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w652-stage3/bin/zxc-bootstrap`（`14,917,392 B` / `14.23 MiB`, `SHA-256 9345cbb4d3aac57cf43ba6f090ee39973757ce0b14811b3c87991366195d2158`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（恢复内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-652.md](waves/wave-652.md)：`arena_runtime` 单块 8 MiB 缓存档（总限 8 MiB 不变）、`hex_encode_raw` 64B 展开、8 路 AArch64 BLAKE3（`4.176 ms / 16 MiB`）、两步流水线 12 位 `inflate` + 3–6 级单块双表 `deflate`、带引号/CRLF `csv` 直通，并将 `AGENTS.md` 切回 `CODEX_DELEGATION=off`（`AR-31`，零 `skills/blood-as-teacher/` 改动）；单区 `w652-stage2 == w652-stage3`（`14,917,392 B`），3x `smoke_stage1.py` `10.11–10.40s / 251–254MB`。

## Next Queue

1. **孤立基准复测、`BT-22`/`BT-23`/`BT-25` 收口与 `[ ] DX-78`**：
    - 跑 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --assert-target` 验证 `BT-22`/`BT-23`/`BT-25`（若已达标即闭环勾选，否则收口进入 `[ ] DX-78` 修 `genz/bounds` 消除 `emit_block`/`inflate` 冗余越界检查）。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-26..29`、`TK-2..4`、`MP-1..6`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
