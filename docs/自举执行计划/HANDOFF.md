# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w559-stage3/bin/zxc-bootstrap` (`13.78 MB`, `14,448,736 B`, `-Dgenerated-partitions=4` 默认; `DX-17`/`DX-18`: `@min` `: usize` + 精准 `ownership-conflict` 字段路径/被调文件 + `allocate` `required == 0` 零分配快路径)
- **SHA-256**: `1220fce405e8dad9aa60df61cdd560a860fff723201e353933602bd5f43b97cb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器（降低开发者写高性能代码的心智负担）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-559.md](waves/wave-559.md)：完成 `DX-17`（`verify_tier1.py` `ReleaseSafe` `zxc` 构建与 `std:* >16 roots` `zxc check` 回归、4 处 `@min` `: usize` 标注、`extract_memo_deps` `Set<string>` 与 `input_effects` 位图去重）与 `DX-18`（`loop_copy` `Optional`/`TaggedUnion` 嵌套真实字段路径与跨调用被调文件透传、`allocate.zx` `required == 0` 零分配快路径及对应回归测试）；晋升三阶段不动点 `w559-stage3`（`14,448,736 B` / `13.78 MB`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `11.08s / 10.95s / 10.98s`（均值 `11.00s`，峰值 RSS `426–427 MB`），`AUDIT=PASS`、`REPO_RULES=PASS`、`unref_repo=0f/0e`。

## Next Queue

1. **编译器与 `genz` 降心智负担专项（`DX-19`，独立修复/增强波，先建 `plan-560.md`）**：
    - `compiler` 为 `loop` 初始对象字段与局部/条件分支补齐空数组 `[]` 双向类型推导（消除 `1,193` 处 `const empty_*: T[] = []` 样板）；清理 `genz/src/ast/builder/` 冗余手工 `.is_not_empty ? acc.concat(e).value : acc` 判空样板（验证性能等价）；在 `genz` 落地对象字面量字段级精准逃逸分析（`placement_observes.zx`）并评估/落地已知长度单调推进 `loop` 自动容量预留。
2. **自举主线里程碑 A（`SH-0` + `SH-2` 彻底清零，先建计划，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，2–3 轨互斥并发）**：
    - 基于纯 ZX `AstState` + `TypeCache` + `LowerState` 将剩余 `LowerEntryDeclarations`、`LowerFunctionDeclarations`、`LowerFunctionBody`、`LowerParallel`、`LowerBuffered`、`ExecuteSimd`、`StateConversionEmit` 切离 `AstSink`/`Lowering`（全仓非 `std` `mutable_opaque == 0`，完结 `SH-0` `[x]`）并物理删除 `execution_host.zig`/`execution_hooks.zig`/`publication.zig`/`conversion.zig`/`frame.zig`/`body.zig`/`evaluate.zig`/`node/*.zig` 与 `uniqueness`（完结 `SH-2` `[x]`）。
3. **自举主线里程碑 B–D（`SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6`）与全栈终局**：
    - `compiler` 垂直阶段合流 → `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + 退场 `core/src/parallel.zig`（`FS-4` `[x]`）+ `cli` 收口 → `SH-6` 依赖闭包终审与三阶段不动点 → `FS-5` 构建自举与 `std/gateway` 纯 ZX → `CB-3` 双层原生后端；待 `GH_TOKEN` 可用后补跑 `GW-6`。
