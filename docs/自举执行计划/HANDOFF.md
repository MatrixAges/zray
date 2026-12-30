# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-704.md](waves/wave-704.md)：完成 `KIT-6C`（`cow_prelude` 外提 + `stack_arrays` 合并）与 `DX-115`（`smoke_stage1.py` 曲线解析修复；`15.65 MiB`、`smoke_stage1=12.00s/273MB PASS` `norm_vs_w703: -1.0%`、**43/43** 规则单测、编译器单测、**14/14** `packages/test` 与 **37/37** kit 基准全绿；`linked_list_churn -24.2%`、`multi_map_chains -21.8%`、`history_time_travel -12.1%`、`kd_tree_knn 1.00× Zig`）。

## Next Queue

1. **`KIT-6D`（`plan-705.md`）**：在 `placement.zx` `no_scratch_scope` 接通顶层无增长栈数组，继续从第一性原理收敛剩余 >1.06× 耗时 / >1.50× RSS 项（`vp_tree_metric`、`graph_csr_algos`、`persistent_vec_trie`、`persistent_stack_share`、`history_time_travel`、`deque_window`、`linked_list_churn` fast、`interval_tree_stab`、`segment_tree_lazy`、`inverted_index_gallop` / `symspell_lookup` / `persistent_*` RSS）。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
