# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w450-stage3/bin/zxc-bootstrap` (`12.82 MB`, `13,439,984 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `4475d45a6869309bddfe0e3415c40807e3273cdc563081d59f9a9dbe3466bd22`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-450.md](waves/wave-450.md)：完成 `[x] B3`（`<source>`/`build`/`format`/`lint`/`check`/`verify`/`fpga` 全量迁至 `std:cli` 统一注册表，物理删除 14 个旧解析/用法文件并清理 `main.zig` 硬编码 `usage()`，修复 `std:cli` `root_executable` + 位置参数校验并完成 `w450-stage3` SHA-256 按位不动点晋升；`smoke_stage1 9.68s / 334 MB`、8 项定向测试含 `cli_help_test 29/29` 全通、`test:rules 45/45`、`REPO_RULES=PASS`、`AUDIT=PASS`）。前序 `GW-6c` `fe3fe6b05` 仍待 GitHub Actions 恢复后补跑四端 CI 与 `--mode ceiling` Benchmark。

## Next Queue

1. **`CLI-brocli` `B4`（文档同步、`commandsInfo` 文档一致性核查与 `FS-1` 契约对齐，[方案](../zx_cli_brocli_plan.md)）**：更新 `packages/std/README.md`、`packages/cli/README.md` 与 `packages/website/content/docs/{en,zh,ja,ko}/cli.md`，在测试中基于 `commandsInfo` 校验注册命令与文档一致，对齐 `FS-1` 源码型 `std:*` 复用契约；期间适时复检 GitHub Actions 补跑 `GW-6` 四端测试。
2. **后续主线**：`CB-1`/`CB-2`（可选性能波）→ `SH-0` → `SH-6`（编译器全仓删 Zig 自举）→ `FS-1`..`FS-5`。
