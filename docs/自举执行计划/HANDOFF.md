# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w557-stage3/bin/zxc-bootstrap` (`13.61 MB`, `14,266,576 B`, `-Dgenerated-partitions=4` 默认; 严格 `snake_case` + `DX-16` / `render.zig` 修复)
- **SHA-256**: `4ff72382d6a8bc2eff3eb3038622cd2f9e3a10e8f62c1999f75b1607925037b9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 防停摆与防 `script`/防孤儿护栏已全落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-557.md](waves/wave-557.md)：完成 `DX-16(3)(4)(5)`（`parallelMap` `shareable`/`has_effect` 线性位图去重与直接/间接 `AlignedSlice` 写入拦截 + 6 项 `M2-b(8)` 测试、`listener_plan` `Map`/`Set` 去重、`run_bounded.py` 拦截 `script` 与进程树递归防孤儿清理 + `test_run_bounded.py` 15/15），并顺带修复 `genz/src/zx/render.zig:57` `@min` `u4` 溢出崩溃与 `cli/rx/collection.zig` `collectListenerPaths` 无剪枝遍历 `.zig-cache/` 根治 `CB-cold-copy`（仓内 `zxc check` `26.92s -> 0.22s`，连续 3 轮 `copy_bytes.rx --no-cache` `28.66s -> 4.04s / 3.98s / 3.99s`、空缓存 `5.02s`）；晋升 `stage1 == stage2 == stage3` 逐字节不动点 `w557-stage3`（`14,266,576 B` / `-32 B`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `11.10s / 11.16s / 11.26s`（均值 `11.17s`，峰值 RSS `428 MB`）。`DX-16`、`CB-cold-copy` 与 `CB-1/2` 全清。

## Next Queue

1. **自举主线里程碑 A（`SH-0` + `SH-2` 彻底清零，先建 `plan-558.md`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，2–3 轨互斥并发）**：
    - 基于 `packages/genz/src/ast/builder/` 推进试点 B（`LowerModuleSignatures`）→ 消除 `convertStateValue` 删除 `zx/state_value/conversion.zig` → 将 `AstStorage`/`TypeCache`/`LowerState` 工作列表移入纯 ZX 彻底清零 `AstSink`/`Lowering`（全仓非 `std` `mutable_opaque == 0`，完结 `SH-0` `[x]`）并吸收删除 `execution_host.zig`/`publication.zig`/`node/*.zig`/`zx/*.zig` 与 `uniqueness`（完结 `SH-2` `[x]`）。
2. **自举主线里程碑 B–D（`SH-3` / `SH-4` / `SH-5` + `FS-4` + `SH-6`）**：
    - `compiler` 垂直阶段合流（`zx/{frontend,analysis,ir,modules}`, `rx/**`, `backends/zig/**`，严禁拆微小 `Plan*` SoA RPC 桥）→ `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + 退场 `packages/core/src/parallel.zig`（完结 `FS-4` `[x]`）+ `cli` 收口 → `SH-6` 依赖闭包终审与三阶段不动点。
3. **全栈与终局收尾 + 外部待办**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `CB-3`（双层原生后端 `< 10s`）；待 GitHub Actions / `GH_TOKEN` 可用后补跑 `GW-6` 四端测试与 `--mode ceiling` 基准。
