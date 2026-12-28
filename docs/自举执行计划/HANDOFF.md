# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w676-stage3/bin/zxc-bootstrap`（`15,968,128 B` / `15.23 MiB`, `-Dgenerated-partitions=0`, `SHA-256 89f54aff9e6c05b551733ebba5bdd70ad6d001f68ba4e07ec8eb4733356d5a53`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-676.md](waves/wave-676.md)：完成 `w676-stage3` 晋升与空闲隔离 `BT-14`（7/7 PASS，0.62x–1.05x Blood）、`json_ndjson_64k`（`3.246 vs 5.582 ms = 0.58x`）及 `json_gharchive_events`（`3.531 vs 4.199 ms = 0.84x`、`11.88 vs 12.84 MiB`）验证并收口 `[x] JU-3` 与 `[x] BT-14`。

## Next Queue

1. **`plan-677`（`[ ] JU-4`）**：`prefer-typed-json-decode` lint 规则、工具链静态 JSON 解析/编码升级与 4 语种官网/语言文档防漂移闭环（3 轨并发）。
2. **后续队列**：`[ ] DX-89` → `[ ] DX-86` / `[ ] DX-87` / `[ ] DX-84` 余项 / `BT-13, BT-15..20, BT-25..29` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
