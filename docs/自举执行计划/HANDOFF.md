# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-720.md](waves/wave-720.md)：完成 `KIT-7` 并收口 **`[x] KIT-1..7`**（新增 `packages/test/tests/kit/property/` 25 模块纯 ZX `Tape` 37 类结构随机属性差分对拍、时间旅行 `beginBatch`/`commitBatch`+`undo`/`redo`/`jumpTo` 节点池零泄漏、图论最短路/Tarjan SCC 差分对拍，以及 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` + `CountingAllocator` + `FailingAllocator` 逐分配点 OOM 零泄漏套件 **`3/3 PASS`**；固化 `benchmarks/receipts/kit_4way_baseline.json` 与 `benchmarks/README.md` **`8/8 PASS`**；确认 `packages/kit` 全包格式/语义 Lint 零告警并同步根 `SKILL.md` §2.10 全景索引；`8/8` `test-kit-*` 全绿）。

## Next Queue

1. **`GS-1` 外围小包先行试点：`packages/{pkgs,lint,cli}` 手搓容器收编与 `0..3` 参拆包壳瘦身（`plan-721.md`，3 轨严格互斥并发）**：轨 A 简化 `pkgs`/`lint` 无外部类型引用的 `0..3` 参元组/拆包壳与去重辅助；轨 B 收编 `cli` 工作队列、路径排序去重与构建缓存 LRU 至 `packages/kit` 并物理 `git rm` 被替代微文件；轨 C 简化 `cli` 其余无外部契约引用的 `0..3` 参拆包壳，验证全绿且体积/耗时不退化。
2. **`GS-2..4` → `DX-93, DX-96..103, DX-105, DX-107..110, DX-112, DX-124..125` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
