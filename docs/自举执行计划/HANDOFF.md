# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w563-stage3/bin/zxc-bootstrap` (`13.81 MB`, `14,482,304 B`, `-Dgenerated-partitions=4` 默认; 补齐 `Kind.TaggedUnion` 唯一性槽位布局与 `UnionValue`/`UnionMatch` 精度、`AR-4` 互斥分支 witness 过滤、`TypeMerge` 结构化联合与 `ObjDone`/`known/register` 修复)
- **SHA-256**: `ab1a6d50355ef49972ffaa0333ab651042b62c9250588f3e81778b356c9bafae`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则（原 `>= 3,000` 行新增门槛已移除）；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-563.md](waves/wave-563.md)：补齐 `Kind.TaggedUnion` 唯一性槽位布局与 `UnionValue`/`UnionMatch` 变体偏移/载荷精度（`slot_held.zx` `max_edges = 65536`）、落地 `AR-4`/`DX-23(1)` 互斥分支 witness 过滤、修复 `bisimulate_object`/`match_recursive_object` 结构化联合与 `eval_comp.rx` `ObjDone`/`ObjPart` 错报 `row: 0` 及 `known/register.zx` 可选解包；晋升三阶段逐字节不动点 `w563-stage3`（`14,482,304 B` / `13.81 MB`），连续 3 次空闲隔离 `smoke_stage1.py` **`10.36s / 10.31s / 10.36s`**（均值 **`10.34s`**，峰值 RSS `450 MB`），`compiler`/`cli` 单测 + `test-arena` `ReleaseSafe` + `test-verification`（113/113）+ 21 组核心 `packages/test`（含 `test-dx123` 13/13、`test-ownership-contracts` 152/152、`test-owned-input`、`test-tagged-union`、`test-library-link`、`test-rx-task-output` 32/32）+ `doc_examples_drift` 28/28 + Python 48/48 + `AUDIT=PASS` + `REPO_RULES=PASS` + `unref_repo=0f/0e`。

## Next Queue

1. **恢复暂存的 `SH-0` + `SH-2` + `DX-23(2)` 纯 RX 驱动迁移（`plan-564.md`，`--wave-gate`；弹出 `stash@{0}` `wip-plan-564-genz-pure-drivers`，切勿碰 `stash@{1}` compiled-library 历史原型）**：
    - 在新 `w563-stage3` 上验证 `facade/execution.rx` 探针零只读假冲突，收口 `DX-23(2)` 重复 `AstLog` 辅助，按 `behavior_health_diagnosis.md` 瘦身 2 个 >360L 文件（`expressions/driver/step.rx`、`handle_regular_result.zx`）并合并 `expressions/driver/modes/` 11 个微碎片文件；
    - 并发落地 Round 4（`modules.zig`/`render.zig` 等宿主切 `PureAstBundle`、物理删除 ~27 个 Group C `.zig` + 3 个 `execution_host*.zig` + 清理 `refs.zx`/`scan.zx`/`parser.zig`/`compiler.zig`/`root.zig`），完成 `SH-0` `[x]`、`SH-2.1/2.2` `[x]` 与 `DX-23` `[x]`。
2. **随后按 P0 → P1 → P2 交错推进 `AR-1..31` 与自举主线里程碑 B–F（`SH-2.3` / `SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6` + `FS-5` + `CB-3` + `GW-6`）**：
    - 独立编译器修复：`AR-17`（`DX-22` 剩余 `delta_index`/桶链早退 + 线性 `StateBlock` 压平 + `Batch A` 8/8 全绿）→ `AR-15`（`DX-24` 特判清零）→ `AR-1..3`（前端所有权诊断前移）；
    - 自举迁移：`SH-2.3` → `SH-3` → `SH-4` → `SH-5` + `FS-4` → `SH-6` → `FS-5` → `CB-3` + `GW-6`。
