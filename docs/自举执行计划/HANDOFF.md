# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-516.md](waves/wave-516.md)：对照 [plan-516.md](plans/plan-516.md) 完成 `ST-8a`——在 `zsimd` 落地两阶段 64 字节 `simdcsv`（`pclmulqdq`/`pmull`/6 步 XOR 引号奇偶掩码 + 结构 delimiter/LF/CR 压缩索引 + 零拷贝 RFC 4180 解析）与独立字节标量基线，通过 Debug/`ReleaseFast` 600 份模糊与边界对拍、`x86_64`/`AVX2+PCLMULQDQ` 交叉编译及隔离实测（索引 `3.722–13.507 GB/s` / 3.14–8.16x，解析 `1.227–4.710 GB/s` / 2.41–5.43x）；`todos_self_hosted.md` 暂保持 `[ ] ST-8` 待 `ST-8b` 接入 `std:csv` 后勾选。

## Next Queue

1. **推进 `ST-8b`（纯 RX/ZX 实现 `std:csv` 并接入全链路验收）**：
    - 复用 `ST-8a` 验证通过的 64 字节 `simdcsv` 算法在 `packages/std/src/csv/` 落地纯 RX/ZX `std:csv`（Stage 1 引号奇偶与结构索引 + Stage 2 RFC 4180 零拷贝字段读取），补齐 `packages/test` 差异测试与隔离性能对标（相对同机 `zsimd` `≥ 94%`），完成后勾选 `[x] ST-8`。
2. **依次推进 `ST-9..12`**（Roaring 三容器压缩位图、`std:compress` `libdeflate`、`std:regex` Vectorscan、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
