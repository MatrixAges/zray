# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-519.md](waves/wave-519.md)：对照 [plan-519.md](plans/plan-519.md) 完成 `ST-9` 闭环——将 3 容器 `CRoaring` 接入 `packages/simd/src/bitset.zig`、新增纯 RX/ZX `std:bitset` 与 RX 数据流测试，并在 `genz` 入口为 `>= 1024B` arena 分配统一提升 64B 缓存行对齐；隔离实测 7 项全部反超纯 Zig 原版（`zray_roaring` `101.35%–189.03%`，`simd_roaring` `96.50%–105.91%`），全套测试/lint/规则通过，勾选 `[x] ST-9`。

## Next Queue

1. **推进 `ST-10`（`std:compress` `libdeflate` SIMD DEFLATE/Zlib/Gzip）**：
    - 先做独立计划与纯 Zig 参考基准对比，再通过纯 RX/ZX 在 `std:compress` 落地并完成隔离性能与校验对标，勾选 `[x] ST-10`。
2. **依次推进 `ST-11..12`**（`std:regex` Vectorscan、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
