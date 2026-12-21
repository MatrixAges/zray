# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w548-stage3/bin/zxc-bootstrap` (`13.18 MB`, `13,819,600 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `272bc0d7980735f5d0de0bf97ca4b71d3a8eb7b15680428e98fcc4a22b04cf9d`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，显式传 `Model="Gemini Hydrogen (High)"`，未显式 `/swarm` 不调 `swarm`；`run_bounded.py` 与 `AGENTS.md` 5 分钟自动取消看门狗及 `git grep`/限定 `src/` 防停摆护栏已落地，严禁裸跑 `rg`/`grep -rn`/`lldb`）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则。

## Latest Completed Wave

- [wave-548.md](waves/wave-548.md)：完成 `M2-a`（独占可写 `AlignedSlice<T, A>` + `PageRegion.{write,setByte,intoAlignedSlice}` + 零堆分配栈定长数组 `FixedArray<T, N>` + 结构体字段缓存行对齐 `align(N)`）；晋升三阶段逐字节不动点 `w548-stage3`（`13.18 MB`，隔离冒烟 `11.61s / 409 MB`），`test-m2a` (`6/6`)、`test-fs2b` (`10/10`) 等 11 组测试 + 编译器单测 + 文档漂移 (`28/28`) 全绿、`unref_repo=0f/0e`、`AUDIT=PASS`。

## Next Queue

1. **`M2-b` + `M3`（方案 B）+ `M4-轻`**：`M2-b`（编译器内建动态数据并行 `items.parallelMap(...)` + per-worker 可复用 `zx_abi.zx.Arena`）+ `M3`（补 `"c:"` + `translate-c` 端到端测试）+ `M4-轻`（泛化 `validate_cap_provider.zx`/`plan_cap_clones.zx` `<Provider>` 单态化），完成 `M1..M6` 全部收口。
2. **`DX-13` + `DX-14`（可选清理窗口或并入自举前卫生波）**：收敛 `genz` 重复类型遍历、`empty_*.push` 残留、`system_op.zig` 迁纯 ZX / `access_path.zx` / `align:` 校验补强。
3. **自举主线与收尾**：`SH-Phase 0`–`SH-Phase 6`（`--wave-gate`，随调用方迁移退场 `packages/core/src/parallel.zig` 完结 `FS-4` 轨 1）→ `FS-5`（含 `packages/std/src/gateway/` 1,994L 纯字节编解码器迁移）→ `GW-6` CI 补跑 → `CB-3` + `CB-cold-copy`。
