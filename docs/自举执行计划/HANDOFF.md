# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w731-stage3/bin/zxc-bootstrap`（`16,985,984 B` / `16.20 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 9fbc5db581d368aff9f7758b45a1a35ff127b60f141034472ab35aa3a3fd8c40`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-731.md](waves/wave-731.md)：收口 **`[x] DX-97`**、**`[x] DX-100`** 与 **`[x] DX-128`** 并晋升三阶段逐字节一致 `w731-stage3`（`PROD_ZIG = +240/-240 NET=+0`，`bin = 16.20 MiB` `+0 B`，`smoke_stage1` `12.21s / 293 MB PASS`）：在 `genz` `PrinterSelection`/`Rendered` 与 `RenderCache` 落地 `"rendered-v3"` 结构化收集引用模块名并清零后端 `@import` 文本扫描，恢复 RX 精确 `callInputTree` 校验并以结构化 `effect_fn_ids` 与统一 `checkZxEntry` 收敛 `scoped ref` 检查，同时打通 `*.state.zx` 对预编译 `.zxcir` 的导出类型解析（7 清单 `unref == 0`）。

## Next Queue

1. **`DX-139` + `DX-140` + `DX-141` `genz` 原地 `mut` BFS 清零、`Set<u8[]>`/`Map<u8[], V>` `UmbraStr` 视图修复与无符号窄化证明增强批次（`plan-732.md`）**：并行将最后两处 `children({ deep: true })` BFS（`state/duplicates.zx`、`types/closure/walk.zx`）升级为零分配 `childSlice`/`isUnary` 原地 `mut` BFS（`DX-139`）、补齐 `u8[]` 键在 `Map`/`Set` `.keys`/`.values` 的三档 `UmbraStr` 降级（`DX-141`），以及合并 `unsigned_narrow_{bound,peel,push}.zx`、补强减法/三元夹紧/有界累加证明并清理 `std`/`kit` 可证窄化冗余（`DX-140`）。
2. **`DX-86(2), DX-84` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
