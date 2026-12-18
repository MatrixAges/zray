# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-509.md](waves/wave-509.md)：对照 [plan-509.md](plans/plan-509.md) 完成 `ST-5`——落地纯 ZX 源码库 `std:rand`（Scalar / 4 路 / 双 4 路 8 道 `Xoshiro256++`）、`std:simd.u64x4ToBytesLe` 与 `std:os` 一次启动只读 CPU 特性探测 + `genz` 结构化 FMV 分派（ZX `match` 与 RX `<Switch>` 均降级为 `os.Dispatcher` 并阻止 IR 内联破坏），并从第一性原理修复循环向量字段 `state_changed_` 省略、`value/call` `legacy_deref` 误解引用与独立 FMV 模块 `zxc_standard` 依赖传递及深拷贝；空闲隔离实测 `xoshiro4x_fill_1mb` 达 `33.530 GB/s`（**259.76%** vs `zsimd 12.908`）、`xoshiro8x_fill_1mb` 达 `37.441 GB/s`（**199.00%** vs `zsimd 18.815`），全部定向与回归套件、`x86_64` 交叉编译、`w509-stage1` `12.50 MB`、`STAGE1_SMOKE=PASS wall=11.29s max_rss=319MB` 与全部静态检查全绿，`todos_self_hosted.md` 已勾选 `[x] ST-5`。

## Next Queue

1. **紧随 `ST-5` 推进 `CT-1..3`（新建 `plan-510.md`，按 [todos_self_hosted.md](../../todos_self_hosted.md) 先于剩余 `ST-6..12` / `SH-0..6`）**：
    - `CT-1`（`0x...` 十六进制整数字面量与模块顶层 `export const table: T[] = [...]`）；`CT-2`（纯数值数组多列紧凑排版与 `*.const.zx` 长度豁免）；`CT-3`（`std:float/codec` 浮点查表去重/压缩收口）。
2. **随后推进 `ST-6`（第一批整批回归与不退化验收）及第二、三批 `ST-7..12`**。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
