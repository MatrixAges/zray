# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-721.md](waves/wave-721.md)：完成 **`[x] GS-1`** 外围包瘦身试点（在 `packages/cli/build/` 最小化挂载 `kit/{deque,lru}`，将 `build/lru/manifest.zx` 收编至 `kit/lru` `LruCache`、`package/workspace/collection/` 待办栈收编至 `kit/deque` `Deque<string>`、合并 `native_sources/collect/` 四数组队列与双入队模块，并将 3 处手写归并/`O(N^2)` 插入排序简化为内建 `.sort().value`；同步将 `pkgs` 20 个、`lint` 8 个、`cli` 75 个共 **103 个** `2..3` 参元组叶模块简化为具名直接参数函数；`packages/` 物理删除 **3 个**冗余文件、净减 **680 行**，7 清单 `unref == 0`，`smoke_stage1` **`12.05 s / 273 MB / 15.87 MB (+0 B) PASS`**，`cli` 全量单测与 10 组集成套件全绿）。

## Next Queue

1. **`GS-2` 标准库内部子模块与核心表辅助瘦身：`packages/{std,core}` 拆包壳清理、纯多态搬运合并与 `Seq<T>` Barrel 流式化（`plan-722.md`，2 轨严格互斥并发）**：轨 A（`--owns`: `packages/std/src/`）保持 `std:*` 对外公开签名与平台无关契约 100% 兼容，简化内部私有子模块元组/零参拆包壳并合并纯多态切片搬运辅助；轨 B（`--owns`: `packages/core/src/`）合并通用表/列表纯多态重复辅助并将适合的跨子目录单消费列表生产者升级为经 `index.zx` Barrel 导出的零分配 `Seq<T>`，验证单测、`CountingAllocator` 与 `BT-18` 基准零退化。
2. **`GS-3..4` → `DX-93, DX-96..103, DX-105, DX-107..110, DX-112, DX-124..126` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
