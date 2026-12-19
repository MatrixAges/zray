# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-518.md](waves/wave-518.md)：对照 [plan-518.md](plans/plan-518.md) 完成 `ST-9a`——在 `zsimd` 落地独立纯 Zig 3 容器（`Array`/`Bitmap`/`Run`）`CRoaring` 引擎与 `ScalarBitSet` 基线，通过 Debug/`ReleaseFast` 3×3 容器矩阵与 500 组模糊对拍、`x86_64`/`AVX2` 交叉编译与隔离实测（1.43x–30.24x 加速，稀疏 31.51x、连续区间 409.60x 内存压缩）；`todos_self_hosted.md` 暂保持 `[ ] ST-9` 待 `ST-9b` 接入后勾选。

## Next Queue

1. **推进 `ST-9b`（将 3 容器 `CRoaring` 集成进 `packages/simd` 与 `compiler` 并完成 RX/ZX 隔离对标）**：
    - 在 `packages/simd/src/bitset.zig` 与编译器分析路径集成 `Run` 容器、SIMD 集合运算及隔离基准对比（相对同机 `zsimd.roaring` `≥ 94%`），完成后勾选 `[x] ST-9`。
2. **依次推进 `ST-10..12`**（`std:compress` `libdeflate`、`std:regex` Vectorscan、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
