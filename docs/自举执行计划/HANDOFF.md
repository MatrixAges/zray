# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w671-stage3/bin/zxc-bootstrap`（`15,229,376 B` / `14.52 MiB`, `-Dgenerated-partitions=0`, `SHA-256 bcde6544e8f9da07701ca8ffa3733e8a3714f54cc3fef4bb3d5c15e09049f570`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-674.md](waves/wave-674.md)：完成 `[x] JU-1`（`std:json` 编译期单遍零拷贝强类型 `decode`/`tryDecode`/`encode`/`encodePretty`：无 `<T>` 双向目标类型推导与闭包校验、`std:json` SWAR/SIMD + depth-128 `skipValueAt`、`genz` 结构化 AST 声明序 XOR-OR 前缀/`switch (klen)` 长度跳表/`<=64` 拆箱位图 + `JsonTypeGroup`、`convertJsonState` 精确 ABI 桥接；`test-standard-json=40/40 PASS`、`test-ownership-contracts=PASS`、`packages/compiler=PASS` 与 `STAGE1_SMOKE=PASS` `15.04MB 10.86s 262MB`）。

## Next Queue

1. **`plan-675`**：实施 `[ ] JU-3`（单分区 `ReleaseSmall` 三阶段自编译 `stage1 == stage2 == stage3` 不动点与新 `stage0` 晋升、模板栈逃逸/`UmbraStr` `ZXC_RT_SCRUB=1` 单测、空闲隔离 GH Archive / `BT-14` 全组 `<= 1.06x` 验收并勾选 `[x] BT-14`）。
2. **后续队列**：`[ ] JU-4` → `[ ] DX-89` → `[ ] DX-86` / `[ ] DX-87` / `[ ] DX-84` 余项 / `BT-13..20` / `BT-25..29` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
