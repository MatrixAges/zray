# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w690-stage3/bin/zxc-bootstrap`（`16,329,296 B` / `15.57 MiB`, `-Dgenerated-partitions=0`, `SHA-256 334895dcd30d17a14bf7d28645718d84374f4b10b7e5fdfba36dbf9b44468028`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-692.md](waves/wave-692.md)：完成 `LG-1`（`Kind.TypeParam`/`Kind.TypeTemplate`、泛型类型与函数头解析、载荷泛型 `enum`、具名多参/零参默认导出、纯 ZX/混合 RX Barrel `Seq`/`Cursor` 再导出及 `zxc lint`/`format` 检查），`compiler test`、`test-lg1`（4/4）、`test-generators`（29/29）、`test-state`（149/149）、`test-zx-import-order`（141/141 CLI + lib + rt）、`test-semantic-lint`/`test-shortcut-lint`/`test-rx-inference` 与 `AUDIT=PASS`/`REPO_RULES=PASS` 全绿。

## Next Queue

1. **`LG-2..4`（[zx_lightweight_generics_plan.md](../../zx_lightweight_generics_plan.md)，不含官网）**：`LG-1` 已完成；下一步规划 `plan-693.md` 实施 `LG-2`（刚性模板预检、`.zxcir` 跨包模板序列化、双向类型合一 `unify` 与全局去重单态化），随后 `LG-3` 晋升新 `stage0`、`LG-4` 文档同步收口 `AR-14`。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
