# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w658-stage3/bin/zxc-bootstrap`（`14,983,136 B` / `14.29 MiB`, `SHA-256 4b3e152a18ac6692ef5c2cfde623ba094e61e5e839e33f84fca3171732c9802e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-658.md](waves/wave-658.md)：完成 `[x] MP-3`（清缓存三阶段单区 `ReleaseSmall` 自编译 `w658-stage1 == w658-stage2 == w658-stage3` 字节一致 **`14,983,136 B`**，3x `smoke_stage1.py` `10.08–10.14s / 253MB` `ast_check=PASS`，晋升 `w658-stage3` 为新 `stage0` 并全绿通过 `pkgs`/`compiler`/`cli`/root `ReleaseFast` `30,973,120 B` 及 `MP-1`/`MP-2`/formatting/lint 用例）。

## Next Queue

1. **模块路径与前缀专项（紧邻下一波）**：
    - `MP-4`（清零全仓 `348` 处原始 `>=3` 层 `../../../`、开启 `zxc format` 实时折叠 `..N/` 与 `zxc lint` 阻断 error，核验生成 `.zig` 逐字节不变与 `unref == 0`）→ `MP-5` → `MP-6`。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-22`/`BT-25`、`BT-26..29`、`TK-2..4`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
