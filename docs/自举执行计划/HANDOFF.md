# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-716.md](waves/wave-716.md)：完成 `KIT-6N`（嵌套 `zx.Arena` `8..32 KiB` 大块复用且守住独立根 `BT-17` 立即释放契约、宽记录分支纯循环叶子 `224` 表达式内联、`CollectionKind.Pop` 堆来源透传直写；37 类基准 `zx.duplicate` `6 -> 3`、`reserveExclusive=32`、`rss_over_1.50x=0`，`suffix_array_lcp` 降至 `0.079ms`（`-64%`）、`persistent_stack_share` 降至 `0.138ms`（`-55%`）、`graph_csr_algos` 降至 `0.196ms`（`-50%`）、`persistent_vec_trie 0.429ms (1.11x B)`、`history_time_travel 0.411ms (1.24x B)`；`smoke_stage1` `12.06s / 274MB / 15.85MB (+0B) PASS`（`emit 7953ms`），**392/392** 核心测试与 **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`KIT-6O` 剩余延迟热点第一性原理代码生成攻坚（`plan-717.md`，严守 `AR-31` 与 `15w_norm_low` 守卫）**：消除原地循环跨 `state_members` 只读捕获元组冗余 `fromSlice` 与结构体建包、打通三分支 `metricDist` 内联，并深挖 `interval_tree_stab`、`linked_list_churn`、`ordered_set_rank`、`inverted_index_gallop` 生成 `.zig`。
2. **`KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
