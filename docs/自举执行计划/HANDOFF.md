# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、快速精准迭代、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-503.md](waves/wave-503.md)：对照 [plan-503.md](plans/plan-503.md) 完成 `SJ-5` 终验收与全线收口——`genz` 外部叶包装 `inline`、Stage1 `slash.isZero` 快速分支、Tape `top_frame` / 内联字面量、OnDemand `next_field` 冷热分离 / `read_null` 内联与 `fast.equal <= 32B` 落地，**14/14** 基准全过同机 `zsimdjson` ≥ 94%（`94.5% - 120.3%`）；`w503-stage1` `12.37 MB`、`STAGE1_SMOKE=PASS wall=11.75s max_rss=318MB`、448 份一致性与 9 套件全绿、`compiler` 单测、`x86_64_v3`、`test:rules`、`REPO_RULES=PASS`、`AUDIT=PASS`，`todos_self_hosted.md` 已勾选 `[x] SJ` / `SJ-5`。

## Next Queue

1. **立即启动 `ST-1`（新建 `plan-504.md`，[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：
    - 在纯 RX/ZX 落地 `std:utf` / `std:encoding` SIMD UTF 与 Base64/Hex（64B SIMD `validateAscii`、lookup4 `validateUtf8`、UTF-8↔16/32 转码与 Base64/Hex 编解码，消除 `core/utf8.zig` 非 ASCII 退化并补强 ARM64 NEON `ld4`/`tbl4` 路径），然后依次推进第一批 `ST-2..6`、第二批 `ST-7..10` 与第三批 `ST-11..12`（均按 ≥ 94% 单独隔离对齐）。
2. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
