# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-709.md](waves/wave-709.md)：完成 `DX-119`（`[x]`）+ `KIT-6H`（统一 `types/reachability/reaches.zx` `fail-closed` 类型图 BFS 与 `bounds/unwrap_scopes.zx` 带 `limit` 别名剥壳、按需 `hoistable_cow_call` 索引与一般性 `elem_only_mut` 判据、跨函数独占 `mut` 形参 `reserveExclusive` 消除、多步/条件 `carried_slot` + `heap` 溯源 `direct` 原地写；`15.78 MiB`、`smoke_stage1=13.06s/273MB (-1MB) PASS`、**44/44** 规则单测、**86/86** `test-cz1`、**7/7** kit 单测与 **37/37** 基准全绿，`rss_over_1.50x=0 []`，`persistent_stack_share` `0.174 ms` `-49.6%`、`matrix_ikj_mul` `0.965 ms` `0.98× Z`、`persistent_map_hamt` `1.02× Z`、`fenwick_prefix` `1.05× Z`）。

## Next Queue

1. **`KIT-6I`（`plan-710.md`）**：导出并定位剩余 `KIT-6` `> 1.06x` 热点（如 `segment_tree_lazy`、`vp_tree_metric`、`interval_tree_stab`、`fuzzy_map_myers`、`persistent_stack_share`/`history_time_travel`/`persistent_vec_trie`、`graph_csr_algos`），从第一性原理在 `packages/compiler` 与 `packages/genz` 继续消除跨包单态化小函数内联/死 `Allocator`/小值句柄与切片循环阻碍。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
