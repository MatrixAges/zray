# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-705.md](waves/wave-705.md)：完成 `KIT-6D`（打通 `stack_arrays` 并在 `cz1_compact_codegen_test.zig` 补齐 5 条回归单测；`15.65 MiB`、`smoke_stage1=11.95s/273MB PASS` `norm_vs_w704: -0.5%`、**43/43** 规则单测、**75/75** `test-cz1`、**7/7** kit 单测与 **37/37** 基准全绿；18 模块 32 栈缓冲生效，`persistent_map_hamt` `0.96× B / 1.05× RSS`、`persistent_set_hamt` `1.05× B / 1.03× RSS`、`history_time_travel` `1.39× RSS`，>1.50× RSS 离群项 `6 -> 3`）。

## Next Queue

1. **`KIT-6E`（`plan-706.md`）**：第一性原理推进循环边界检查外提（`vp_tree_metric`、`interval_tree_stab`、`suffix_array_lcp`、`segment_tree_lazy`、`graph_csr_algos`）、小 `mut` 辅助函数去重复 COW/内联（`deque_window`、`persistent_stack_share`、`linked_list_churn`）与剩余 3 项 >1.50× RSS（`skip_list_ordered`、`symspell_lookup`、`persistent_vec_trie`）。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
