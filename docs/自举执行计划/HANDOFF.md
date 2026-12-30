# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-700.md](waves/wave-700.md)：完成 `KIT-5`（域 VI 6 大模块簇：`graph`、`persistent_map`、`persistent_set`、`persistent_vec`、`persistent_stack`、`history` + `src/index.zx`，累计 **37 类 / 482 `.zx`**），**7/7** 单测套件（14/14）全绿（43s），**37/37** 项四方基准 `failures=0`、`checksum_mismatches=0`（修正 `history/{commit,redo}.zx` 环形槽位覆写、`zig/kit5.zig` 悬空写入与 `rust/kit5.rs` 借用顺序；登记 `DX-111`）。

## Next Queue

1. **`KIT-6`（[zx_kit_data_structures_plan.md](../../zx_kit_data_structures_plan.md)，独立编译器/`genz` 优化提交）**：基于 37 项四方基准隔离数据与 `tmp/kit-bench-lab/inspect/*.zig`，从第一性原理修复 `compiler`/`genz` 短板使耗时 **`<= 1.06x`** Blood/Zig、RSS **`<= 1.50x`** Blood（一并修复 `DX-111`，并在任何 `stage0` 重建前优先合入 `DX-106` 守住 `smoke_stage1 <= 12.0s`）。
2. **`KIT-7` / `GS-1..4` / `DX-97..101, DX-105..111` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
