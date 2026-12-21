# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w551-stage3/bin/zxc-bootstrap` (`13.40 MB`, `14,051,600 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `143aeb496e0a8f679be66e1375f6d06bca3bffced9264d66ec5da2bc5b9d94e1`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-551.md](waves/wave-551.md)：完成 `DX-15`（集中 `isEffectfulSystemOp` 修复 `parallelMap` 间接效应漏检与超限放行、消除 `ahead.zig` 手写词法扫描器与 `O(n²)` 去重、消除 ~9k 模块双重解析并并行化 `RegularCallsScan`/`entries`/`loop_copy` 与预计算 `callee_allocates`/`opaque_types`、新增 `idents`/`fields_of` 结构化 AST 辅助）；晋升三阶段逐字节不动点 `w551-stage3`（`13.40 MB`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `11.32s / 11.24s / 11.29s`（均值 `11.28s`，较 `w550` `-0.69s`，峰值 RSS `416–417 MB`），14 组测试 + 编译器单测 + 文档漂移 (`28/28`) 全绿、`op_switch=+0`、`unref_repo=0f/0e`、`AUDIT=PASS`。

## Next Queue

1. **自举主线（`SH-Phase 0`–`SH-Phase 6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，先计划再并行实施）**：`SH-0`（`genz` 越界清零）+ `SH-1`（`dsl` + `syntax_adapter` 收口）+ `SH-2.1`（`genz` `node`/`expressions/{evaluate,requests,system_op,parallel_map}`/`functions`/`state_value`）→ `SH-2.2`/`SH-2.3`（`genz` `uniqueness`/核心/`frame`/`gateway`/`host`）→ `SH-3`/`SH-4`/`SH-5`（`compiler` + `core` + `cli` 全自举，同步退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
2. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `GW-6` CI 补跑 → `CB-3`（双层原生后端 `< 10s`）+ `CB-cold-copy`。
