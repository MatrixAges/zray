# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-517.md](waves/wave-517.md)：对照 [plan-517.md](plans/plan-517.md) 完成 `ST-8b`——纯 RX/ZX `std:csv`（64 字节 `simdcsv` 两阶段实现）与 `std:bytes.indexOfScalar` 内联优化全链路落地，对拍测试、RX E2E 与 `test-standard-bytes-scan` 全绿，隔离基准 **6/6** 项达同机 `zsimd.csv` **`94.17%–197.99%`**，已勾选 `[x] ST-8`。

## Next Queue

1. **推进 `ST-9`（Roaring 三容器压缩位图，先独立纯 Zig 原型/对拍基准再接入 RX/ZX）**：
    - 在 `zsimd` / `packages/simd/src/bitset.zig` 与编译器数据流/干涉图分析落地 Array / Bitmap / Run 三容器结构与 NEON/AVX2 集合运算，相对同机纯 Zig `≥ 94%` 后勾选 `[x] ST-9`。
2. **依次推进 `ST-10..12`**（`std:compress` `libdeflate`、`std:regex` Vectorscan、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
