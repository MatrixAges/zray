# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-712.md](waves/wave-712.md)：完成 `KIT-6J`（嵌套循环与内联后外层只读状态捕获元组零拷贝别名化、非空 `Scope`/循环捕获 `TupleField`/多槽位解构与 `Iteration` RHS 独占证明、真叶子零分配 `mut` 辅助函数 `inline fn`；`37/37` 四方隔离基准 `0` 失败/`rss_over_1.50x=0`，`persistent_map_hamt 1.00x Z`、`persistent_set_hamt 1.00x B`、`symspell_lookup 1.04x B` 新入线，`segment_tree_lazy 1.62x->1.47x Z`、`suffix_array_lcp 2.06x->1.77x Z`、`deque_window 1.53x->1.36x B`；`smoke_stage1` `11.95s / emit 7,923ms / 273MB PASS`，**387/387** 核心测试与 **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`DX-121` + `KIT-6K` 编译器收敛与剩余热点攻坚（`plan-713.md`，严守 `AR-31` 与 `15w_norm_low` 守卫）**：吸收 `DX-121`（统一 `analysis/ir/unwrap_scopes.zx` 与通用 `ir` 剥壳模块、将 `alias_tuple_*.zx` 改为单次按需索引消除重复全表扫、命名化 `entry/const.zx` `mut` 叶子内联阈值并修剪旧 `.zig-cache`），同时定位打通跨模块 `exclusiveMutParam` 残余防线与非逃逸 `stack` 小缓冲堆分配消除。
2. **`KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
