# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w694-stage3/bin/zxc-bootstrap`（`16,526,320 B` / `15.76 MiB`, `-Dgenerated-partitions=0`, `SHA-256 e4cebc40d0c6891b0dbbcbc8b3e576eb223dba804a10bb1dee9230c36b05167e`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (XHigh)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-694.md](waves/wave-694.md)：完成 `LG-3`（泛型热路径防退化快扫、`genz` `TypeParam`/`TypeTemplate` 补齐、`check_subst` `Task` 实例化拒收、`validate_copy` 单遍仿射容器检查、跨 `.zxcir` 包去重与 `TaggedBox<Handle>` `emitModules` 边界测试），单分区 `ReleaseSmall` 三阶段冷自编译逐字节一致（`16,526,320 B`），3× 空载 `smoke_stage1.py` 全部 `PASS`（`11.83–11.86s`, `272–273MB`），晋升 `w694-stage3` 后 `compiler test` 与 9 组 `packages/test` 全绿。

## Next Queue

1. **`LG-4`（[zx_lightweight_generics_plan.md](../../zx_lightweight_generics_plan.md)，不含官网）**：`LG-1..3` 已完成且 `w694-stage3` 已晋升；下一步实施 `LG-4`（仓内 `SKILL.md`/`rules/代码规范.md`/`docs/zx_design_doc.md` 半页极简泛型规范同步、`doc_examples_drift_test.ts` 与勾选 `[x] AR-14`），随后解锁 `KIT-1..7`。
2. **`KIT-1..7` / `GS-1..4` / `DX-97..101` / `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*` → `CB-3`**。
