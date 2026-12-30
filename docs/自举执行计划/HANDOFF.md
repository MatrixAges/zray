# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-701.md](waves/wave-701.md)：完成 `KIT-6A`（通用化跨 arena 查询暂存分析、无符号 `BitAnd` 掩码边界证明、`mut` 写冷分支提示、`DX-106` 与 `DX-111` 修复；**7/7** kit 套件、**5/5** 编译器/genz 套件、`smoke_stage1=11.94s/273MB` 与 **37/37** 基准全绿；`interval_tree_stab` RSS `11.09→2.36MiB`、`inverted_index_gallop` `7.05→3.41MiB`、`bk_tree_hamming` `4.41→2.19MiB`、`vp_tree_metric` `3.56→2.28MiB`、`kd_tree_knn` `3.30→2.31MiB`；登记 `DX-112`）。

## Next Queue

1. **`KIT-6B`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，独立编译器/`genz` 优化提交）**：基于 post-`KIT-6A` 37 项隔离基准数据，攻坚剩余耗时 `> 1.06x` 与 RSS `> 1.50x` 项（循环外提 `cap==0` COW 检查与复合下标边界去重、`suffix_array_lcp` 保留 `Slice.cap`、`persistent_{vec,map,set}`/`history`/`skip_list_ordered` 局部临时分配走栈/scratch 缓冲），随后复测并视需要晋升三阶段 `stage0`。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
