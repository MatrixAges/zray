# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-702.md](waves/wave-702.md)：完成 `KIT-6B`（`Kind.Tuple` `.cap` 保留、放置/打印/泛型热路径加速、单遍 `@import("` 扫描、`DX-113` 收敛、`smoke_stage1.py` 代码量归一化 `wall_curve` + 严格 `rss_curve`；**7/7** kit 套件 **14/14**、**5/5** 编译器/genz 套件、`smoke_stage1=11.92s/273MB/15.81MB PASS`、**40/40** 规则单测与 **37/37** 基准全绿；`suffix_array_lcp 2.31→1.53×` Blood、`linked_list_churn safe=0.963ms`；登记 `DX-114`）。

## Next Queue

1. **`DX-114` + 三阶段 `stage0` 晋升 + `KIT-6C`（`plan-703.md`）**：补齐按函数参数维度的只读大结构体/元组 `*const` 借用并移除 3 处重复 `isStorageFree`（统一复用 `placement_storage_free.zx`），晋升三阶段 `stage0` 并合入归档的 `cow_prelude` 与 `stack_arrays` + 循环边界外提，继续收敛剩余耗时与 RSS 差距（`vp_tree_metric`/`graph_csr_algos`/`persistent_stack_share`/`interval_tree_stab`/`deque_window`/`segment_tree_lazy`/`linked_list_churn` fast）。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
