# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-708.md](waves/wave-708.md)：完成 `KIT-6G` + `DX-118`（`mut T[]` 寄存器别名 + 归纳 `hoistable_cow`、栈上动态列表字面量 + 闭合 `Set<K>` 迭代区域收口、嵌套 `Scope`/多步状态切片 preheader 越界外提、`run_kit_bench.py` `RSS/B` 自动统计；`15.75 MiB`、`smoke_stage1=12.52s/274MB PASS`、**44/44** 规则单测、**84/84** `test-cz1`、**7/7** kit 单测与 **37/37** 基准全绿，**`rss_over_1.50x=0 []` 实测真正清零**，`inverted_index_gallop` `2.78 MiB` `1.20× B`、`graph_csr_algos` `0.225 ms`、`matrix_ikj_mul` `1.02× Z`）。

## Next Queue

1. **`DX-119` + `KIT-6H`（`plan-709.md`）**：统一复用 `types/reachability` `fail-closed` 类型图 BFS 与 `bounds/unwrap_scopes` 别名剥壳、为 `hoistable_cow_call` 建单次调用点索引回落 `emit` 耗时、澄清/消除 `hasInlineMultiply` 启发式，并继续从第一性原理收敛剩余 `lat_over_1.06x` 延迟项。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
