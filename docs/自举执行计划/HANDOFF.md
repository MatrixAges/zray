# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w637-stage3/bin/zxc-bootstrap`（`16,986,192 B` / `16.20 MiB`, `SHA-256 4f3a976f7399ec5e0e38c0e071c442bbce15d091882f10c61f6f8efa7e49d223`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-637.md](waves/wave-637.md)：在 `w636-stage3` 上补齐 `comptime`/`blockScope`/`forLoop`/`path`/`invoke`/`structType` 等共用 `mut` 构造原语，端到端迁移 `arena_runtime/declarations/`（`7,835 -> 5,852L`）与 `mem_runtime/`（`11,776 -> 9,363L`）并删去 7 份线性 `.rx`（总净删 `4,069` 行、`PROD_ZIG: +0 -0`），三阶段字节级一致并实现体积再降 `-432,864 B`（`16.20 MiB`）与 `smoke_stage1` 提速至 `10.44–10.47s`，全 12 组测试全绿并晋升 `w637-stage3`。

## Next Queue

1. **`MVS-6c` / `AR-22` / `TK-4` 收官（Plan 638，通过 Codex `high`/`fast` 并发）**：
    - 迁移 `map_runtime/declarations/`（101 文件、约 13.6K 行）及 `growth/declarations/`（约 10.9K 行）至 `ast/emit/` + `runtime_ast/mut/`，核对剩余调用方后物理 `git rm` 过时的按值 `runtime_ast/*.zx` 与 `ast/context/*.zx` 死路径，补全单独隔离的 `MVS-6` 基准对比并评估勾选 `MVS-6` / `AR-22` / `TK-4`。
2. **`MVS-7`、`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - Lint 引导与 4 语种文档同步（`MVS-7`）、预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63` 保持待用户确认）。
