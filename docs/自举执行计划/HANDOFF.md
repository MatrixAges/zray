# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w690-stage3/bin/zxc-bootstrap`（`16,329,296 B` / `15.57 MiB`, `-Dgenerated-partitions=0`, `SHA-256 334895dcd30d17a14bf7d28645718d84374f4b10b7e5fdfba36dbf9b44468028`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-690.md](waves/wave-690.md)：统一自闭合 `<Provider ... />` 块尾与 `<Else>` 前 LIFO `ProviderExit` 清理，修复 `genz` 未使用 `owned ref` 移交跳过导致的 `__zx_ref_live_*` 未变编译报错，完成单分区 `ReleaseSmall` 三阶段冷自编译一致晋升（`16,329,296 B`，`3x smoke_stage1` `11.58s–11.65s / 265–266MB`，`test-state-runtime 37/37`、`test-state 149/149` 全绿），收口 `[x] SR-3`。

## Next Queue

1. **`SR-4`（[zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md)，不含官网）**：2 轨并发落地 `redundant-manual-ref-dispose-try` 语义 lint 与仓内规范文档同步（含容器式与自闭合 `<Provider ref ... />` 用法）。
2. **`LG-1..4` / `KIT-1..5` / `DX-97..100` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
