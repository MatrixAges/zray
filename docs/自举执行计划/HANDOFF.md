# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-707.md](waves/wave-707.md)：完成 `KIT-6F` + `DX-116..117`（合并只读/透传 `mut` BFS 与 `iteration/hoist` 平行辅助，落地 3 位 `taint_agg_buf` + 多点绑定 `ExtraBind[]` + `zx.Arena.initExec`/小阶旧块驱逐/`>=64KiB` 1.5× 扩容 + 2 条单测；`15.70 MiB`、`smoke_stage1=11.86s/273MB PASS` `norm_vs_w706: -0.2%`、**43/43** 规则单测、**81/81** `test-cz1`、**7/7** kit 单测与 **37/37** 基准全绿；`symspell_lookup` `1.00× B` RSS `5.41 MiB` `1.39× B`、`persistent_vec_trie` RSS `5.66 MiB` `1.47× B`，**37/37 项 >1.50× RSS 离群项清零 `0/37`**）。

## Next Queue

1. **`KIT-6G`（`plan-708.md`）**：第一性原理攻克剩余 `> 1.06×` 延迟项（非逃逸列表字面量 `[e0..ek]` 栈上零分配切片、`mut` 切片循环指针缓存与 `noalias` 解锁 `matrix_ikj_mul` 2× SIMD、小高频 `mut`/纯辅助内联与非 `mut` 独占参数容量保真消除 `pageRank`/`persistent_stack`/`segment_tree`/`interval_tree` 冗余开销）。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
