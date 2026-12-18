# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-513.md](waves/wave-513.md)：对照 [plan-513.md](plans/plan-513.md) 完成 `ST-6`——跑通 `test-standard-{utf,bytes-scan,hash,rand}`、`test-simd-{vectors,semantics}`、`test-writable-buffers`、`zsimd` Debug/Oracle、`x86_64` 与 `x86_64_v3`（AVX2）交叉编译及全套 6 组 30 项三方隔离基准（`30/30 PASS`，`94.79%`–`247.50%` vs 同机 `zsimd`），更新 `docs/zx_simd_toolchain_plan.md` §2.1 并勾选 `[x] ST-6`。

## Next Queue

1. **推进第二批 `ST-7`（Compaction SIMD 词法扫描器）**：
    - 先用独立纯 Zig 试点验证吞吐持平上游 C/C++（64B 并行空白/注释/引号/标识符边界位图 + `@ctz` 向量压缩跳过非 token 区间），确认收益后按完整子系统通过 RX/ZX 接入 `compiler` 词法前端。
2. **依次推进 `ST-8..12`**（`std:csv` `simdcsv`、Roaring 位图、`libdeflate`、Vectorscan 正则、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
