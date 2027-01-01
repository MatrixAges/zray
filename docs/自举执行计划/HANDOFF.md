# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w730-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 f617359b47d418b9b7a73db216730fba046a8cf0e0bdd89bdef01637dee37728`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-730.md](waves/wave-730.md)：收口 **`[x] DX-137`** 与 **`[x] DX-138`** 并晋升三阶段逐字节一致 `w730-stage3`（`PROD_ZIG = +0/-0`，`bin = 16.20 MiB` `+0 B`，`smoke_stage1` `12.23s / 292 MB PASS`）：在前端无符号窄化证明器补齐有界 `loop` 归纳变量上界传播（含捕获链剥壳、SSA 状态重绑定溯源与单调 `+1` fail-closed 校验），消除 `std:bitset` 7 个热循环文件全部 16 处 `integers.narrow*` 并合并 `unsigned_type_caps` 与 `kit/src/internal/chunk_at.zx`，同时将 `genz` `store_boxed.zx` 升级为零临时拼接原地 `mut` BFS（7 清单 `unref == 0`）。

## Next Queue

1. **`DX-97` + `DX-100` + `DX-128` 宿主结构化导入缓存、RX 调用校验恢复与预编译 `.zxcir` 状态别名收敛批次（`plan-731.md`）**：并行将 `genz` `Rendered`/`RenderCache` 升至 `rendered-v3` 结构化回传引用模块名并移除 `@import` 文本扫描（`DX-97`）、恢复 RX `callInputTree` `<Call in>` 校验并结构化收敛合成 effect 标记与 `scoped ref` 扫描（`DX-100`），以及补齐 `*.state.zx` 对 `.zxcir` `.compiled` 边的导出类型解析（`DX-128`）。
2. **`DX-86(2), DX-84` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
