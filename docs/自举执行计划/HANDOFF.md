# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-514.md](waves/wave-514.md)：对照 [plan-514.md](plans/plan-514.md) 完成 `ST-7a`——在 `zsimd` 落地 64 字节 `@ctz` 位图压缩 ZX 词法扫描器（融合 ASCII 检查与 L1 查表分派），通过 `packages/std/src` 与 `packages/compiler/src` 全量真实 `.zx` 文件 100% token/注释/诊断差异对拍、`x86_64`/`AVX2` 交叉编译与 NEON 汇编检查，实测 `1.701 GB/s` 对比标量 `0.799 GB/s`（**2.13x**）；`todos_self_hosted.md` 暂保持 `[ ] ST-7` 待 `ST-7b` 接入编译器前端后勾选。

## Next Queue

1. **推进 `ST-7b`（将 Compaction SIMD 词法扫描器以纯 RX/ZX 接入 `packages/compiler/src/zx/frontend/lexer/`）**：
    - 复用 `ST-7a` 验证通过的 64 字节 `@ctz` 位图压缩算法与 SWAR 关键字表重构 `bytes.zx` / `scan.zx`（及 `utf8/validate.zx` 融合 ASCII 快路径），对齐全套编译器词法/解析单测与隔离基准，并正式勾选 `[x] ST-7`。
2. **依次推进 `ST-8..12`**（`std:csv` `simdcsv`、Roaring 位图、`libdeflate`、Vectorscan 正则、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
