# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w679-stage3/bin/zxc-bootstrap`（`15,968,128 B` / `15.23 MiB`, `-Dgenerated-partitions=0`, `SHA-256 ca0fbd997b47989dc365ad3bb1a06fdf37dc7f644aeebd2ded700e7a57030e49`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-679.md](waves/wave-679.md)：完成 `[x] DX-89`（`@runtime_ast/mut` 扩展 14 个共享组合子、`json_codec/` 从 `146/16,724L` 压至 `93/14,842L` 且零重复零微碎片、`crypto_blake3_core.zig` 内联 `test` 迁至 `packages/test`、`w679-stage3` 体积 `-48 KiB` 且三阶段不动点 + `wasm_kernels` 基准全过）。

## Next Queue

1. **`plan-680`（`[ ] CL-1..2`）**：在 `zxc lint` 禁止无括号混用 `&&`/`||` 与跨行多条件布尔表达式并强制改用 `condition` 列表（单项上限放宽至 60 列、超宽提示扁平化拆分；`match` 超限分支外提扁平 `const`），随后分包清理全仓存量并同步文档。
2. **后续队列**：`[ ] DX-86`（第 1 步） / `[ ] DX-87` / `[ ] DX-84` 余项 → `BT-13, BT-15..20, BT-25..30` / `CM-1..4` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
