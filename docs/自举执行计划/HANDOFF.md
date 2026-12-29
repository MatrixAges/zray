# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w685-stage3/bin/zxc-bootstrap`（`16,115,872 B` / `15.37 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e48f48e16bca6dca77741ed8ddbca1bfe9a8c3c854a2516013724f749a96326c`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-685.md](waves/wave-685.md)：收口 `[x] CM-2`、`[x] DX-94` 与 `CM-3a` 三阶段单分区 `ReleaseSmall` `stage0` 晋升（`w685-stage2 == w685-stage3`，3× 空载 `smoke_stage1` `11.25s–11.33s / 264–265MB`），打通 ZX/RX `.values`/`.keys` 零拷贝投影、`UmbraStr` 三档降级、`.filter(pred).value.{length,is_empty,is_not_empty}` 零分配无分支计数/短路融合、`keysOwnedSlice` OOM 零泄漏及 `columnar_map_views_test.zig` 全套矩阵。

## Next Queue

1. **列式容器收尾波 `CM-3b`（`BT-30`）+ `CM-4`（[zx_columnar_map_views_plan.md](../../zx_columnar_map_views_plan.md)）**：新增 `gh_archive_online_scan`（`137,019` 插入 / `32,508` 用户 / `3,599` 扫描）双语言同构基准并跑通空闲隔离 `run_bench.py --group BT-30 --assert-target` 收口 `[x] CM-3` & `[x] BT-30`，并发简化自举工具链双维护 `Map+List` 与同步仓内规范文档（不含官网）收口 `[x] CM-4` & `[x] CM-1..4`。
2. **外部资源 `owned ref` 零新语法局部自动回收与 RX 容器式 `<Provider ref>` 短命资源 `SR-1..4`（[zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md)）→ `DX-93` / `DX-86(2)` / `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`**。
