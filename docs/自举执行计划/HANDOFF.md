# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w453-stage3/bin/zxc-bootstrap` (`12.92 MB`, `13,547,648 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `84abbaf2129817ec8ff196ade38ec0744ee5958d51236dbd62756ac1cb57f6aa`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-453.md](waves/wave-453.md)：完成 `[x] CB-1b`（`bootstrap-stage` 在 macOS 原生分区构建下接入 Apple `ld` 与 `-Wl,-reproducible`，验证 `stage2 == stage3` SHA-256 不动点并晋升 `w453-stage3` `12.92 MB`；保留 `zxc_generated_objects` 传递依赖，全通 `compiler test-rx`、`cli`、`test` `194/194`、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`；`smoke_stage1 9.60s / 334 MB`）。

## Next Queue

1. **`CB-1c`（缩减每分区 ABI 体积 + 拆分 `16s` 主干 `exe` 以解锁 `N=8/12`，[方案](../zx_cold_build_10s_simd_backend_plan.md#L140)）**：分析当前每增加 1 个分区增重 `~106 KB` 及主干 `exe` 单点 编译 bottlenecks，先行小范围试点压缩分区公共导出与拆分主干模块，实测 `bin <= 13.00 MB` 后评估放开 `N=8/12`。
2. **后续主线**：`CB-1d` → `CB-2`（`packages/simd`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5`。
