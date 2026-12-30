# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w690-stage3/bin/zxc-bootstrap`（`16,329,296 B` / `15.57 MiB`, `-Dgenerated-partitions=0`, `SHA-256 334895dcd30d17a14bf7d28645718d84374f4b10b7e5fdfba36dbf9b44468028`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-691.md](waves/wave-691.md)：新增 `redundant-manual-ref-dispose-try` 语义提示（含 `OptionalValue` 解包与 `is_owned_ref_dispose.zx` 拆分）并同步 5 份仓内规范文档（未触碰 `packages/website/`），`test-semantic-lint`（`pitfalls_test 53/53`）、`test-doc-examples`（`6/6`）与 `test-shortcut-lint` 全绿，收口 `[x] SR-1..4`。

## Next Queue

1. **`LG-1..4`（[zx_lightweight_generics_plan.md](../../zx_lightweight_generics_plan.md)，不含官网）**：ZX 极简泛型（仅类型/函数定义头带 `<T>`、具名多参/零参默认导出、100% 双向自动推导、零 Trait/`where`）与 Barrel `Seq`/`Cursor` 再导出，先行规划 `plan-692.md`。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
