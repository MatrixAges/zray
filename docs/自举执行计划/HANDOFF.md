# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w728-stage3/bin/zxc-bootstrap`（`16,953,152 B` / `16.17 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 d8aa8c054459dbc31fdb0e54a158e4b198d02b9fde87ca37ad191a20887586b7`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-728.md](waves/wave-728.md)：收口 **`[x] DX-135`**、**`[x] DX-136`**、**`[x] DX-96`** 与 **`[x] DX-103`** 并晋升三阶段逐字节一致 `w728-stage3`（`PROD_ZIG = +0/-0`，`smoke_stage1` `12.14s / 291 MB PASS`，峰值 RSS 较 `w727` 回落 `-5 MB`）：在 `genz` 融合不逃逸只读 `FixedArray.toArray().slice(...)`/`.includes(...)` 零分配栈切片借用（零 `allocator.dupe`），彻底清零全仓剩余 4 份 `bufContains` 与 3 处重复类型图遍历，补齐 RX 类型推断报错冲突具体类型与缺失字段名，并将 `zxc lint` `call-site-type-args` 收口至 `"std:state"` 导入来源与遮蔽校验（`test-cz1 96/96`、`test-rx-inference 133/133`、`lg1_generics_lint_test 4/4` 全绿、7 清单 `unref == 0`）。

## Next Queue

1. **`DX-110` + `DX-126` + `DX-102` 编译器前端区间证明、`State` 结构体 `mut` 布局与测试 `.strip` 收敛批次（`plan-729.md`）**：3 轨严格互斥并发在前端 `coerce` 落地预算受控无符号位宽/掩码静态区间证明并清理 `.try_u32.or_zero`（`DX-110`）、修复 `createState<S>` 结构体类型与 `mut S` 下标原地写之间的 `typ_*`/`val_*` 布局冲突（`DX-126`）、以及将 `packages/test/build/` 剩余直调 `b.addTest` 目标统一收敛至 `consolidate.addTestRun`（`DX-102`）。
2. **`DX-97, DX-100, DX-128, DX-84, DX-86(2)` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
