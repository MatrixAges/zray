# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-719.md](waves/wave-719.md)：完成 `KIT-6Q` 并收口 `[x] KIT-6`（`recordResult` 支持 `Kind.Tuple` 与零分配 `MutProject` 循环内联、移除 `maximum_inline_helper_calls`、跨 `Scope` 与 `const` 绑定透传 `*const` 借用指针消除 `.*` 大结构体值拷贝、`Arena` `large_cache` 惰性初始化与未触碰 `deinit`/`first == null` `rewindRetainingCapacity` 零写快路径及 `32B` 窄元素容量下界；37 项基准 `segment_tree_lazy 13.554ms (-9.1%, 0.84x B)`、`trie_map_lookup 0.841ms (-13.4%, 1.02x B)`、`fuzzy_map_myers 4.221ms (-5.7%)`、`matrix_ikj_mul 1.00x Z`、`rss_over_1.50x=0`；`smoke_stage1` `12.08s / 274MB / 15.87MB (+0 B) PASS`，**93/93** `cz1` + **24/24x2** `bt17` + **36/36** `mut` + **166/166** `ownership` + **43/43** `bounds` + **7/7** `test-kit-*` 全绿）。

## Next Queue

1. **`KIT-7` `Tape` 随机属性差分对拍、时间旅行不变量与零泄漏验证及四方基准回执闭环（`plan-720.md`，2 轨并发）**：轨 A 落地 `packages/test/tests/kit/property/`（37 类结构随机增删 + `beginBatch`/`commitBatch` + `undo`/`redo`/`jumpTo` 还原与池零泄漏、图最短路/SCC 对拍，`SCRUB+GUARD` + `CountingAllocator` + `FailingAllocator` OOM 全绿）；轨 B 生成 `benchmarks/receipts/kit_4way_baseline.json`、校验全包 `format`/`lint`/`unref == 0` 并同步 `SKILL.md` 索引，勾选 `[x] KIT-7` 与父项 `KIT-1..7`。
2. **`GS-1..4` 存量 `.zx` 分批瘦身简化 → `DX-93, DX-96..103, DX-105, DX-107..110, DX-112` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
