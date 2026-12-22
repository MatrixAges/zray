# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w562-stage3/bin/zxc-bootstrap` (`13.81 MB`, `14,482,112 B`, `-Dgenerated-partitions=4` 默认; 修复 `TypeMerge` `append_step.zx:71` `hash: 0` 去重失效 + `DX-21` 唯一性三大递归遍历显式迭代栈)
- **SHA-256**: `e5d605cd5937d83d8f82461dd3a6f0e07b1337eeecd89669740ed820743c0d13`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-562.md](waves/wave-562.md)：修复 `TypeMerge` 前向引用 `hash: 0` 去重失效缺陷与 `DX-21`（将 `visit_levels`/`visit_tracked`/`trace_demand` 改为紧凑显式迭代工作栈，525 条与 1,000 条顺序 `s.i += 1` 零爆栈通过）；晋升三阶段不动点 `w562-stage3`（`14,482,112 B` / `13.81 MB`），连续 3 次空闲隔离 `smoke_stage1.py` **`9.98s / 10.01s / 10.11s`**（均值 **`10.03s`**，峰值 RSS `433–438 MB`），`compiler`/`cli` 单测 + `test-arena` `ReleaseSafe` + `test-verification` + 24 组核心 `packages/test`（`Batch A` 7/8，既有 `test-rx-runtime` 两项归入 `DX-22(3)`）+ CLI 3/3 + `doc_examples_drift` 28/28 + Python 57/57 + `AUDIT=PASS` + `REPO_RULES=PASS` + `unref_repo=0f/0e`。

## Next Queue

1. **立即恢复 `stash@{0}` 冲刺自举主线里程碑 A（`SH-0` + `SH-2`，`plan-563.md`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行）**：
    - 基于已修复 `TypeMerge` 的新 `stage0`（`w562-stage3`）恢复已完成 Round 1–3C 的 `packages/genz/src/` 改动（不再手工倒排类型定义），修齐剩余 7 个 `.writer`/`.frame` 残留点并确认 8 个独立入口探针全绿；
    - 并发落地 Round 3D（纯 RX 迭代求值/函数体/模块驱动返回 `PureAstBundle` + 清理 `ast/rows/{write,write_values}.d.zx` 与 `evaluate/{transform,collections}.d.zx`）与 Round 4（`modules.zig`/`render.zig` 切 `PureAstBundle`、物理删除 27 个 Group C `.zig` + `execution_host*.zig` + 清理 `refs.zx`/`scan.zx`/`parser.zig`/`compiler.zig`/`root.zig`），完成 `SH-0` `[x]` 与 `SH-2` `[x]`。
2. **随后推进 `DX-22` 与自举主线里程碑 B–F（`SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6` + `FS-5` + `CB-3` + `GW-6`）**：
    - `DX-22`（`TypeMerge` `delta_index`/桶链早退 + 线性 `StateBlock` 压平 + `Batch A` 两处既有红灯修复至 8/8 全绿）→ `compiler` 垂直合流 → `core` 10 表与 39 `memory/*.d.zx` 清零 + `FS-4` → `SH-6` → `FS-5` → `CB-3`。
