# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-508.md](waves/wave-508.md)：对照 [plan-508.md](plans/plan-508.md) 完成 `ST-4`——落地纯 ZX 源码库 `std:float/codec`（SWAR `fast_float` + `Dragonbox` 最短无错格式化）、删除 `std:json/number` 9 份重复表格统一共享，并从第一性原理修复 `genz` 边界检查保留、纯只读切片 ABI、非分配标量结构体循环 `state_changed_` 省略与元组 `.cap` 传递；空闲隔离实测 `parse_canada_floats` 达 `2.484 GB/s`（**110.94%** vs `zsimd 2.239`）、`format_canada_floats` 达 `2.242 GB/s`（**100.43%** vs `zsimd 2.232`），`test-standard-float`（6,213 Dragonbox + 5,033 `fast_float` Oracle）、`test-standard-json`（448 组）、`test-writable-buffers`、`packages/compiler` 单测、`w508-stage1` `12.43 MB`、`STAGE1_SMOKE=PASS wall=11.29s max_rss=319MB` 与全部静态规则全绿，`todos_self_hosted.md` 已勾选 `[x] ST-4`。

## Next Queue

1. **立即推进 `ST-5`（新建 `plan-509.md`，[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：
    - 落地纯值双 4 路 `Xoshiro256++` 批量字节生成到 `std:rand`，并在 `genz`/RX 打通一次启动只读 CPU 特性探测与多版本分派（FMV），在空闲隔离下达到同机 `zsimd` `>= 94%`；随后完成 `ST-6`、第二批 `ST-7..10` 与第三批 `ST-11..12`。
2. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
