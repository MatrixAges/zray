# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-710.md](waves/wave-710.md)：完成 `KIT-6I`（多层 `field_path: u32[]` 独占 `mut` 形参证明与 `control.destructure_*` 首项剥壳、`256` 项定长栈数组 + 不逃逸 `grow_seed_bit` 初始栈种子 `cap = 16` 预置、多捕获只读循环元组拆包；`15.78 MiB (+0 B)`、`smoke_stage1=13.04s/276MB PASS`、**44/44** 规则单测、**89/89** `test-cz1`、**166/166** `test-ownership-contracts`、**7/7** kit 单测与 **37/37** 基准全绿，`rss_over_1.50x=0 []`，`fuzzy_map_myers` `4.705 ms` `-10.7%`、`matrix_ikj_mul` `0.949 ms` `0.97× Z`、`fenwick_prefix` `2.490 ms` `1.01× Z`、`persistent_map_hamt` `1.351 ms` `1.05× Z`）。

## Next Queue

1. **`DX-120`（`plan-711.md`，最高优先纠偏）**：复用 `facts/collect_errors.rx` 已构建的程序级共享 `caller_index` 消除 `function_init.zx`/`entry_init.zx` 逐函数重建，为 `hoistableCow`/`buildSummary`/`collectMutatedSyms` 与 `exclusiveMutParam` 增加函数级记忆化并抽取共享 `samePath`，在 `iter_lanes/run.zx` 先筛候选再懒建 7 表索引并消除线性查重，在 `scripts/smoke_stage1.py` 补齐相对近期低点窗口的归一化累积爬坡检查与单测，把 `smoke_stage1` `emit` 压回 `~7.8–8.0s`。
2. **`KIT-6` 剩余热点 / `KIT-7` / `GS-1..4` / `DX-97..101, DX-105, DX-107..110, DX-112` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
