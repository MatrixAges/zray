# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-715.md](waves/wave-715.md)：完成 `[x] DX-122` + `KIT-6M`（统一 `ir_lookup` `MutBind` 查找消除平行 `Scope` 全扫、6 个近上限分析模块全拆至 `<= 244L`、单遍 `scanExprFlags`、`ExpressionKind.Match` 独占出生证明、单层嵌套标量 `record_result`、`Tuple`/宽分支纯循环核内联与单调用 `thin_wrapper` 守卫；37 类基准 `reserveExclusive` `36 -> 32`，`bit_vector_rank_select 1.02x B / 1.05x Z` 与 `skip_list_ordered 0.97x B / 1.05x Z` 双线入线，`matrix_ikj_mul 0.99x Z`、`kd_tree_knn 1.13x B / 1.19x Z`（`-15%`）、`linked_list_churn 1.01x B`、`segment_tree_lazy 0.90x B / 1.14x Z`、`rss_over_1.50x=0`；`smoke_stage1` `12.04s / 274MB / 15.85MB PASS`（`emit 7971ms`），**390/390** 核心测试与 **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`KIT-6N` 剩余高倍率延迟项第一性原理代码生成攻坚（`plan-716.md`，严守 `AR-31` 与 `15w_norm_low` 守卫）**：剖析 `kit-bench-715` 中 `vp_tree_metric`、`persistent_stack_share`、`history_time_travel`、`suffix_array_lcp`、`interval_tree_stab`、`linked_list_churn` 生成 `.zig`，攻克跨模块内联/边界上提与循环原地状态消除。
2. **`KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
