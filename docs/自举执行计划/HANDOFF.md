# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w683-stage3/bin/zxc-bootstrap`（`15,984,544 B` / `15.24 MiB`, `-Dgenerated-partitions=0`, `SHA-256 d8460cdbea08b0f379a8162d2d48f1cc2ddeed46927a1b85b476b1ea2a273a76`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-683.md](waves/wave-683.md)：收口 `[x] DX-63`（链式 `T? ?? T? -> T?`）、`[x] DX-91`（`if`/`else if` 条件列表省略内层双括号并同步全仓 300+ 文件清零多行 `if ((`）与 `[x] DX-92`（`.rx` 属性复用 `lexical.tokens` 取代粗糙字节扫描），修复 `test/build/frontend.zig` `.strip` 对齐，`w683-stage2==w683-stage3` 与全套测试全过。

## Next Queue

1. **高优先级列式容器与在线扫描主线 `CM-1..4`（[zx_columnar_map_views_plan.md](../../zx_columnar_map_views_plan.md)，协同收口 `BT-30`）**：`CM-1`（`map_runtime` 单块 64B 对齐列式存储重构与 `growth`/`store/epoch`/`json_codec` 同步）→ `CM-2`（`.values`/`.keys` 零拷贝投影 + `.filter(pred).value.length` 无分支计数融合）→ `CM-3`（三阶段晋升 `stage0` + `BT-30` 隔离基准验收）→ `CM-4`（工具链双容器清理与仓内文档同步，不含官网）。
2. **`DX-86(2)` / `DX-93` / `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`**。
