# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-510.md](waves/wave-510.md)：对照 [plan-510.md](plans/plan-510.md) 完成 `CT-1`——落地 ZX/RX 十六进制整数字面量 `0x...`/`0X...`（含 `_` 数字分隔符与词法/浮点精确性/RX 推导全链路）与模块级静态只读标量/枚举常量数组 `export const table: T[] = [...]`（升级 `ir_version=44`、`core` `Scalar.list`、常量闭包与求值/类型校验/物化、跨模块导入导出、`.zxcir` 库与 `ZXCM` 语义缓存、`genz` `.rodata` 零分配发射与只读所有权拦截）；`packages/cli`、`packages/compiler` 单测、`test-literals-patterns`（10/10）、`test-semantic-cache`/`test-library-codec`/`test-library-link`/`test-ownership-contracts`/`test-persistent-cache`、`test-frontend(boundaries)`、`test-rx-inference`、`w510-stage1` `12.53 MB`、`STAGE1_SMOKE=PASS wall=11.49s max_rss=321MB`、`test:rules`（53/53）与全部静态审计全绿，`todos_self_hosted.md` 已勾选 `[x] CT-1`。

## Next Queue

1. **继续推进 `CT-2` → `CT-3`（先于剩余 `ST-6..12` / `SH-0..6`）**：
    - `CT-2`（纯数值标量数组 90 列多列紧凑排版与 `*.const.zx` 合法后缀/行数放行 + 禁函数实现 lint）；`CT-3`（`std:float/codec` 查表合并/压缩收口，自举源码采用前先刷新引导器）。
2. **随后推进 `ST-6`（第一批整批回归与不退化验收）及第二、三批 `ST-7..12`**。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
