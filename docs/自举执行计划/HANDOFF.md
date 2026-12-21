# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w555-stage3/bin/zxc-bootstrap` (`13.61 MB`, `14,266,608 B`, `-Dgenerated-partitions=4` 默认; `BP-1` 双名兼容过渡 `stage0`)
- **SHA-256**: `980c78ed090ad780601a4e138422e3969e61b40e0b979675d3128b1fea0fbfbc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Helium (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`/`script`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则；严禁连跑挑低值硬过 `smoke_stage1.py` `12.0s` 红线。

## Latest Completed Wave

- [wave-555.md](waves/wave-555.md)：完成 `BP-1`（67 项内建/扩展属性 `snake_case` 双名兼容，覆盖 ZX 15 文件与 RX 7 文件，`PROD_ZIG +0/-0`、`unref_repo=0f/0e`），补齐 67 项 `snake_case` 执行、RX `<If>` 非空收窄与对象同名字段遮蔽测试（`test-ergonomics 18/18` + `test-rx-text`/`test-state`/`test-fs2b`/`fs2c`/`m2a`/`m2b` + 编译器单测 + 文档漂移 `28/28` 全绿），晋升三阶段逐字节不动点过渡 `stage0` `w555-stage3`（`14,266,608 B` / `+0 B`），连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `10.97s / 10.99s / 10.97s`（均值 `10.98s`，峰值 RSS `427–428 MB`）。

## Next Queue

1. **置顶语言命名统一收口（`BP-2`–`BP-5`，[方案](../zx_builtin_properties_snake_case_plan.md)，`--diagnosis-gate`）**：基于过渡 `stage0` `w555-stage3`，先试点 `packages/core`（78f）验证确定性脚本零误伤 → `BP-2` 3 轨并发迁移 5,439 个 `.zx`/`.rx` + `state_hooks/ast_lower/*.zx` + 90 列 `zxc format --write` → `BP-3` 3 轨并发迁移 Lint 提示/诊断文案、93 个测试与文档 → `BP-4` 下线旧驼峰兼容并锁死报错 → `BP-5` 终局三阶段不动点与终局 `stage0` 晋升。
2. **独立非迁移专项（`--diagnosis-gate`）**：收口剩余 `DX-16(3)(4)(5)`（`parallelMap` `shareable`/`has_effect` 集合去重与 `AlignedSlice` 写入捕获拦截、`run_bounded.py` 防 `script` 孤儿进程护栏）、`CB-cold-copy` 冷构建阶段剖析，以及待 GitHub Actions 恢复后补跑 `GW-6` 四端测试与 `--mode ceiling` 基准。
3. **自举主线（`SH-0` + `SH-2`–`SH-6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行，先计划再并行实施）**：
    - `SH-0` + `SH-2` 彻底清零（基于 `ast/builder/` 推进试点 B `LowerModuleSignatures` → 消除 `convertStateValue` 删除 `zx/state_value/conversion.zig` → 迁 `AstStorage`/`TypeCache`/`LowerState` 工作列表进纯 ZX 彻底清零 `AstSink`/`Lowering` 与 `execution_host.zig`/`publication.zig`/`node/*.zig`/`zx/*.zig`）
    - `SH-3` / `SH-4` / `SH-5`（`compiler` 垂直阶段合流 + `core` 10 张 IR 表与 39 个 `memory/*.d.zx` 清零 + `cli` 收口，同步退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
4. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `CB-3`（双层原生后端 `< 10s`）。
