# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-706.md](waves/wave-706.md)：完成 `KIT-6E`（落地透传 `mut` 辅助函数 `stack_arrays` 与计数循环入口越界检查外提 + 4 条回归单测；`15.68 MiB`、`smoke_stage1=11.89s/273MB PASS` `norm_vs_w705: -0.6%`、**43/43** 规则单测、**79/79** `test-cz1`、**7/7** kit 单测与 **37/37** 基准全绿；`skip_list_ordered` `0.96× B / 1.05× Z` 且 RSS `6.48 -> 4.09 MiB` `1.02× B` 达标，`linked_list_churn` `0.90× B`，>1.50× RSS 离群项 `3 -> 2`）。

## Next Queue

1. **`KIT-6F` + `DX-116..117`（`plan-707.md`）**：收敛 `placement_call_pass_through.zx` / `placement_mut_read_only.zx` 共享 BFS（`DX-116`）与 `iteration/hoist/` 平行辅助及 `borrowed-param-cow-copy` 提示（`DX-117`），并第一性原理清零最后 2 项 >1.50× RSS（`symspell_lookup` `1.60×`、`persistent_vec_trie` `1.58×`）与收敛剩余高延迟项。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
