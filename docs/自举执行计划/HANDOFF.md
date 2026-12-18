# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-515.md](waves/wave-515.md)：对照 [plan-515.md](plans/plan-515.md) 完成 `ST-7`——以纯 ZX 64 字节 `@ctz` Compaction SIMD 词法扫描器与 64B `lookup4` UTF-8 校验替换编译器旧字节词法主循环（删除 `lexer/{bytes,skip,publish}.zx` 与 `utf8/{step,model}.zx`），隔离实测 `1.661 GB/s` 达同机原生 `zsimd_lex` 的 **102.67%**（标量 **2.19x**），`w515-stage1` 冒烟（`wall=11.43s`, `max_rss=323MB`, `bin=12.51MB`）、全套差异与编译器测试及审计全部通过并勾选 `[x] ST-7`。

## Next Queue

1. **推进 `ST-8`（`std:csv` `simdcsv` 解析器）**：
    - 先阅读 `docs/todos_self_hosted.md` 与 `docs/zx_simd_toolchain_plan.md` 中 `ST-8` 设计口径并在 `docs/自举执行计划/plans/` 新建独立计划；先在 `zsimd` 验证 `pclmulqdq`/`pmull` 引号奇偶掩码与结构逗号索引原型及独立纯 Zig 基准，再以 RX/ZX 接入 `std:csv` 实现高速 RFC 4180 读取并按 ≥94% 口径隔离验收。
2. **依次推进 `ST-9..12`**（Roaring 三容器压缩位图、`std:compress` `libdeflate`、`std:regex` Vectorscan、`genz` `memcpy`/`memcmp` 分级向量化）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
