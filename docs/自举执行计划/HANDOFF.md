# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-502.md](waves/wave-502.md)：对照 [plan-502.md](plans/plan-502.md) 完成 `SJ-5` 首个里程碑：`genz`/`core` 静态消界与原生向量降级、`std:json` 全线加速（9/14 达同机 `zsimdjson` ≥94%，含 `value_dom` 117.6%、`stringify` 105.1%、`minify` 111.6%/96.9%、`utf8` 106.4%/99.9%/94.3%、`stage1` 95.2%）、448 份一致性全绿与 `run_bench.py` 隔离 94% 校验改造；`w502-stage1` `12.37 MB`、`STAGE1_SMOKE=PASS wall=11.29s max_rss=317MB`、`packages/test` 9 套件、`compiler` 单测、`x86_64_v3`、`test:rules 53/53`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **收尾 `SJ-5` 余下 5 项（新建 `plan-503.md`，基于已保留的 `.zig-cache/verification-tmp/r19.s` 精确根因分析）**：
    - 将 `tape gsoc`（`7.44/93.8%`）、`tape twitter`（`5.02/91.8%`）、`tape canada`（`2.07/91.5%`）、`ondemand twitter`（`7.42/91.6%`）与 `typed_shuffled`（`5.02/88.6%`）通过 `genz`/算法根因优化推过同机 `zsimdjson` **≥ 94%**（重点：让 `fast.equal` `<16B` 与 `ondemand/read_uint64` `1..16B` 真正内联进 `findField`/`readTweet`，压紧 `parseTapeBytes` 状态与解码热路径），14/14 隔离通过后勾选 `todos_self_hosted.md` `SJ-5`/`SJ`。
2. **紧随 `SJ-5` 推进 `ST-1..12`（[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：依次推进第一批 `ST-1..6`、第二批 `ST-7..10` 与第三批 `ST-11..12`。
3. 完成 `SJ` 与 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
