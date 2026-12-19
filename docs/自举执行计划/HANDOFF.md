# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-523.md](waves/wave-523.md)：对照 [plan-523.md](plans/plan-523.md) 完成 `ST-11b` 并勾选 `[x] ST-11`——将 Vectorscan SIMD 正则引擎完整接入纯 RX/ZX `std:regex`（`packages/std/src/regex/**`、`modules.json`），同步补强 `genz` 循环 `Vec<T, N>` 状态原地优化与 `std:simd` 静态查表，全测试/OOM/流式/RX/E2E、`stage1` 冒烟、`x86_64` 交叉编译与隔离对比 `zsimd.regex` 全绿（`MIN_PARITY_RATIO=0.9825`，10 项吞吐中的 8 项反超，11 项命中 100% 相等）。

## Next Queue

1. **推进 `ST-12`（`genz` 内建 `memcpy`/`memcmp` 尺寸分级向量化降级）**。
2. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
