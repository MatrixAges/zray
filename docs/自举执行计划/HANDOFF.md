# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-711.md](waves/wave-711.md)：完成 `DX-120`（`EmitState` 低频字段下沉按需单元素切片内联瘦身 `-1,088 B`、程序级共享 `caller_index` `O(1)` 复用、跨 `Index` 位点持久化的 `BodyMemo`/`MutDecision` 记忆化与统一 `SamePath`、`iter_lanes` 零分配预筛 + `O(1)` 纪元戳查重、`unwrap_scopes` 只读零分配快路径与 `hoist_bounds` 未证明访问前置短路、`smoke_stage1.py` 15 波按模块数归一化累积爬坡检查；`smoke_stage1` `emit` `8,944 -> 8,013ms` `-931ms`、`wall` `13.04 -> 12.06s` `-7.5%` 相对 `15w_norm_low` `+1.5%`、`276 -> 273MB` `PASS`，**46/46** 规则单测与 **387/387** 核心回归测试全绿，`PROD_ZIG=-5`）。

## Next Queue

1. **`KIT-6` 剩余延迟热点收敛（`plan-712.md`，严守 `AR-31` 与 `15w_norm_low` `emit` 曲线守卫）**：围绕 `vp_tree_metric`、`segment_tree_lazy`、`interval_tree_stab`、`persistent_stack_share`、`graph_csr_algos` 等剩余 `> 1.06x` 项从 `genz` 第一性原理继续收敛机器码质量，保持 `37/37` `rss_over_1.50x=0` 且 `EmitState` 零热结构膨胀。
2. **`KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
