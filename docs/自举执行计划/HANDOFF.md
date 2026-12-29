# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w677r-stage3/bin/zxc-bootstrap`（`16,017,376 B` / `15.28 MiB`, `-Dgenerated-partitions=0`, `SHA-256 4a145e863978db1095d6f161ae99fa30f9a06633ccfbfe6e6a090e7934de7d8f`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-677.md](waves/wave-677.md)：完成 `[x] JU-4` 与 `[x] JU-1..4` 全量收口（`prefer-typed-json-decode` `47/47`、多入口 `mixed/zx.zig` `std:json` 内置接口发布、`packages/cli` 6 处静态 JSON 迁至 `std:json`、`en/zh/ja/ko` 文档与 `doc_examples_drift_test 5/5` 全绿、`w677r-stage3` 三阶段不动点 + 3× 冒烟全过）。

## Next Queue

1. **`plan-678`（`[ ] DX-89`）**：收缩 `packages/genz/src/analysis/json_codec/` `ast/` 碎片并统一迁移至共享 `@runtime_ast/mut` 组合子（回压引导器体积与 `smoke_stage1` 耗时）+ 收口 `crypto_blake3_core.zig:541` `@memcpy`。
2. **后续队列**：`[ ] DX-90` → `[ ] DX-86` / `[ ] DX-87` / `[ ] DX-84` 余项 / `BT-13, BT-15..20, BT-25..29` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
