# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（主执行直接推进或按需使用 `swarm`，所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-505.md](waves/wave-505.md)：对照 [plan-505.md](plans/plan-505.md) 完成 `ST-2`——升级原生 `std:bytes`/`core/source.zig`，落地纯 RX/ZX SIMD `std:bytes/scan`（11 文件）及编译器 `LineMap`/诊断加速，并从第一性原理完善 `genz`（无符号减法/整除边界消除、解除 `Method.Convert` 强制 `noinline`、升级 `zx.Arena` 64 字节缓存行对齐）；**`ST-2` 6/6** 空闲隔离达同机 `zsimd` **95.03%–111.44%**、**`ST-1` 14/14** 达 **96.56%–210.59%**，`w505-stage1` `12.42 MB`、`STAGE1_SMOKE=PASS wall=11.34s max_rss=318MB`、`test-ownership-contracts` (148/148)/`test-midend-opt`/`test-standard-bytes-scan`/`test-standard-utf`/`test-standard-json`/`compiler` 单测/`x86_64_v3`/全部静态与仓规全绿，`todos_self_hosted.md` 已勾选 `[x] ST-2`。

## Next Queue

1. **立即插队执行 `STD-PA`（新建 `plan-506.md`，优先于 `ST-3..12`，[todos_self_hosted.md](../../todos_self_hosted.md) `STD-PA-1..3`）**：
    - 移除 `std:path/posix` 与 `std:path/win32` 导出及 `std:url` 对外 `Platform` 枚举/字段/入参，统一收口为平台无关 `std:path` 与 `std:url`（保留 `std:os` 只读查询），同步迁移 `compiler/rx/analysis/project/source_graph/imports/file.zx`、`packages/test/` 测试与文档。
2. **随后继续 `ST-3..12`（[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：先完成 `ST-3`（`std:hash.rapidhash` 与编译器 SWAR 关键字表），再推进 `ST-4..6`、`ST-7..10` 与 `ST-11..12`。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
