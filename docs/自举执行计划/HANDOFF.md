# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w681-stage3/bin/zxc-bootstrap`（`15,968,128 B` / `15.23 MiB`, `-Dgenerated-partitions=0`, `SHA-256 847e728d68295064ca8c4e8fa44e9846315c2f0318c2b6e103303ef4c9d92d6d`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-681.md](waves/wave-681.md)：完成 `DX-91(1)+(2)+(3a)` 与 `[x] DX-87`（`ExprNode` 保留括号元数据、消除 3 处 Lint 手写字节扫描、复用 `condition/width`、修复 `const x = (` 换行并完成全仓 626 文件清理与 13 处新检出超长逻辑表达式收敛、清零 `rx/analysis/context/` 18 处 `copy().push()`；`w681-stage2==w681-stage3` 与全套测试全过）。

## Next Queue

1. **`DX-86(1)`**：打通同步非逃逸 `loop` 内对已有 `mut` 形参/独占局部的直接原地读写与透传（零新公开语法），消除 `fused_back.zx`/`fused_fill.zx` 状态透传样板。
2. **`CM-1..4`（同步收口 `BT-30`） → `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`**。
3. **`DX-63` / `DX-68(2)` / `DX-91(3b)`** 保持待用户确认。
