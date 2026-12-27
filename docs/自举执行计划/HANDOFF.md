# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w654-stage3/bin/zxc-bootstrap`（`14,950,224 B` / `14.26 MiB`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-657.md](waves/wave-657.md)：完成 `[x] MP-2`（`MP-2b`：`zxc format` 前缀置顶与新分组排序、`..1/`/`..2/` 自动展开、RX `<Prefix>` 置顶与路径规范化；`zxc lint` `prefix-shadow-conflict`/`unused-prefix`/`ambiguous-ancestor-prefix` 与展开后 Barrel 6 规则；`zxc map`/`show --callers`）；单区 `w657-stage1` **`14,983,136 B`**（3x `smoke_stage1.py` `10.10–10.16s / 253–255MB`，`ast_check=PASS`），`pkgs`/`compiler`/`cli`/root `ReleaseFast` 与 `test-zx-import-order`/`test-rx-formatting`/`mp2_prefixes_lint` 全绿。

## Next Queue

1. **模块路径与前缀专项（紧邻下一波）**：
    - `MP-3`（清缓存三阶段自编译 `stage0 -> stage1 -> stage2 -> stage3` 字节一致后正式晋升新 `stage0`）→ `MP-4`（清零全仓 `348` 处原始 `>=3` 层 `../`、启用实时折叠与阻断 error）→ `MP-5..6`。
2. **后续基准与自举队列**：
    - `MVS-6..7`、`BT-12..20`、`BT-22`/`BT-25`、`BT-26..29`、`TK-2..4`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
