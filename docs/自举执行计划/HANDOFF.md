# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w558-stage3/bin/zxc-bootstrap` (`13.80 MB`, `14,465,328 B`, `-Dgenerated-partitions=4` 默认; 纯 ZX `AstBuilder`/懒分配 `TypeCache` + `TypeBundle`/`LowerModuleSignatures`/`LowerNativeFunction`/`LowerTypeOnlyEntry`)
- **SHA-256**: `e8cfe9064d0650402fe313809ca0685f3621bf117c2c68abd567538e2ecd09c8`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-558.md](waves/wave-558.md)：建成纯 ZX `AstBuilder`（`state`/`commit`/`types`）与零预分配稀疏转稠密 `TypeCache`，完成 `PrinterSelection.slices`、`native_namespaces/emit` 并入 `AbiDefinitions`、`TypeBundle`、`LowerModuleSignatures`、`LowerNativeFunction`（退役 `.OpenNative`）与共享类型 `LowerTypeOnlyEntry` 全链路纯 RX/ZX 化并清理 `SH2-G` 死代码（`host.reexports`/`host.library`/`LibraryBuild`）；晋升 `stage1 == stage2 == stage3` 逐字节不动点 `w558-stage3`（`14,465,328 B` / `13.80 MB`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `10.98s / 11.07s / 11.18s`（均值 `11.08s`，峰值 RSS `428–429 MB`），全量 5,763 份生成 Zig 文件 100% 逐字节一致，`PROD_RXZX_ADD +6,571`、`unref_repo=0f/0e`。

## Next Queue

1. **工具链诊断收口（`DX-17` + `DX-18`，独立修复波，先建 `plan-559.md`）**：
    - 补齐 `verify_tier1.py` `ReleaseSafe` `zxc check` 回归与 4 处 Zig `@min` 显式 `: usize` 标注，清零 `extract_memo_deps.zx` 与 `input_effects.zx` 线性查重/4096 截断（`DX-17`）；修复 `genz/analysis/loop_copy/resolve_name.zx:42` `"field"` 回退与跨内联 `ownership-conflict` 真实字段名/源码位点透传，并评估 `Array.concat` 空切片零分配快路径（`DX-18`）。
2. **自举主线里程碑 A（`SH-0` + `SH-2` 彻底清零，先建计划，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，2–3 轨互斥并发）**：
    - 基于纯 ZX `AstState` + `TypeCache` + `LowerState` 将剩余 `LowerEntryDeclarations`、`LowerFunctionDeclarations`、`LowerFunctionBody`、`LowerParallel`、`LowerBuffered`、`ExecuteSimd`、`StateConversionEmit` 切离 `AstSink`/`Lowering`（全仓非 `std` `mutable_opaque == 0`，完结 `SH-0` `[x]`）并物理删除 `execution_host.zig`/`execution_hooks.zig`/`publication.zig`/`conversion.zig`/`frame.zig`/`body.zig`/`evaluate.zig`/`node/*.zig` 与 `uniqueness`（完结 `SH-2` `[x]`）。
3. **自举主线里程碑 B–D（`SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6`）与全栈终局**：
    - `compiler` 垂直阶段合流 → `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + 退场 `core/src/parallel.zig`（`FS-4` `[x]`）+ `cli` 收口 → `SH-6` 依赖闭包终审与三阶段不动点 → `FS-5` 构建自举与 `std/gateway` 纯 ZX → `CB-3` 双层原生后端；待 `GH_TOKEN` 可用后补跑 `GW-6`。
