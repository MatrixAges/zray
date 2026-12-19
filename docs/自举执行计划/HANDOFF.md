# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-525.md](waves/wave-525.md)：对照 [plan-525.md](plans/plan-525.md) 完成 Round 1 并勾选 `[x] SH1-A`、`[x] SH1-B`——`pkgs` 纯 ZX RFC 8259 JSON + `registry/parse` + `lock/parse` 清零 `std.json`、`lint` 纯 ZX 配置 JSON 格式化 + 4 项语义判定器迁入并移除未使用 `dsl` 依赖、`compiler/zx/modules/{standard_sources,source_signature,binding}` 迁入纯 RX/ZX 并删除零引用 `core/src/constant/index.zx`；`PROD_ZIG -150`、`RX/ZX prod_add=+5438 eff=+3528 (48 new files)`、`unref=0`（`manifests=7 files=0 exports=0`）、隔离 `stage1` 冒烟通过（`wall=11.84s max_rss=417MB bin=12.87MB`，注：距 `13.00MB` 仅余 `0.13MB` 余量，后续关注体积）。

## Next Queue

1. **新建 `plan-526.md` 承接原 `plan-525.md` Round 2**：推进 `SH1-C`（`rx/schema` + `dsl` + `format_xml`）、`SH-4`（`rx/analysis`）、`SH-5.2`（`cli`）与 `SH-2`/`SH-0`（`genz`），并同步关注 `zxc-bootstrap` 体积余量（当前 `12.87MB` / `13.00MB`）。
