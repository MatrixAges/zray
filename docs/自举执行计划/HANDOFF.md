# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-714.md](waves/wave-714.md)：完成 `KIT-6L`（`Arena.rewindRetainingCapacity` 内联快速路径、宽记录多分支纯标量循环核与纯薄包装内联、`MutBind` / 零下标 `MutProject` 别名链与局部 `mut` 切片独占证明；37 类基准 `reserveExclusive` `143 -> 36`（`-74.8%`，相对 `353` 累计 `-89.8%`），`matrix_ikj_mul 1.06x Z`、`segment_tree_lazy 1.17x Z / 0.90x B`、`ordered_map_btree 1.11x B / 1.14x Z`、`rss_over_1.50x=0`；`smoke_stage1` `12.06s / 274MB / 15.84MB PASS`（`emit 7980ms`），**389/389** 核心测试与 **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`DX-122` + `KIT-6M` 收敛与剩余热点第一性原理攻坚（`plan-715.md`，严守 `AR-31` 与 `15w_norm_low` 守卫）**：在 `analysis/ir/lookup/ir_lookup.zx` 统一补齐 `mut_bind` 查找并消除 `mut_project_target.zx` 平行全表 `Scope` 扫描，拆解 6 个贴近 `360L` 上限文件，合并 `function_init.zx`/`entry_init.zx` 多遍扫描，并同步攻克剩余 `kit_4way` 热循环代码生成缺口。
2. **`KIT-7` → `GS-1..4` → `DX-97..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
