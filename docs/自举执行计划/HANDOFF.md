# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 派发）；遵循先做计划再执行、快速精准迭代、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-504.md](waves/wave-504.md)：对照 [plan-504.md](plans/plan-504.md) 完成 `ST-1`——扩展 `std:simd`（NEON `ld3.16b`/`ld3.8b`/`ld4`/`tbl4`/`zip`/`uzp` 及 x86_64 回退），升级 `core/utf8.zig`、`bytes/fast.zig`、`encoding.zig`，并落地纯 RX/ZX SIMD `std:utf`（18 文件）与 `std:encoding/codec`（15 文件）；**14/14** 空闲隔离基准达同机 `zsimd` **96.51%–208.02%**，`w504-stage1` `12.39 MB`、`STAGE1_SMOKE=PASS wall=11.81s max_rss=318MB`、`test-standard-utf`/`test-standard-json`/`compiler` 单测/`x86_64_v3`/全部静态与仓规全绿，`todos_self_hosted.md` 已勾选 `[x] ST-1`。

## Next Queue

1. **立即启动 `ST-2`（新建 `plan-505.md`，[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：
    - 在纯 RX/ZX 落地 `std:bytes` 与编译器 `LineMap` 扫描原语（`ByteSet` 双 `tbl16` 256B 查找、`countScalar`、`buildLineOffsets`、稀有字节对 `indexOf` 与大小写转换），将编译器行号索引表接入 `buildLineOffsets` 并按 ≥ 94% 单独隔离对齐；随后依次完成 `ST-3..6`、第二批 `ST-7..10` 与第三批 `ST-11..12`。
2. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
