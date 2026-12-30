# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-696.md](waves/wave-696.md)：完成 `KIT-1`（`packages/kit` 51 个纯 `.zx` 文件覆盖 `LinkedList<T>`/`Deque<T>`/`LruCache<K, V>`/4 叉索引 `MinHeap<T>`+`MaxHeap<T>`、端到端 `test-kit-pilot`、`zray`/`Blood`/`Zig`/`Rust` 四方基准实验室与 `--emit-zig`，并修复单态化后 `ownership` 自底向上全量刷新），`pilot_test` 2/2、`compiler test`、`test-kit-pilot`/`test-lg1`/`test-lg2`/`test-generators`/`test-state` 全绿；四方基准 0 校验和偏差（`lru_dual_bound` `1.03x` Blood / `0.87x` Zig，`heap_d4_update` `0.92x` Blood / `1.02x` Zig，登记 `DX-108`）。

## Next Queue

1. **`KIT-2`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，不含官网）**：`KIT-1` 已完成；下一步规划 `plan-697.md` 启动 `KIT-2`（域 I 其余 6 类容器 `CircularBuffer`/`LinkedHashMap`/`TopK`/`MultiMap`/`MultiSet`/`BiMap` + 域 III 5 类 `DisjointSet`/`SparseSet`/`SparseMap`/`BitVector`/`BloomFilter` + 单测与四方基准）。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
