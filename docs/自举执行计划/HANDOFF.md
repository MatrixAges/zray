# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w690-stage3/bin/zxc-bootstrap`（`16,329,296 B` / `15.57 MiB`, `-Dgenerated-partitions=0`, `SHA-256 334895dcd30d17a14bf7d28645718d84374f4b10b7e5fdfba36dbf9b44468028`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-693.md](waves/wave-693.md)：完成 `LG-2` 与 `DX-104`（刚性模板预检、双向合一 `unify`、`.zxcir` 泛型模板保留、按 `(template_id, subst[])` 全局去重单态化与后序拓扑裁剪、实例化 `TaggedUnion` 去重、RX `<Call>` 泛型接入与所有权刷新，并修复 `checkFiltered` 诊断 UAF），`compiler test`（50s）、`test-lg1`/`test-lg2`（6/6）/`test-generators`/`test-zx-import-order`/`test-semantic-lint`/`test-shortcut-lint`/`test-state`（149/149）/`test-rx-inference`/`test-library-codec`（1m43s）、`format:zray:check` 与 `AUDIT=PASS`/`REPO_RULES=PASS` 全绿。

## Next Queue

1. **`LG-3..4`（[zx_lightweight_generics_plan.md](../../zx_lightweight_generics_plan.md)，不含官网）**：`LG-1` 与 `LG-2` 已完成；下一步规划 `plan-694.md` 实施 `LG-3`（单分区 `ReleaseSmall` 三阶段不动点、3× 空载 `smoke_stage1.py <= 12.0s` 与新 `stage0` 晋升），随后 `LG-4` 文档同步收口 `AR-14`。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
