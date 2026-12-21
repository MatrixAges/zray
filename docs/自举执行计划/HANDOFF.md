# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w556-stage3/bin/zxc-bootstrap` (`13.61 MB`, `14,266,608 B`, `-Dgenerated-partitions=4` 默认; `BP-5` 严格 `snake_case` 终局 `stage0`)
- **SHA-256**: `5e340799014fa72720e6d686a1b1a81ae55d35a497086642ae94cb56abf9a132`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-556.md](waves/wave-556.md)：完成 `BP-2`–`BP-5`（全仓 5,480+ 文件 67 项内建/扩展属性 `snake_case` 迁移、非归档旧驼峰残留清零、物理删除 `normalize_name.zx` 彻底撤旧锁死报错、`PROD_ZIG +0/-0`、`unref_repo=0f/0e`），补齐 23 条旧驼峰必报错测试并修复 `shortcut_lint_test.zig` 跨文件偏移误报（16 组 `packages/test` 516/516 + `compiler`/`cli`/`pkgs` 单测 + `store_paths`/`watch` + 文档漂移 28/28 + `test_repo_rules` 33/33 全绿），晋升严格 `snake_case` 终局 `stage0` `w556-stage3`（`14,266,608 B` / `+0 B`，`stage2 == stage3` 逐字节一致），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `11.03s / 11.02s / 11.02s`（均值 `11.02s`，峰值 RSS `427–428 MB`）。`BP-1..5` 全清。

## Next Queue

1. **独立非迁移专项（`--diagnosis-gate`，先建 `plan-557.md`）**：收口剩余 `DX-16(3)(4)(5)`（`parallelMap` `shareable`/`has_effect` 集合去重与 `AlignedSlice` 写入捕获拦截 + 负向测试、`listener_plan` 线性去重评估、`run_bounded.py` 拦截 `script` 与进程树防孤儿清理 + 单测）、`CB-cold-copy` 冷构建阶段剖析，以及检查 GitHub Actions 恢复后补跑 `GW-6` 四端测试与 `--mode ceiling` 基准。
2. **自举主线（`SH-0` + `SH-2`–`SH-6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，先计划再并行实施；新写 ZX/RX 一律用 `snake_case` 内建属性）**：
    - `SH-0` + `SH-2` 彻底清零（基于 `ast/builder/` 推进试点 B `LowerModuleSignatures` → 消除 `convertStateValue` 删除 `zx/state_value/conversion.zig` → 迁 `AstStorage`/`TypeCache`/`LowerState` 工作列表进纯 ZX 彻底清零 `AstSink`/`Lowering` 与 `execution_host.zig`/`publication.zig`/`node/*.zig`/`zx/*.zig`）
    - `SH-3` / `SH-4` / `SH-5`（`compiler` 垂直阶段合流 + `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + `cli` 收口，同步退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
3. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `CB-3`（双层原生后端 `< 10s`）。
