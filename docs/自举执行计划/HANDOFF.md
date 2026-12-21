# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w561-stage3/bin/zxc-bootstrap` (`13.81 MB`, `14,482,064 B`, `-Dgenerated-partitions=4` 默认; `DX-20`: 空数组推导预扫描器收敛去截断 + `in.box.value` 修复 + `Array.filled` 统一 + `CapacityKind` 单一事实源枚举)
- **SHA-256**: `d7309b40acebdd69037d9ac5b86b0e7cb2ab0c3d8736e8c52148d705d3a0a726`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器（降低开发者写高性能代码的心智负担）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-561.md](waves/wave-561.md)：完成 `DX-20`——收敛 `compiler` 空数组推导预扫描器（11→7 文件、净删 107 行 `.zx`、复用 `types/named.zx`、清零全部 `512/32/4/16` 静默截断并修 `s.out = in.box.value`），统一 `infer_initial`/`field_only` 改用 `Array.filled` 并升级 `CapacityKind` 单一事实源枚举（消除 `evaluate.zig` 魔数 `2`）；晋升三阶段不动点 `w561-stage3`（`14,482,064 B` / `13.81 MB`），连续 3 次空闲隔离 `smoke_stage1.py` **`11.00s / 10.99s / 10.95s`**（均值 **`10.98s`**，峰值 RSS `432–436 MB`），19 组 `packages/test`（含 `test-library-link`）+ `compiler`/`cli` 单测 + `TIER1_VERIFY=PASS` + `AUDIT=PASS` + `REPO_RULES=PASS` + `unref_repo=0f/0e`。

## Next Queue

1. **自举主线里程碑 A（`SH-0` + `SH-2` 彻底清零，先建 `plan-562.md`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，3 轨互斥并发）**：
    - Wave A1（`plan-562.md`）：3 路并行推进——（A）`AstState` 投影读与 `state/conversion` / `SharedState.iteration` 纯 ZX 化并删 `iteration_value/root.zig`、`state_value/analysis.zig`、`value_call/analysis.zig`；（B）`node/import_payloads.zig`、`zx/{auxiliary,members,names,references}.zig`、`gateway/root.zig` 与 `module/workflow/execute` 剩余声明发射迁纯 ZX；（C）`zx/uniqueness/{slots,function,memo/table,memo,trace,summaries,program/bodies}.zig` 1,117L 迁纯 RX/ZX（严守 `analysis/uniqueness/atomic/` 保护区）。
    - Wave A2：一次性翻转 `LowerParallel`/`LowerBuffered`/`LowerFunctionBody`/`ExecuteSimd`/`StateConversionEmit`/`LowerEntryDeclarations`/`LowerFunctionDeclarations` 切离 `AstSink`/`Lowering`（全仓非 `std` `mutable_opaque == 0`，完结 `SH-0` `[x]`）并物理删除 `execution_host.zig`/`execution_hooks.zig`/`publication.zig`/`conversion.zig`/`frame.zig`/`body.zig`/`evaluate.zig`/`node/*.zig`（完结 `SH-2` `[x]`）。
2. **自举主线里程碑 B–D（`SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6`）与全栈终局**：
    - `compiler` 垂直阶段合流 → `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + 退场 `core/src/parallel.zig`（`FS-4` `[x]`）+ `cli` 收口 → `SH-6` 依赖闭包终审与三阶段不动点 → `FS-5` 构建自举与 `std/gateway` 纯 ZX → `CB-3` 双层原生后端；待 `GH_TOKEN` 可用后补跑 `GW-6`。
