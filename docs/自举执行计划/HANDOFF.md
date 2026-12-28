# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w675-stage3/bin/zxc-bootstrap`（`15,968,128 B` / `15.23 MiB`, `-Dgenerated-partitions=0`, `SHA-256 64403816adf661917b1dc092d11c3107db2747ebae4a521f9c0d4de5caddd4f1`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-675.md](waves/wave-675.md)：完成 `w675-stage3` 三阶段不动点晋升及 `AR-31` 编译器优化与抗压单测提交（`Map.get`/`Map.has`/`Set.has` 只读键放行 `[128]u8` 栈缓冲、SWAR 优先 8B `scanStringFast` + 单 `vec16_u1` movemask + 内联 `skipStringAt`/`readStringZeroCopy`；`test-ju2=9/9`、`test-standard-json`、`test-ownership-contracts` 与 `packages/compiler` 全绿）。

## Next Queue

1. **`plan-675` 收口**：恢复 `skills/blood-as-teacher/` 基准，完成清理后三阶段 `w676-stage3` 不动点与空闲隔离 `BT-14 --assert-target` + `json_ndjson_64k` / `json_gharchive_events` 验收并勾选 `[x] JU-3`、`[x] BT-14`。
2. **后续队列**：`[ ] JU-4` → `[ ] DX-89` → `[ ] DX-86` / `[ ] DX-87` / `[ ] DX-84` 余项 / `BT-13..20` / `BT-25..29` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
