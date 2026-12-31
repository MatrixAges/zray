# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w725-stage3/bin/zxc-bootstrap`（`16,953,136 B` / `16.17 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 d02fc784a50705bd1377dedcf6c1c635ce1fbcc2b5349558048da483b53c87ff`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-726.md](waves/wave-726.md)：收口 **`[x] DX-112`**、**`[x] DX-134`** 与 **`[x] DX-132`**（`PROD_ZIG = +0/-0`，源码净减 `-671` 行，`w726-stage1` `16,936,720 B` / `16.15 MiB` 较 `w725` 净缩减 `-16,416 B`）：将 `json_codec` `typeFnName`（26 处）绑定至无碰撞结构类型哈希名 `names[id]` 根除 `.zig-cache/cli-functions` 增量缓存错位，在 `genz` 融合 `arr.concat(Array.filled(delta, v)).value` 原地几何扩容与尾区 `@memset` 并清理 `push.zx`/`normalize_recursive.zx` 临时切片，将 `state_hooks/ast_lower/` 54 个文件全面升级为 `mut buf: AstBuf` / `mut pool: AtomPool` 原地构建（`smoke_stage1` `12.16s / 291 MB PASS`、`test-state` `150/150` + `test-cz1` + `test-standard-json` 全绿、7 清单 `unref == 0`）。

## Next Queue

1. **`DX-98` + `DX-101` + `DX-99` + `DX-105` 纯 RX/ZX 编译器与代码生成优化批次（`plan-727.md`）**：3 轨严格互斥并行修复 `FixedArray.toArray().slice(...)` 表示不一致与跨 `--cache-dir` 生成 `.d.zx` 路径导致的 `mod_<hash>` 漂移（`DX-98` + `DX-101`）、消除 `rx/analysis/context` `<Provider>` 扫描中的高频 `copy(...)`（`DX-99`）、以及收敛 `core/type_table` 共享子类型切片遍历辅助（`DX-105`）。
2. **`DX-97, DX-100, DX-102..103, DX-110, DX-126, DX-128` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
