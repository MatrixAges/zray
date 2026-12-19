# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-526.md](waves/wave-526.md)：对照 [plan-526.md](plans/plan-526.md) 完成纯体积/速度修复与死 Facade 清理（`--diagnosis-gate`）——拆分规范化 `standard_source_catalog`（引导器仅嵌入 `std:cli`，CLI 保留全部 15 模块）并改 `discover.zx` 为单遍 `"std:"` 筛选；移除 `rx/facade` 6 个与 `zx/modules/facade` 14 个死操作、删除 12 个失效 `.rx`/`.zx` 文件与 3 个导出类型，清理无用 `normalizeStorePath` 与 `.dsl`；`zxc-bootstrap` **`12.87MB -> 12.50MB`（`-396KB`）**、`STAGE1_SMOKE=PASS (wall=11.88s max_rss=416MB)`、`unref=0`（`13350/13361`）、冷态 `zray -> bin`（`copy_bytes.rx`）`6.60s / 350.1 MB / 518 KB`。

## Next Queue

1. **新建 `plan-527.md` 推进大步自举迁移（`--wave-gate`）**：利用已恢复的 `0.50 MB` 引导器体积余量，优先推进 `genz`（`SH-0`/`SH-2`）、`compiler/rx/analysis`（`SH-4`）、`compiler/zx & backends`（`SH-3`/`SH-4.4`）以及 `cli` 中 2 处 `pub fn commit(` 消除。
