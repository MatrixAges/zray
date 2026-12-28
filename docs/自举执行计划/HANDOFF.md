# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w665-stage3/bin/zxc-bootstrap`（`15,114,448 B` / `14.41 MiB`, `-Dgenerated-partitions=0`, `SHA-256 290adf85e6713acdd1b511c94388af4984bfd5e8a1a566d587f4f63c6c3ca748`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-667.md](waves/wave-667.md)：完成 `[x] PW-2`（ZX 默认函数第二只读对象参数 `(in: Input, ctx: Context)` / `{ ... }: Context`、清理 `{ $store }` 死分支、`<Provider args={{ ... }}>` 编译期常量内联与动态 `$pctx` 槽及 `useEffect` pack 穿透、`genz` 本地适配、90 列格式化与 `TestTier` `bt9-providers-v3\0`）；`test-state=PASS`、`test-rx-formatting=74/74`、`test-standard-bt9-test-tier=4/4`、`smoke_stage1 7.53s/261MB`、`AUDIT=PASS`。

## Next Queue

1. **紧邻待办规划（`plan-668`：`[ ] PW-3`）**：
    - 清缓存执行三阶段自编译 `stage0 -> stage1 -> stage2 -> stage3` 验证 `stage2 == stage3` 逐字节不动点并晋升新 `stage0`，随后推进 `[ ] PW-4` 文档同步与示例防漂移验证（前置 `[x] PW-2`）。
2. **后续基准与自举队列**：
    - 收口 `[ ] BT-12` 余项与 `[ ] BT-22`、`[ ] DX-84` 余项，随后 `BT-13..20`/`BT-25..29`、`SH-2.2..SH-6`、`FS-4..5`、`BIR-*`、`GBIR-*`、`FD-*`、`SYS-*`、`AR-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
