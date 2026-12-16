# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w448-stage3/bin/zxc-bootstrap` (`12.82 MB`, `13,439,984 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `134a1b0b2897b3c0eaef568c317b851ba0cb6f23978b7be8fee4b4bc1fedf5cf`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-448.md](waves/wave-448.md)：完成 `[x] B1`（源码型 `std:*` 加载器 + 纯 ZX `std:cli` 40 模块 + `test-standard-cli` 全通 + 三阶段 SHA-256 不动点晋升 `w448-stage3`；`smoke_stage1 9.73s / 332 MB`、`test-rx`、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`）。前序 `GW-6c` `fe3fe6b05` 仍待 GitHub Actions 恢复后补跑四端 CI 与 `--mode ceiling` Benchmark。

## Next Queue

1. **`CLI-brocli` `B2`（试点迁移 `zxc pkg` / `check-rx` / `report-unreferenced` 至 `std:cli`，[方案](../zx_cli_brocli_plan.md)）**：基于 `w448-stage3` 在 `packages/cli` 消费 `"std:cli"` 小范围试点重构（清理 `main.zig` `check-rx` 硬编码用法、`package/manifest/init/options.zx` `in[1]` 与 `report_unreferenced.zig` 重复解析），实测编译耗时/RSS/体积无回退，随后推进 `B3` → `B4`；期间适时复检 GitHub Actions 补跑 `GW-6` 四端测试。
2. **后续主线**：`CB-1`/`CB-2`（可选性能波）→ `SH-0` → `SH-6`（编译器全仓删 Zig 自举）→ `FS-1`..`FS-5`。
