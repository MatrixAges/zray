# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w671-stage3/bin/zxc-bootstrap`（`15,229,376 B` / `14.52 MiB`, `-Dgenerated-partitions=0`, `SHA-256 bcde6544e8f9da07701ca8ffa3733e8a3714f54cc3fef4bb3d5c15e09049f570`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，禁 `worktree` 与 worker 内 `zig build`）；先做计划再执行、`AR-31` 编译器与基准分提交、全仓 ≥94%（≤6% 误差）隔离对齐；跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-673.md](waves/wave-673.md)：完成 `[x] JU-2`（通用模板裁剪、128 位 SWAR `formatInt`/`formatU64`、不外逃 `[<=128]u8` 序言栈缓冲、`str_join` 迭代 scratch 与 `Map`/`Set` 16B `UmbraStr` 键槽位 + `<State>` `<= 12B` 零拷贝晋升：`BT-14` `7/7` 全过，`u64_to_str 0.64x`、`str_push 1.00x`、`str_join 0.96x`、`map_str_insert 0.56x / 0.47x RSS`；`test-ju2`、`test-loop-string-copy`、`test-ownership-contracts`、`test-standard-resources` 与 `STAGE1_SMOKE=PASS` 全过）。

## Next Queue

1. **`plan-674`**：实施 `[ ] JU-1`（`std:json` 编译期单遍零拷贝强类型 `decode`/`tryDecode`/`encode`/`encodePretty`，3 轨严格互斥并发：A 类型推导、B `std:json` SWAR 原语、C `genz` `json_codec` AST 生成）。
2. **后续队列**：`[ ] JU-3`（3-stage `stage0` 晋升 + `BT-14` 收口）→ `[ ] JU-4` → `[ ] DX-86` / `[ ] DX-87` / `[ ] DX-84` 余项 / `BT-13..20` / `BT-25..29` / `SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
