# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w547-stage3/bin/zxc-bootstrap` (`13.10 MB`, `13,736,704 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `b33c18389329f1c16367ef333631d7eb27dd0881a2eff9da83c9b27c97302a41`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则。

## Latest Completed Wave

- [wave-547.md](waves/wave-547.md)：完成 `M5`（`zx_abi.zx.Arena` `1 KiB` 内联快路径与 `reset(limit)`、`placement_call.zx` 免建零分配 arena、只读 IO/外部调用逃逸精准判定与 RX `<Loop>` `callThread` scratch 复用）+ `DX-11`（`isPlainData` + `copyShallow` 快路径、20 处 `empty_*.concat` 回迁 `copy(x)`、`cli/build/source.zig` 目录化）+ `DX-12`（`genz/zx` 零分配回滚与 `mixed/` 统一类型世代入口）+ `Flow.retain`/13 处 `uses_allocator` 顺修及防停摆护栏；晋升三阶段逐字节不动点 `w547-stage3`（`13.10 MB`，隔离冒烟 `11.37s / 408 MB`，`-19 MB` RSS），`test-m5-dx11` (15/15) 等全绿、`unref_repo=0f/0e`、`AUDIT=PASS`。

## Next Queue

1. **`M2`**：`M2-a`（独占可写 `AlignedSlice`/`PageRegion` + `FixedArray<T, N>` + 结构体缓存行对齐）+ `M2-b`（编译器内建动态数据并行 `parallelMap` + per-worker scratch，退场 `packages/core/src/parallel.zig` 收尾 `FS-4` 轨 1）。
2. **`M3` + `M4-轻` + `DX-13`**：`M3`（方案 B 补 `"c:"` + `translate-c` E2E 测试）+ `M4-轻`（在 `validate_cap_provider.zx`/`plan_cap_clones.zx` 泛化 `<Provider>` 单态化）+ `DX-13`（复用 `reachability/children.zx` 收敛 44 处 `.kinds.map(`、清零剩余 12 处 `empty_*.push` 与 `build_listener_ast.zx` 绕写、抽取 `inline_range` 结构化 AST 辅助）。
3. **自举主线与收尾**：`SH-Phase 0`–`SH-Phase 6`（`--wave-gate`）→ `FS-5`（含 `packages/std/src/gateway/` 1,994L 纯字节编解码器迁移）→ `GW-6` CI 补跑 → `CB-3` + `CB-cold-copy`。
