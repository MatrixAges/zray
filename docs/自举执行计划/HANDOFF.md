# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w450-stage3/bin/zxc-bootstrap` (`12.82 MB`, `13,439,984 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `4475d45a6869309bddfe0e3415c40807e3273cdc563081d59f9a9dbe3466bd22`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-452.md](waves/wave-452.md)：完成 `[x] CB-1a`（实测 `N=4/8/12` 全冷基线：`113.04s/102.76s/98.15s` 与 `12.82/13.22/13.77 MB`，实证 `N=8` 触发 `13.00 MB` 上限；统一 5 个 `build.zig` `defaultGeneratedPartitions` 默认开启原生 4 分区消除单 TU 误编，免参数验证 `compiler` `test-rx`、`cli`、`test` `3` 套件、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`；`smoke_stage1 9.26s / 333 MB`）。前序 `CLI-brocli` `B1`–`B4` 全部 `[x]`。

## Next Queue

1. **`CB-1b`（`bootstrap-stage` 接入 Apple `ld` 系统链接器，[方案](../zx_cold_build_10s_simd_backend_plan.md#L140)）**：复用 `packages/cli/build/system_link.zig` 让 `packages/compiler/build.zig` 生成 `zxc-bootstrap` 时走平台链接器（预计链接耗时 `3s -> 0.3s`），验证三阶段 `stage2 == stage3` 确定性与回归测试；随后推进 `CB-1c`（拆 `16s` 主干 `exe` + 缩减每分区 `106 KB` ABI 膨胀以放开 `N=8/12`）。
2. **后续主线**：`CB-1d` → `CB-2`（`packages/simd`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5`。
