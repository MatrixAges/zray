# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w736-stage3/bin/zxc-bootstrap`（`17,051,648 B` / `16.26 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 130fd2aed6dc52bd58ba396b58347aeeaecb04f189bb1ce102a462d7c67d21c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-737.md](waves/wave-737.md)：按 `01:03` 巡检建议收口 **`[x] DX-146`、`[x] DX-147`、`[x] DX-142`（折叠 `unsigned_narrow_{bound,peel,push}.zx` + 内部文档）与 `[x] DX-143`（`std/bitset` 可证窄化清理）**，完成 3× 空载 `smoke_stage1[release-small-mono]` 中位数验证（`12.55s` / `emit 8301ms` / `293 MB` / `bin=16.25 MiB` `PASS`，`unref = 0`）。

## Next Queue

1. **`SH-2.2` / `AR-1..3` / `AR-8` / `DX-86(2)` → `BT-*` → `FS-*` → `CB-3`（对照 [todos_self_hosted.md](../../todos_self_hosted.md) 按依赖与优先级推进）**。
