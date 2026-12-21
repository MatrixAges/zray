# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w560-stage3/bin/zxc-bootstrap` (`13.80 MB`, `14,465,568 B`, `-Dgenerated-partitions=4` 默认; `DX-19`: 空数组双向推导 + 283 处 `.concat` 判空清零 + 字段级逃逸分析 + `Scope` 别名/内联循环自动容量预留)
- **SHA-256**: `a6402ec7b236a8ea645fb99b62b839384f6d8f8b7f9eeec9de5724443298627d`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器（降低开发者写高性能代码的心智负担）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-560.md](waves/wave-560.md)：完成 `DX-19`——补齐 `compiler` 空数组 `[]` 双向推导（`loop` 初始对象、`cond ? [] : [...]`、`match`、`.bytes`），精炼 `genz` `collections/append`/`allocate` 零分配快路径并清除 `ast/builder/` 283 处冗余 `.concat` 判空，落地 `Object`/`Tuple` 字段级精准逃逸分析与 `Scope` 别名/内联循环自动容量预留；晋升三阶段不动点 `w560-stage3`（`14,465,568 B` / `13.80 MB`），连续 3 次空闲隔离 `smoke_stage1.py` **`10.97s / 10.91s / 10.94s`**（均值 **`10.94s`**，峰值 RSS `432–436 MB`），18 组 `packages/test` + `compiler`/`cli` 单测 + `TIER1_VERIFY=PASS` + `AUDIT=PASS` + `REPO_RULES=PASS` + `unref_repo=0f/0e`。

## Next Queue

1. **工具链收口（`DX-20`，独立修复/精简波，先建 `plan-561.md`）**：
    - 评估并在单函数分析 `TypeState` 内部引入无逃逸局部空容器占位类型收敛（替代/瘦身 `traversal/iteration/infer_initial.zx` + `infer/*.zx` 1,375L 独立预扫描器并消除 `steps < 512/32/4` 静默截断，同时利用 `w560-stage3` 新能力清掉残留 `const empty_*`）；统一 `infer_initial.zx`/`field_only.zx` 改为 `Array.filled`，并在 `evaluate.zig` 与 `iteration/fields/model.zx` 建立容量类型单一事实源常量/枚举映射。
2. **自举主线里程碑 A（`SH-0` + `SH-2` 彻底清零，先建计划，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，2–3 轨互斥并发）**：
    - 基于纯 ZX `AstState` + `TypeCache` + `LowerState` 将剩余 `LowerEntryDeclarations`、`LowerFunctionDeclarations`、`LowerFunctionBody`、`LowerParallel`、`LowerBuffered`、`ExecuteSimd`、`StateConversionEmit` 切离 `AstSink`/`Lowering`（全仓非 `std` `mutable_opaque == 0`，完结 `SH-0` `[x]`）并物理删除 `execution_host.zig`/`execution_hooks.zig`/`publication.zig`/`conversion.zig`/`frame.zig`/`body.zig`/`evaluate.zig`/`node/*.zig` 与 `uniqueness`（完结 `SH-2` `[x]`）。
3. **自举主线里程碑 B–D（`SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6`）与全栈终局**：
    - `compiler` 垂直阶段合流 → `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + 退场 `core/src/parallel.zig`（`FS-4` `[x]`）+ `cli` 收口 → `SH-6` 依赖闭包终审与三阶段不动点 → `FS-5` 构建自举与 `std/gateway` 纯 ZX → `CB-3` 双层原生后端；待 `GH_TOKEN` 可用后补跑 `GW-6`。
