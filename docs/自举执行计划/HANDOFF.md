# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-520.md](waves/wave-520.md)：对照 [plan-520.md](plans/plan-520.md) 完成 `ST-10a`——在 `zsimd` 落地独立纯 Zig `libdeflate` 风格 SIMD DEFLATE/Zlib/Gzip 引擎，通过 `Debug`/`ReleaseFast` 全测试、`x86_64` 交叉编译、`objdump` SIMD 验证与隔离 `--only-deflate` 对比（CRC-32 **60.1x**、Adler-32 **8.07x**、Inflate **2.43x–2.64x**、Deflate L6 **1.35x–2.07x**、L9 **1.23x–8.89x** 且压缩体积更优）；`todos_self_hosted.md` 暂保持 `[ ] ST-10` 待 `ST-10b` 接入后勾选。

## Next Queue

1. **推进 `ST-10b`（将 `libdeflate` SIMD DEFLATE/Zlib/Gzip 接入纯 RX/ZX `std:compress` 并完成隔离对标）**：
    - 视 `std:simd` / `genz` 需要补齐硬件 CRC-32 / 向量匹配原语，按完整子系统通过纯 RX/ZX 实现高速压缩/解压与现有 `test-zlib` / 隔离对标（相对同机 `zsimd.deflate` `≥ 94%`），完成后勾选 `[x] ST-10`。
2. **依次推进 `ST-11..12`**（`std:regex` Vectorscan、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
