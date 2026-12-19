# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w527-stage3/bin/zxc-bootstrap` (`12.45 MB`, `13,057,904 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `51e3ee27d7b9099913aac1fd5092e2705067bad93e49a2433f27dbdf215fd90b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-527.md](waves/wave-527.md)：对照 [plan-527.md](plans/plan-527.md) 单文件修复 `genz` `borrowed_field.zx`（改用结构化 `ExpressionsKind.AddressOf` 输出 `_ = (&evaluated);`），完成 Tier 2 三阶段不动点晋升新 `stage0`（`w527-stage3`，`stage2 == stage3`，`12.45 MB`，3 轮隔离冒烟 `10.12–10.20s / 349MB`，较 `w500-stage3` 快 `-1.5s`、`w527-stage1` 快 `-1.7s` 且省 `-68MB` RSS），解锁 `CT-1..3`（`0x...`/`*.const.zx`）与 `ST-1..12`（`std:json`/`std:compress`/`std:regex` 等）；`unref=0` 与 8 组代表回归全绿。

## Next Queue

1. **新建 `plan-528.md` 推进大步自举迁移（`--wave-gate`，`>= 3,000` 行生产 `.rx`/`.zx`）**：依托已晋升的 `w527-stage3`，并行推进 `FS-1` 纯值 `std` 模块（`std:path`、`std:zlib` 纯帧/校验、`std:encoding`/`std:integer`/`std:math` 等）、`cli` `-2 pub fn commit(` + `-2 .state.zx`（`state.zig:406`、`toolchain.zig:75`）与 `genz/zx/functions/body.zig`（~135L Zig 事务/分发分析）。
