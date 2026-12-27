# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w645-stage3/bin/zxc-bootstrap`（`14,884,608 B` / `14.20 MiB`, `SHA-256 622f0f998d7311c5e928d20351292e104f6910c1b5434d35bf9dbb3074371cc2`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=fast`（`gpt-6.3-astra` `high` + `fast` 档、`CODEX_CONCURRENT=6`，通过 `flash_lite` 轻量子代理 `codex-worker` 调度，严格互斥 `--owns` 且 worker 禁跑 `zig build`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则。

## Latest Completed Wave

- [wave-645.md](waves/wave-645.md)：消除 `val_aliases_abi` 普通结构体切片跨 `parallelMap`/循环边界的 `O(N)` 整片复制（`prune_state_elements.zx` + `select.rx`）、修复单字段非装箱标量包装 `mut` 成员投影（`mutation/place.zx`）并收口 `[x] DX-72`（编译期常量移位越界诊断 + 正反边界与 `folded.zx` 校准）；零新增 `.zig` 生产代码，三阶段逐字节一致（`14.20 MiB`），3× 闲置 `smoke_stage1.py`（`10.23–10.32s / 253–255MB`）与全套定向验证全绿，晋升 `w645-stage3`。

## Next Queue

1. **`Plan 646`：`brc_10m` 纯基准提交与 `BT-21` / `BT-24` 隔离达标收口（`AR-31`，零编译器改动）**:
    - 还原 7 份 `brc_10m` 基准源码至 `skills/blood-as-teacher/subsystems/zray_sub/`，在完全空闲状态下单独运行 `run_subsystems.py --assert-target`（`BT-21`、`BT-24`）与 `run_bench.py --group BT-21 --assert-target` 并收口 `[x] BT-21`、`[x] BT-24`。
2. **`MVS-6`、`MVS-7` 与后续 `BT-*`/`BS-*`/`RSS-*`**:
    - 推进 `BT-25`（`std:csv`/`std:json/ondemand`/`std:compress`）、`MVS-6`（剩余 BVR 基准与 `AstState` 组合子）、`MVS-7`（Lint 引导、`lineCol` 与文档）、`BT-12..23`、`BS-1b`、`RSS-2a..2d` 与 `AR-*`/`SH-*`。
3. **`DX-63` / `DX-68(2)`** 保持待用户确认。
