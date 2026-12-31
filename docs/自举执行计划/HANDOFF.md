# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w724-stage3/bin/zxc-bootstrap`（`16,936,720 B` / `16.15 MiB`, `ReleaseSmall`, `-Dgenerated-partitions=0`, `SHA-256 984cf1ae5a153dba6459b96f530937db8f2949fe37f7104938e0de3eeb70ec4d`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、自主拍板定案不标“待确认”、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-724.md](waves/wave-724.md)：收口 **`[x] GS-3`** 并晋升三阶段 `stage0`（`w724-stage2 == w724-stage3` 逐字节一致 `16,936,720 B` / `16.15 MiB`，较 `w723` 净缩减 `-65,664 B`）：在 `packages/core/src/interner/` 落地共享泛型 `Interner<T>`（`empty`/`intern`/`dedup`/`allUnique`），跨 `packages/{compiler,genz}` 物理删除 **6 个**手搓去重/置零/入队微文件、将 `46` 处从零初始化循环收敛为 `Array.filled`、简化 **478 个**无外部类型引用的 `0..3` 参叶拆包壳（源码净删 `~2,250` 行，`PROD_ZIG=0`），并补齐 `genz` 在 `state_active` 下对未选中聚合体与直接 `const` 指针别名的借用透传（`test-cz1` `93/93`、`smoke_stage1` `12.23s / 290 MB PASS`、7 清单 `unref == 0`）。

## Next Queue

1. **`GS-4`：`packages/lint/src/semantic/` 温和写法引导与 `GS-1..4` 整体收口（`plan-725.md`）**：为“未被任何外部模块类型导入且参数 `<= 3` 个的元组 `Input` + 首行拆包”模式补充零误报轻量提示与正反例单测，确认全仓 `zxc format --check`、`zxc lint`、`unref == 0` 全绿并勾选 `[x] GS-4` / `[x] GS-1..4`。
2. **`DX-131..132, DX-96..103, DX-105, DX-110, DX-112, DX-125..126, DX-128` → `AR-1..3, AR-8, AR-24, AR-28` → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
