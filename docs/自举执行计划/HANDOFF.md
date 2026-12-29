# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w685-stage3/bin/zxc-bootstrap`（`16,115,872 B` / `15.37 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e48f48e16bca6dca77741ed8ddbca1bfe9a8c3c854a2516013724f749a96326c`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-686.md](waves/wave-686.md)：收口 `[x] CM-4` 与 `[x] DX-95`，落地 `genz` 通用 4 路 `@Vector` `@select` SIMD 过滤计数归约与 `pureEvaluation` 集合状态对象解锁、共享 `walk_body.zx`/`peel_slice.zx` 去重、自举编译器 7 处双容器收敛及仓内规范文档与 `doc_examples_drift_test.ts`（`6/6`）闭环。

## Next Queue

1. **按 `AR-31` 独立提交 `plan-687`（`CM-3b` / `BT-30` 基准闭环）**：恢复 `skills/blood-as-teacher/` `gh_archive_online_scan` 双语言同构基准、锁定黄金校验和 `7598850805868259483` 并记录空载实测结果（`5.608 ms` vs Blood `8.699 ms` = `0.64x`，全组 8/8 `0.60x–0.81x`），收口 `[x] CM-3`、`[x] CM-1..4` 与 `[x] BT-30`。
2. **外部资源 `owned ref` 零新语法局部自动回收与 RX 容器式 `<Provider ref>` 短命资源 `SR-1..4`（[zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md)，不含官网）→ `DX-93` / `DX-86(2)` / `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`**。
