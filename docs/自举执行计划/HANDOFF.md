# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w680-stage3/bin/zxc-bootstrap`（`15,968,128 B` / `15.23 MiB`, `-Dgenerated-partitions=0`, `SHA-256 9cc12cb126e5de1c4a369f4c039e3b81a1f00abfe70ef8febfb5ffbb136ca0d7`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-680.md](waves/wave-680.md)：完成 `[x] CL-1..2`（解析器禁止无括号混用 `&&`/`||`、放宽 `condition` 列表至 60 列、落地 `match-arm-complex-condition`/`multiline-logical-expression`、修复 RX 条件列表排版、清零全仓 17,795 文件 `CL-2` 存量并同步全部规范/CLI/4 语种官网文档，合入巡检项 `DX-91`；`w680-stage2==w680-stage3` 与全套测试全过）。

## Next Queue

1. **`DX-91(1)-(2)` / `DX-87` / `DX-84` / `DX-86(1)`**：收口 `ExprNode` 括号元数据 + `condition/width` 复用、`rx/analysis/context/` 去 `copy().push()` 减负压回冷启动墙钟裕量，随后推进 `DX-86` 第 1 步。
2. **语言与自举队列**：`CM-1..4`（同步收口 `BT-30`）→ `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`。
3. **`DX-63` / `DX-68(2)` / `DX-91(3)`** 保持待用户确认。
