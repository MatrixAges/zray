# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w685-stage3/bin/zxc-bootstrap`（`16,115,872 B` / `15.37 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e48f48e16bca6dca77741ed8ddbca1bfe9a8c3c854a2516013724f749a96326c`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-689.md](waves/wave-689.md)：端到端打通 `createRef` 0B 作用域插槽/带参 `init` 与 RX `<Provider ref="...">` 单态化证据传递、`$ctx` 所有权接管、`ProviderExit` LIFO 销毁及静态安全拦截（`smoke_stage1` `11.58s / 278MB`、`test-state 147/147`、`test-state-runtime 35/35`、`test-rx-inference 128/128` 全绿），收口 `[x] SR-2`。

## Next Queue

1. **`SR-3 -> SR-4`（[zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md)，不含官网）**：先推进 `SR-3`（清缓存单分区 `ReleaseSmall` 三阶段不动点晋升新 `stage0` + 3× 空载 `smoke_stage1.py` + 全链路端到端验收），随后 `SR-4` 语义 lint 与仓内文档同步。
2. **`DX-97..100` / `DX-96` / `DX-93` / `DX-86(2)` / `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
