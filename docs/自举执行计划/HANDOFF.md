# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-521.md](waves/wave-521.md)：对照 [plan-521.md](plans/plan-521.md) 完成 `ST-10b`——在 `packages/std/src/compress/` 落地纯 ZX/RX `std:compress` 并从第一性原理完善 `packages/genz` 跨过程扁平堆来源与原地缓冲优化；通过隔离 `bench-st10-compress` 18/18 全项对齐（`MIN_PARITY_RATIO=0.9535 >= 0.94`，`ALL_PARITY_PASS=true`）、隔离 `smoke_stage1.py`（`wall=11.57s / max_rss=411MB / bin=12.67MB`）及全套编译器/标准库/`x86_64` 测试；已在 [todos_self_hosted.md](../../todos_self_hosted.md) 勾选 `[x] ST-10`（同步 `[x] CT-1..3`）。

## Next Queue

1. **推进 `ST-11`（`std:regex` Vectorscan 移位掩码 SIMD NFA/DFA 与防 ReDoS）**：
    - 先做计划，先独立纯 Zig 基准验证吞吐持平上游 C/C++，再按完整子系统通过纯 RX/ZX 接入 `std:regex`（隔离对比 `>= 94%`）。
2. **推进 `ST-12`**（`genz` 内建 `memcpy`/`memcmp` 尺寸分级向量化降级）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
