# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-718.md](waves/wave-718.md)：收口 `[x] DX-123` + `KIT-6P`（统一 `entry/{const,inlined}.zx` 语义内联安全性判据并补齐 `thinCalleeSafe` 与 `mut` 零分配调用传播、`origins.zx` 统一复用 `unwrapScopes` 支持多层 `Reference` 穿透与仅反向边重扫、`Arena.resize` 单次 `sizeClass` 去重；37 类基准 `linked_list_churn 0.754ms (-49.6%, 0.81x B)`、`deque_window 0.99x B / 1.03x Z`、`vp_tree_metric 1.04x Z`、`matrix_ikj_mul 1.06x Z`、`ordered_map_btree 1.06x B`、`18/37 <= 1.06x Zig`、`rss_over_1.50x=0`；`smoke_stage1` `12.04s / 273MB / 15.87MB (+0 B) PASS`（`emit 7952ms`），**92/92** `cz1` + **23/23** `bt17` + **35/35** `mut` + **166/166** `ownership` + **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`KIT-6Q` 剩余延迟离群项第一性原理攻坚（`plan-719.md`）**：导出生成 `.zig` 深挖 `interval_tree_stab`、`ordered_set_rank`、`trie_radix_prefix` / `trie_map_lookup`、`inverted_index_gallop`、`persistent_vec_trie` / `history_time_travel` 根因，在 `genz`/`compiler` 继续消减跨模块/结构体返回拷贝、间接下标边界检查与临时切片开销。
2. **余下 `KIT-6` 收口 → `KIT-7` → `GS-1..4` → `DX-93, DX-96..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
