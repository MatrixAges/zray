# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-717.md](waves/wave-717.md)：完成 `KIT-6O`（`origins.zx` 逐项 `TupleField` 别名传播、`unit_meta` 统一 `maximum_body_expressions` 消除 `192` 漂移并打通零分配调用循环核与 `moveToFront` 类纯 `mut` 叶子内联、`zx.Arena` 块尾 `64B..4096B` 原地 `resize`/`remap`；37 类基准 `lat_over_1.06x` `25 -> 23`、`14/37` 双线入线、`rss_over_1.50x=0`，`linked_list_churn 0.96x B / 1.41x Z`、`kd_tree_knn 0.97x Z`、`fenwick_prefix 0.65x B / 1.05x Z`、`trie_radix_prefix 1.16x B / 1.10x Z`、`fuzzy_map_myers 4.476ms`；`smoke_stage1` `12.11s / 276MB / 15.87MB PASS`（`emit 7974ms`），**395/395** 核心测试与 **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`DX-123` + `KIT-6P` 语义内联收敛、多层 `Reference` 输入别名单遍快路径与 `resize` `sizeClass` 去重（`plan-718.md`，响应 `05:03` 健康诊断）**：统一 `entry/inlined.zx` 语义安全性判据（停止微调 `maximum_*_expressions`，补 `thin_wrapper` 被调方守卫与零分配 `mut` 辅助调用）、`origins.zx` 复用 `analysis/ir/unwrapScopes` 并支持多层 `Reference` 穿透与仅反向边重扫（彻底清零 `mod_p76crv7u`/`mod_h8qyxs1o` 剩余 5 处 `tuple_fromSlice`）、去重 `resize` 双份 `sizeClass`。
2. **余下 `KIT-6` → `KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
