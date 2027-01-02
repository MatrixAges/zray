# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w731-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 9fbc5db581d368aff9f7758b45a1a35ff127b60f141034472ab35aa3a3fd8c40`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-734.md](waves/wave-734.md)：收口 **`[x] AR-6`**、**`[x] DX-145`** 及 **`DX-143`** 证明器 / **`AR-25`/`AR-26`** lint 规则（`PROD_ZIG: +0/-0 NET=+0`，`TEST_ZIG: +327/-0 NET=+327`，`bin = 16.25 MB`，`smoke_stage1` `12.56s / 294 MB PASS`，`unref = 0`）：在 `genz` 接入 `AlignedSlice[]` 四规则不相交下标证明并隔离普通切片索引路径；在编译器前端落地分支不等式上界传递、可写失效与严格 fail-closed `child.zx` 清理；在 `lint`/`cli` 落地扩展纯转发与非阻断单 `<Call>` 假编排提示及 `std`/入口豁免。

## Next Queue

1. **`DX-144`（保真非 OOM 内部错误传播）+ `AR-25`/`AR-26` 仓内存量清理（13 转发 / 56 单 `<Call>` RX）+ 评估常规 `stage1` 切回 `-Dgenerated-partitions=4`**。
2. **`DX-142`（多具名 `export function` + 三阶段晋升顺带清理 `DX-143` `std/bitset`）+ `SH-2.2` / `AR-1..3` / `AR-8` / `DX-86(2)` → `BT-*` → `FS-*` → `CB-3`**。
