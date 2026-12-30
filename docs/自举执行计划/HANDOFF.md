# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-703.md](waves/wave-703.md)：完成 `DX-114` 并晋升冷启动三阶段 `stage0`（`w703-stage3`，`15.62 MiB` / `-148 KB`，`BIT_EXACT=PASS`；3× `smoke_stage1` `12.00–12.28s / 272–273MB PASS`，**40/40** 规则单测、编译器单测、**12/12** `packages/test` 与 **37/37** kit 基准全绿；`ctx.body: typ_o48qn20l`、`suffix_array_lcp=0.100ms / 1.60× Blood / 0 zx.duplicate`、3 处重复 `isStorageFree` 清零）。

## Next Queue

1. **`KIT-6C` + `DX-115`（`plan-704.md`）**：合入已归档的 `cow_prelude` 与 `stack_arrays` + 循环边界外提，并修复 `scripts/smoke_stage1.py` 历史解析器盲区（`DX-115`），继续收敛耗时与 RSS 差距（`linked_list_churn` fast / `vp_tree_metric` / `graph_csr_algos` / `persistent_stack_share` / `interval_tree_stab` / `deque_window` / `segment_tree_lazy`）。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
