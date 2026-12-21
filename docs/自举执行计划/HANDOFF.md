# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w550-stage3/bin/zxc-bootstrap` (`13.26 MB`, `13,902,448 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `0af34836305f76830aec3d48178f8f782eda263e527012daa2c5bae335ab9264`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-550.md](waves/wave-550.md)：完成 `DX-13` 与 `DX-14`（核心 `isUnary`/`validAlignLabel`/`isAlignedSliceMutation`/`mutatesFirstArg` 集中特征表、`AlignedSlice.copyFrom` 重叠安全、`access_path.zx` 抽离、全仓 12 处 `empty_*.push(` 清零、`inline_range` 去重与类型图 DFS 收敛），同步依健康诊断（`2026-12-21 03:00`）合入 `DX-15` 与 `SH2-B` `parallel_map.zig` 条目；晋升三阶段逐字节不动点 `w550-stage3`（`13.26 MB`，首跑隔离冒烟 `11.97s / 428 MB`），14 组测试 + 编译器单测 + 文档漂移 (`28/28`) 全绿、`unref_repo=0f/0e`、`AUDIT=PASS`。

## Next Queue

1. **`DX-15`（安全漏洞修复 + `smoke_stage1.py` 热点剖析压回 `<= 11.4s` 稳态，`--diagnosis-gate`）**：集中谓词修复 `has_effect.zx` 漏检 `AtomicInit`/`PageRegion*`/`Task*` 与 `purity.zx` 超限静默放行及 `O(n²)` `empty_seen`；消除 `ahead.zig` 重复 `scanDeclareCapabilities` 与 `parseAnalysisModule` 重解析改用 `SimdMap` 去重；剖析 `smoke_stage1.py` `infer`/`emit` 涨耗时根因并压回稳态 `<= 11.4s`（连续 3 次验证）；抽取高层结构化 AST 组合辅助瘦身 `parallel_map_runtime/` 与 `arena_runtime/`。
2. **自举主线（`SH-Phase 0`–`SH-Phase 6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行）**：`SH-0`（`genz` 越界清零）→ `SH-1`（`dsl`/`syntax_adapter` 收口）→ `SH-2`（`genz` 代码生成器与唯一性全面自举，含 `system_op.zig` 693L 与 `parallel_map.zig` 389L）→ `SH-3`/`SH-4`/`SH-5`（`compiler` + `core` + `cli` 全自举，同步退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
3. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `GW-6` CI 补跑 → `CB-3`（双层原生后端 `< 10s`）+ `CB-cold-copy`。
