# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w731-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 9fbc5db581d368aff9f7758b45a1a35ff127b60f141034472ab35aa3a3fd8c40`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-733.md](waves/wave-733.md)：收口 **`[x] AR-10`**、**`[x] AR-18`**、**`[x] AR-24`** 与 **`[x] AR-28`**（`PROD_ZIG = +59/-0 NET=+59`，`TEST_ZIG = +180/-1 NET=+179`，`bin = 16.21 MiB` `+16.4 KiB`，`smoke_stage1` `12.38s / 293 MB PASS`，`unref = 0`）：收敛 `genz` 4 份克隆 `guard.zx` 并替换最后 6 处 `.kinds.map(` 常量填充为 `Array.filled`；在 `packages/lint` 落地有符号 `.try_u*.or_zero` 非负守卫告警（同步清改 `std/compress/deflate`）与跨文件规范化函数体重复警告（`> 20` 行）；在 `compiler` 格式化管线与 `lint/source` 接入纯 AST 等价快捷键自动重写并保证幂等。

## Next Queue

1. **`SH-2.2` / `AR-1..3` / `AR-8` / `DX-86(2), DX-84`（含已入队 `DX-142, DX-143`）**。
2. **`BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
