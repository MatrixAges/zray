# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-713.md](waves/wave-713.md)：完成 `[x] DX-121` + `KIT-6K`（统一 `analysis/ir/{unwrap_scopes,peel}.zx` 并物理删除重复剥壳循环与 `mutation/ir_peel.zx`、按需零分配早退 `TupleScopeIndex` 与紧凑可达 `order` 逃逸判定、存活函数 `caller_index` 裁剪与循环捕获/SROA `Field`/深度 12 余归纳独占证明；全套 37 类基准冗余 `reserveExclusive` `353 -> 143`（`-59.5%`），`disjoint_set_uf 0.95x B / 1.00x Z`、`fenwick_prefix 0.65x B / 1.04x Z`、`linked_hash_map_order 1.05x B / 0.71x Z` 等 `12/37` 项入线，`segment_tree_lazy 1.47x->1.21x Z / 0.91x B`；`smoke_stage1` `12.06s / 272MB / 15.82MB PASS`，**388/388** 核心测试与 **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`KIT-6L` 剩余热点第一性原理代码生成攻坚（`plan-714.md`，严守 `AR-31` 与 `15w_norm_low` 守卫）**：分析剩余 `lat_over_1.06x=25` 生成 `.zig`，从第一性原理攻克跨包小比较/度量辅助函数内联与无堆逃逸热循环栈/预留缓冲消除（`vp_tree_metric`、`interval_tree_stab`、`suffix_array_lcp`、`fuzzy_map_myers`、`ordered_set_rank`、`persistent_vec_trie`、`history_time_travel`、`matrix_ikj_mul`）。
2. **`KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
