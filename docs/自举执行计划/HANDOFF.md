# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-512.md](waves/wave-512.md)：对照 [plan-512.md](plans/plan-512.md) 完成 `CT-3`（及整个 `CT-1..3`）——在 `packages/genz/src/analysis/bounds/` 支持 `LessConst` 与溢出保护可交换 `Multiply`/`Add` 静态上界证明，将 `packages/std/src/float/` 查表合并为单一紧凑十六进制 [tables.const.zx](../../packages/std/src/float/tables.const.zx)（复用 `power_of_five_128` 推算 `Dragonbox64` 缓存，删除 13 份旧分派/分表文件且生成代码 `OOB=0`）；`test-literals-patterns`、`test-standard-float`（`6,213` + `5,033` Oracle + E2E）、`test-standard-json`（`448` Oracle + E2E）、`packages/compiler`、`test:rules`（`55/55`）、隔离基准（`parse` `2.508 GB/s` / `112.71%`，`format` `2.252 GB/s` / `105.18%`）与 `w512-stage1` `12.51 MB` 冒烟（`11.47s / 322MB`）全绿，`todos_self_hosted.md` 已勾选 `[x] CT-3`。

## Next Queue

1. **立即推进 `ST-6`（第一批整批回归与不退化验收）**：
    - 在无负载空闲条件下针对 `ST-1..5` 全部六组算子（`utf` / `encoding` / `bytes` / `hash` / `float` / `prng`）逐组单独隔离运行 `run_bench.py --assert-no-regression` 及对应 `packages/test` 标准库/编译器单元测试，确认全量达到同机纯 Zig `zsimd` 实测 `>= 94%` 并勾选 `[x] ST-6`。
2. **随后推进第二/三批 `ST-7..12`**（`CT-1..3` 已全部收官，顺接 `ST` 剩余项）。
3. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
