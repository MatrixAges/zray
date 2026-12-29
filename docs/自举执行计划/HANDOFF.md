# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w683-stage3/bin/zxc-bootstrap`（`15,984,544 B` / `15.24 MiB`, `-Dgenerated-partitions=0`, `SHA-256 d8460cdbea08b0f379a8162d2d48f1cc2ddeed46927a1b85b476b1ea2a273a76`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-684.md](waves/wave-684.md)：收口 `[x] CM-1`（`Map`/`Set` 单块 64B 对齐列式存储重构、按需 `hashes: u32` 免重算、全链路 `growth`/`store`/`json_codec`/`mut` 同步及 `UmbraStr.fromSlice` 4..12B 免 `@memcpy` 重叠字加载），空闲实测 7/7 `Map` 基准全超 Blood（`0.41x–0.90x`），`STAGE1_SMOKE=PASS` 与全套测试全过。

## Next Queue

1. **高优先级列式容器与在线扫描主线 `CM-2..4`（[zx_columnar_map_views_plan.md](../../zx_columnar_map_views_plan.md)，协同收口 `BT-30`）**：`CM-2`（ZX/RX `.values`/`.keys` 零拷贝投影 + `UmbraStr` 三档安全降级 + `.filter(pred).value.{length,is_empty,is_not_empty}` 无分支计数/短路融合）→ `CM-3`（三阶段晋升 `stage0` + `BT-30` `gh_archive_online_scan` 隔离基准验收）→ `CM-4`（工具链双容器清理与仓内文档同步，不含官网）。
2. **外部资源 `owned ref` 零新语法局部自动回收与 RX 容器式 `<Provider ref>` 短命资源 `SR-1..4`（[zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md)）→ `DX-86(2)` / `DX-93` / `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`**。
