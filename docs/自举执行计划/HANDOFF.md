# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w725-stage3/bin/zxc-bootstrap`（`16,953,136 B` / `16.17 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 d02fc784a50705bd1377dedcf6c1c635ce1fbcc2b5349558048da483b53c87ff`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-725.md](waves/wave-725.md)：收口 **`[x] GS-4`（同步完成 `[x] GS-1..4`）**、**`[x] DX-133`**、**`[x] DX-131`** 与 **`[x] DX-125`** 并晋升三阶段 `stage0`（`w725-stage2 == w725-stage3` 逐字节一致 `16,953,136 B` / `16.17 MiB`）：在 `packages/lint/src/semantic/tuple_input/` 落地单文件无状态提取 + 单遍独占 `Set<string>` 汇总的零误报提示 `hint[tuple-input-unpack]`，在 `hashable_key.zx` 放行 `Kind.Optional` 并简化 `dedup_imports.zx` 为 `Interner<{ path: string, via?: u8[] }>`，在 `genz` 跨 `mut` 分支缓存失效持久化 `match` `subject_reference`（`smoke_stage1` `12.21s / 291 MB PASS`、全仓 `format --check` 全绿、7 清单 `unref == 0`）。

## Next Queue

1. **`DX-112` + `DX-134` + `DX-132` 编译器/代码生成优化批次（`plan-726.md`）**：3 轨严格互斥并行修复 `json_codec` / `cli-functions` 增量缓存类型 ID 偏移失配（`DX-112`）、融合 `genz` `arr.concat(Array.filled(delta, v)).value` 原地几何扩容与尾区填充并清理残留双临时切片拼接（`DX-134`）、以及将 `state_hooks/ast_lower/` 53 个文件升级为 `mut buf: AstBuf` 原地构建（`DX-132`）。
2. **`DX-97..103, DX-105, DX-110, DX-126, DX-128` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
