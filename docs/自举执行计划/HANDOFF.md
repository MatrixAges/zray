# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-507.md](waves/wave-507.md)：对照 [plan-507.md](plans/plan-507.md) 完成 `ST-3`——落地纯 ZX 源码标准库 `std:hash`（`rapidhash`/`Micro`/`Nano` 含带种子版本，复用 `mulWide64`/`readU*LeOrZero`）、切换 `StringInterner` 至 `simd.rapidhashNano` 并重构 ZX 词法前端为 `readU64LeOrZero` SWAR 关键字跳转表与按词扫描（清理 27 份旧逐字节转移文件）；空闲隔离实测 `ST-3` 6/6 达同机 `zsimd` **98.06%–178.34%**（`bulk_1mb 80.381 GB/s`，`bulk_64kb 81.411 GB/s`，`swar_keywords_4k 5.462 GB/s`），`test-standard-hash` 含 270 组 Oracle + RX 应用端到端、`test-standard-{bytes-scan,utf,json}` (47/47)、`packages/compiler` 单测、`packages/simd`、`test-arena`、`w507-stage1` `12.42 MB`、`STAGE1_SMOKE=PASS wall=11.25s max_rss=318MB` 与全部静态规则全绿，`todos_self_hosted.md` 已勾选 `[x] ST-3`。

## Next Queue

1. **立即推进 `ST-4`（新建 `plan-508.md`，[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：
    - 将纯 ZX SWAR `fast_float` 与 `Dragonbox` 最短无错浮点格式化接入 `std:float`（`packages/std/src/float/` 替代 `packages/std/src/float.zig` 标量实现，并与 `std:json` `SJ-4` 共享数值解析/格式化表格），补充全套 Oracle 测试并在空闲隔离下达到同机 `zsimd` `>= 94%`；随后依次完成 `ST-5..6`、`ST-7..10` 与 `ST-11..12`。
2. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
