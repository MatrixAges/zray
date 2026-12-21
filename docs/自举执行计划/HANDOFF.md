# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w553-stage3/bin/zxc-bootstrap` (`13.51 MB`, `14,167,600 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `050bcbebe51f52f826c755c532f24df26dd74f3846c779f843db6596ede66493`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-553.md](waves/wave-553.md)：彻底退役 `packages/dsl/`（7 个生产 `.zig` 文件整包物理删除，完成整个 `SH-Phase 1`），将 `Gateway`/`Module` schema 树校验与 `rx/analysis`（`prepare`/`project`/`expression`/`mixed/{zx,ahead,listeners}`）残留核心业务逻辑吸收进纯 RX/ZX（`PROD_ZIG -874L / 7f`，`prod_rxzx_add +5,165L / 40f`，`op_switch=+0`、`ptrCast=+0`、`entries=+0`、`unref_repo=0f/0e`）；晋升三阶段逐字节不动点 `w553-stage3`（`13.51 MB`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `11.10s / 11.03s / 11.06s`（均值 `11.06s`，峰值 RSS `420–421 MB`），15 组测试 + 编译器单测 + 文档漂移 (`28/28`) 全绿、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **自举主线（`SH-0` + `SH-2`–`SH-6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，先计划再并行实施）**：
    - `SH-0` 第一步 + `SH-2`（清零 `convertStateValue`/`readAstAddressRows` 2 项跨分区原生钩子并物理删除 `zx/state_value/conversion.zig` 155L、收口非 worker `LowerTerm` 与 `functions/{body,scope}`、`uniqueness/program/{visits,driver}.zig` 纯逻辑迁纯 RX/ZX，以及 `rx/analysis/{flow,flow_compile,module_compile,store}.zig` 残留纯逻辑收口；紧随试点纯 ZX `AstStorage` + `TypeCache` 彻底清零最后 2 处 `mutable_opaque` `AstSink`/`Lowering` 与 `execution_host.zig` 完成 `SH-0` + `SH-2`）
    - `SH-3` / `SH-4` / `SH-5`（`compiler` 垂直阶段合流 + `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + `cli` 收口，同步退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
2. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `GW-6` CI 补跑 → `CB-3`（双层原生后端 `< 10s`）+ `CB-cold-copy`。
