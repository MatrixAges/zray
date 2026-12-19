# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-524.md](waves/wave-524.md)：对照 [plan-524.md](plans/plan-524.md) 完成 `ST-12` 并勾选 `[x] ST-12` 与 `ST-1..12`——先在 `zsimd.mem` 试点验证分级复制/比较，再在 `packages/genz/src/analysis/mem_runtime/`（43 个纯 ZX/RX 结构化 AST 模块）落地 `zx.mem` 并接入全链路调用与 `shared` 透传，全测试、`stage1` 冒烟（`wall=11.96s max_rss=415MB bin=12.67MB`）、`x86_64` 交叉编译与 23 项隔离基准全过（`MIN_PARITY_RATIO=0.9468`，`ALL_PARITY_PASS=true`）。

## Next Queue

1. **推进 `SH-0`（`genz` 存量越界清零）**，随后按 [todos_self_hosted.md](../../todos_self_hosted.md) 并行推进 `SH-1`（`pkgs` + `lint` + `dsl` + `syntax_adapter`）与 `SH-2.1..6`、`FS-1..5`、`CB-3`。
