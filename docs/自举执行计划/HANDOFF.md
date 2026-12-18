# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-511.md](waves/wave-511.md)：对照 [plan-511.md](plans/plan-511.md) 完成 `CT-2`——实现纯标量数值字面量数组 90 列内多列右对齐紧凑排版（保持普通业务数组 `>= 4` 项与含注释数组纵向排版不变）与 `*.const.zx` 合法后缀、`./foo.const` 模块导入、360 行长度放行及禁函数实现 `error[const-file]` 校验，同步重排仓内 7 份核心数值表源码并更新 `rules/代码规范.md`；`packages/cli`、`packages/compiler`（`392/392`）、`test:rules`（`55/55`）、`format:zray:check`、`zxc lint`、`w511-stage1` `12.53 MB`、`STAGE1_SMOKE=PASS wall=11.46s max_rss=321MB` 与全部审计全绿，`todos_self_hosted.md` 已勾选 `[x] CT-2`。

## Next Queue

1. **继续推进 `CT-3`（前置 `CT-1` + `CT-2` 已双双 `[x]`，先于剩余 `ST-6..12` / `SH-0..6`）**：
    - 在采用 `CT-1` 十六进制顶层 `export const T[]` 与 `*.const.zx` 前先通过 Tier 2 自编译晋升新 `stage0`（或确认 `stage0` 支撑情况），随后收口 `std:float/codec` 查表合并/压缩与边界保护（删除 `dbox64_words_0..4.zx` + `dbox64_cache.zx`，合并 `power_words_0..4.zx` + `power_of_five.zx` 与 `dbox32_cache.zx` 为 `*.const.zx`），验收 6,213 Dragonbox + 5,033 `fast_float` + 448 `std:json` Oracle 全绿及 `parse_canada_floats` / `format_canada_floats` 空闲隔离 `>= 94%`。
2. **随后推进 `ST-6`（第一批整批回归与不退化验收）及第二、三批 `ST-7..12`**。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
