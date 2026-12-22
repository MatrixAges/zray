# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w565-stage3/bin/zxc-bootstrap` (`13.81 MB`, `14,482,736 B`, `-Dgenerated-partitions=4` 默认; 落地 `genz` 零拷贝底座 `ZC-1..4` 与 `DX-25`——单字段/联合变体直接投影、嵌套只读大结构借用与循环零拷贝捕获、跨子调用传递 `callThread` 尾转发与原地分支更新、独占容器元素容量保留)
- **SHA-256**: `419b260e06d325196daaad4d6201904be06423a9080aa1a16e1f3b020d27f835`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，派发 `.zx`/`.rx` 任务首部要求先读并遵循根目录 `SKILL.md`，未显式 `/swarm` 不调 `swarm`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-565.md](waves/wave-565.md)：从第一性原理完成 `genz` 零拷贝底座 `ZC-1..4` 与 `DX-25`（单字段/联合变体直接投影免整表 `.fromSlice`、嵌套只读大结构 `*const` 借用与循环零拷贝别名、跨子调用传递 `callThread` 尾转发与原地分支直写、独占容器元素切片容量保留及死局部常量清零）；晋升冷态 `ReleaseSmall` 三阶段逐字节不动点 `w565-stage3`（`14,482,736 B` / `13.81 MB`），连续 3 次空闲隔离 `smoke_stage1.py` **`9.98s / 10.11s / 10.02s`**（均值 **`10.04s`**，`emit` 提速 `-6.3%`，峰值 RSS **`435–436 MB`**），`test-zc-zero-copy`（19/19）+ `test-m5-dx11` + `test-ownership-contracts` + `test-arena`（`ReleaseSafe`）+ `test-verification`（113/113）+ `compiler`/`cli` 单测 + `doc_examples_drift`（28/28）+ Python 33/33 + `AUDIT=PASS` + `REPO_RULES=PASS`。

## Next Queue

1. **弹出 `stash@{0}` 恢复 `SH-0` + `SH-2` + `DX-23(2)` 纯 RX 驱动迁移（`plan-564.md`，`--wave-gate`；仅弹 `stash@{0}` `wip-plan-564-genz-pure-drivers-paused-for-zc`，切勿碰 `stash@{1}` compiled-library 历史原型）**：
    - 在新 `w565-stage3` 零拷贝底座上清理此前为绕开编译器短板所做的业务侧临时扭曲写法（如还原清晰的模块化 `callThread` 驱动），验证三阶段逐字节不动点与空闲隔离 3 次 `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`），完成 `SH-0` `[x]`、`SH-2.1/2.2` `[x]` 与 `DX-23` `[x]` 并晋升新 `stage0`。
2. **随后按 P0 → P1 → P2 推进全部剩余 `[ ]` 任务直到 `docs/todos_self_hosted.md` 100% 清零**：
    - 独立编译器修复：`AR-1..31` / `DX-22..24`（`AR-17` `DX-22` 剩余项 → `AR-15` `DX-24` 特判清零 → `AR-1..3` 前端所有权诊断前移等）；
    - 自举迁移主线：`SH-2.3` → `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` + `CB-3`。
