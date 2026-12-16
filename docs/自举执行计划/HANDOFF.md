# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w448-stage3/bin/zxc-bootstrap` (`12.82 MB`, `13,439,984 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `134a1b0b2897b3c0eaef568c317b851ba0cb6f23978b7be8fee4b4bc1fedf5cf`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-449.md](waves/wave-449.md)：完成 `[x] B2`（试点迁移 `zxc pkg` 7 子命令、`check-rx` 与 `report-unreferenced` 至 `std:cli`，清除 `main.zig` 特判与 `report_unreferenced.zig` 二次解析，修复 `std:cli` 嵌入源码目录未引用误报；`smoke_stage1 9.68s / 334 MB`、7 项定向测试含 `test-semantic-lint` / `test-rx-cli` / `test-state-runtime` 全通、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`）。前序 `GW-6c` `fe3fe6b05` 仍待 GitHub Actions 恢复后补跑四端 CI 与 `--mode ceiling` Benchmark。

## Next Queue

1. **`CLI-brocli` `B3`（迁移主编译/检查/工作区入口命令家族至 `std:cli`，[方案](../zx_cli_brocli_plan.md)）**：基于 `w448-stage3` 在 `packages/cli` 迁移主入口命令（`build`/`check`/`test`/`format`/`lint`/`init`/`watch` 等）统一 `CliSpec` 与 `arguments/` 路由；同步排查多命令与全局选项边界，实测编译耗时/RSS/体积无回退后推进 `B4`；期间适时复检 GitHub Actions 补跑 `GW-6` 四端测试。
2. **后续主线**：`CB-1`/`CB-2`（可选性能波）→ `SH-0` → `SH-6`（编译器全仓删 Zig 自举）→ `FS-1`..`FS-5`。
