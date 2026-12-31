# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w703-stage3/bin/zxc-bootstrap`（`16,378,576 B` / `15.62 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 7a63970d07d62d32e65736e24f972f5accd7089488dfd4ed11b8ab3b9904d3c8`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-722.md](waves/wave-722.md)：完成 **`[x] GS-2`** 标准库内部子模块与核心表瘦身（在 `packages/std/src/` 简化 `107` 个 `0..3` 参/零参内部子模块、将 7 个 IDNA 表收敛为 `export const data: string` 并简化 `initScratch()`/`emptyStream()`；在 `packages/core/src/` 简化 5 个 `0..2` 参/零参模块、提炼 `KeyIndex<K>` 统一 `u32`/`u64` 键索引、将 9 处扩容循环收敛为 `Array.filled`，并落地 `type_table.iterNames` 与 `error_effects/bits.iterBitErrors` 两处跨目录 `Seq<string>` Barrel 零分配流式规约；跨 `163` 个 `.zx` 文件净减 **664 行**，7 清单 `unref == 0`，`smoke_stage1` **`12.09 s / 274 MB / 15.85 MB (-16,416 B) PASS`**，42 项 `BT-18` 与标准库/核心表全绿，登记 `DX-128..130`）。

## Next Queue

1. **`DX-130` + `DX-128` + `DX-129` + `DX-93` 编译器增量单态化与前端/格式化缺陷收口（`plan-723.md`，前置解锁 `GS-3` 在 `compiler`/`genz` 零内存膨胀使用泛型函数）**：按 `AR-31` 先消除 `main.pkg.yaml` 引入泛型函数时 `monomorphize/compact.zx` 整表深拷贝与二次全量校验的 `+985 MB` RSS 尖峰（`DX-130`），同步修复 `*.state.zx` 导入 `.zxcir` 类型（`DX-128`）、多分支 `yield` `Seq.reduce` 累加器串接（`DX-129`）与 `while ((` 条件列表折叠（`DX-93`）。
2. **`GS-3..4` → `DX-96..103, DX-105, DX-107..110, DX-112, DX-124..126` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
