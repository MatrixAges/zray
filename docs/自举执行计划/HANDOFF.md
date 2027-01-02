# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w731-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 9fbc5db581d368aff9f7758b45a1a35ff127b60f141034472ab35aa3a3fd8c40`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-735.md](waves/wave-735.md)：收口 **`[x] DX-144`**、**`[x] AR-25`**、**`[x] AR-26`** 并完成 `-Dgenerated-partitions=4` 评估（`PROD_ZIG: +23/-12 NET=+11`，`TEST_ZIG: +17/-0 NET=+17`，`bin = 16.25 MB`，`smoke_stage1[release-small-mono] = 12.72s / 294 MB PASS`，`unref = 0`，`micro-wrapper/fake-rx = 0`）：修复 `genz/render.zig` 与 `compiler/output.zig` 吞掉非 OOM 内部错误问题；清零全仓 13 份内部纯转发 `.zx` 与 24 份单 `<Call fn>` 假编排 RX（`rx_check.zx` 豁免 `<Call module="...">`）。

## Next Queue

1. **`DX-142`（多具名 `export function` + 冷启三阶段晋升 `stage0` + 顺带清理 `DX-143` `std/bitset` & `kit` 存量）**。
2. **`SH-2.2` / `AR-1..3` / `AR-8` / `DX-86(2)` → `BT-*` → `FS-*` → `CB-3`**。
