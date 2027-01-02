# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w731-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 9fbc5db581d368aff9f7758b45a1a35ff127b60f141034472ab35aa3a3fd8c40`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-732.md](waves/wave-732.md)：收口 **`[x] DX-139`**、**`[x] DX-140`** 与 **`[x] DX-141`**（`PROD_ZIG = +0/-0 NET=+0`，`TEST_ZIG = +308/-0`，`bin = 16.20 MiB` `+0 B`，`smoke_stage1` `12.38s / 293 MB PASS`）：在 `genz` 清零最后两处 `children({ ..., deep: true })` BFS 并抽取共享 `bfsEnqueue`；补齐前端无符号窄化三元 `min`/夹紧与精确常量减法证明并清理 `std` 可证窄化冗余；打通 `Set<u8[]>.values` 与 `Map<u8[], V>.keys` 三档 `UmbraStr` 视图（含 `state_active`）并抽取共享 `isUmbraKey` 去重 `isStringList`。

## Next Queue

1. **`DX-86(2), DX-84` → `AR-1..3, AR-8, AR-24, AR-28`**（或先行评估 `SH-2.2` 自举主线与 `AR` 并发切口）。
2. **`BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
