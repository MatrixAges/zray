# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w642-stage3/bin/zxc-bootstrap`（`14,818,944 B` / `14.13 MiB`, `SHA-256 5c0ee149af0755fd9332fed969621585bdc040b615d404fe9434fce71f9b2f44`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；迭代期一律先用 `stage1` 验核心门禁（禁跳过 `test-fs2b`）再跑 1 次 `stage2 -> stage3`。

## Latest Completed Wave

- [wave-642.md](waves/wave-642.md)：将 `parallelMap` 运行时升级为惰性常驻 futex 线程池（`ParallelPool` + 嵌套回退）与每线程无锁 `65,472 B` `WorkerSlab`（严守 16 KiB/64B 跨页释放不变式），修复 `exit.zx` 兄妹/嵌套 `__zx_pm_work_N` 重名冲突并补齐 3 项 `BT-24` 回归单测（`PROD_ZIG: +0 -0`）；`tasks_par_packed` 反超 Blood 至 **`0.483ms`（`0.81x`）/ `9.38 MiB`（`0.62x`）**，`tasks_par_nested` 降 **96x** 至 `0.523ms`，`brc_10m` 4 变体全部 `sha_match=True`，三阶段一致（`14.13 MiB`）且全 12 组+双重 `SCRUB+GUARD` 全绿，晋升 `w642-stage3`。

## Next Queue

1. **`Plan 643`：`brc_10m`（`BT-25` + `BT-21`）过线并收口 `MVS-6` -> `MVS-7`**：
    - `std:fs` 只读零拷贝 `mmap` / ASCII 分隔符 `string.slice` 免检快路径 / `brc_10m.zx` `mut` 就地聚合与流式优化，验 `run_subsystems.py --assert-target` 全过后勾选 `MVS-6`、`BT-21`、`BT-24` 并推进 `MVS-7`（Lint 引导、`lineCol` 复用 `LineMap` 与 4 语种文档）。
2. **`BS-1b` `RtShard`/`GlueShard`、`BS-3..6`、`RSS-2a..2d` 与 `BT-12..13`**：
    - 预编译 `RtShard`/`GlueShard` 去抖动、无 SMT 边界证明核（`BT-12`）、64×64 稀疏森林 LRU（`BT-13`）及拓扑流式编译流水线。
3. **架构 `AR-1..31` 与终局自举 `SH-2.2..FS-5`**（`DX-63`/`DX-68(2)` 保持待用户确认）。
