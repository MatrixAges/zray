# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w552-stage3/bin/zxc-bootstrap` (`13.42 MB`, `14,067,920 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `22b4877bcc21695c455ab7e48073cb634d87625622f1a72caaf6f83ae400a2ee`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-552.md](waves/wave-552.md)：完成 `SH2-B`（`expressions/{system_op,parallel_map}.zig`）与 `SH2-E`（`c_abi_exports.zig`）3 个大型手写 Zig 发射器全迁纯 RX/ZX 并整文件物理 `git rm`（`PROD_ZIG -1,648L / 3f`，`prod_rxzx_add +3,565L / 32f`，`op_switch=+0`、`ptrCast=+0`、`unref_repo=0f/0e`）；晋升三阶段逐字节不动点 `w552-stage3`（`13.42 MB`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `11.28s / 11.27s / 11.24s`（均值 `11.26s`，峰值 RSS `416–418 MB`），14 组测试 + 编译器单测 + 文档漂移 (`28/28`) 全绿、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **自举主线（`SH-Phase 1`–`SH-Phase 6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，先计划再并行实施）**：
    - `SH-1` 收口（`SH1-C`: `packages/dsl` 解耦与退役 + `compiler/src/rx/syntax_adapter/root.zig` 308L + `rx/schema/gateway` 纯 ZX 吸收）+ `SH-2.1` 续迁（`genz/src/zx/expressions/{operand.zig,evaluate.zig Terms.term}`、`genz/src/zx/functions/{body,scope}.zig`、`genz/src/{render,node/blocks,node/import_payloads}.zig`）
    - `SH-2.2`/`SH-2.3`（`genz` `uniqueness`/核心/`frame`/`gateway`/`host`）→ `SH-0`（`genz` 最后 2 处 `mutable_opaque` 清零）→ `SH-3`/`SH-4`/`SH-5`（`compiler` + `core` + `cli` 全自举，同步退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
2. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `GW-6` CI 补跑 → `CB-3`（双层原生后端 `< 10s`）+ `CB-cold-copy`。
