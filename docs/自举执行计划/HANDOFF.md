# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w549-stage3/bin/zxc-bootstrap` (`13.26 MB`, `13,902,496 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `031a66075f7a5c7671fa85b74cac32a999e3fb78f00da7ea2a95ebe20c2b387b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则。

## Latest Completed Wave

- [wave-549.md](waves/wave-549.md)：完成 `M2-b`（编译器内建动态数据并行 `items.parallelMap(...)` + per-worker `zx.Arena` / `SyncedAllocator` 结构化运行时）+ `M3` 方案 B（真实 `"c:"` + `translate-c` 端到端测试）+ `M4-轻`（泛化 `<Provider>` 静态单态化，移除硬编码 19 项 std 能力白名单），`M1..M6` 全部收口；晋升三阶段逐字节不动点 `w549-stage3`（`13.26 MB`，隔离冒烟 `11.77s / 409 MB`），`test-m2b` (`6/6`)、`test-m3` (`2/2`)、`test-m4` (`4/4`) 等 14 组测试 + 编译器单测 + 文档漂移 (`28/28`) 全绿、`unref_repo=0f/0e`、`AUDIT=PASS`。

## Next Queue

1. **`DX-13` + `DX-14`（自举前卫生里程碑，`--diagnosis-gate`）**：收敛 `genz` 44 处 `.kinds.map(` 至 `reachability/children.zx`、清零剩余 12 处 `empty_*.push` + `build_listener_ast.zx` 绕写、抽取 `inline_range` AST 辅助；将 `system_op.zig`（693L）迁纯 ZX、抽取 `TypeTable`/`SystemOpKind` 集中特征表、补强 `parse_field_align.zx` 与 `align:` 校验、抽离 `uniqueness/sites/access_path.zx`。
2. **自举主线（`SH-Phase 0`–`SH-Phase 6`，`--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行）**：`SH-0`（`genz` 越界清零）→ `SH-1`（`dsl`/`syntax_adapter` 收口）→ `SH-2`（`genz` 代码生成器与唯一性全面自举）→ `SH-3`/`SH-4`/`SH-5`（`compiler` + `core` + `cli` 全自举，同步随调用方迁移退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `SH-6`。
3. **全栈与终局收尾**：`FS-5`（构建系统自举 + `packages/std/src/gateway/` 1,994L 纯字节编解码器迁纯 ZX + 全栈依赖闭包与三阶段不动点）→ `GW-6` CI 补跑 → `CB-3`（双层原生后端 `< 10s`）+ `CB-cold-copy`。
