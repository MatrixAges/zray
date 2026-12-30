# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-695.md](waves/wave-695.md)：完成 `LG-4`（在 `SKILL.md`、`rules/代码规范.md`、`docs/zx_design_doc.md` 同步极简泛型四铁律、具名 `0..N` 直接参数与 Barrel `Seq`/`Cursor` 再导出说明，扩展 `doc_examples_drift_test.ts` 并修正文档中带标签联合限定变体模式），`test-doc-examples`（7/7，107 文档示例，1m28s）全绿，正式收口 `[x] LG-1..4` 与 `[x] AR-14`（零触碰 `packages/website/`）。

## Next Queue

1. **`KIT-1..7`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，不含官网）**：`LG-1..4` 与 `AR-14` 已全部完成且 `w694-stage3` 已晋升；下一步规划 `plan-696.md` 启动 `KIT-1`（`packages/kit` 骨架、4 类核心泛型试点 `LinkedList<T>`/`Deque<T>`/`LruCache<K, V>`/`MinHeap<T>`+`MaxHeap<T>` 与四方同构基准实验室）。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
