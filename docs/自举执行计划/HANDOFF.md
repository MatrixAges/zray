# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w450-stage3/bin/zxc-bootstrap` (`12.82 MB`, `13,439,984 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `4475d45a6869309bddfe0e3415c40807e3273cdc563081d59f9a9dbe3466bd22`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-451.md](waves/wave-451.md)：完成 `[x] B4` 并收口 `CLI-brocli` 全专题（`B1`–`B4` 全部 `[x]`：`--commands-json` 导出 17 项命令元数据，同步 `packages/std/README.md`、`packages/cli/README.md` 与 `en/zh/ja/ko` 官网 CLI 文档，接入 `cli_help_test.ts` 一致性核查，对齐 `FS-1` `"kind": "source"` 契约；`smoke_stage1 9.33s / 334 MB`、`test-semantic-lint` / `test-standard-cli` / `test-package-manifest` / `test-rx-cli` / `test:rules 45/45` / `REPO_RULES=PASS` / `AUDIT=PASS`）。前序 `GW-6c` `fe3fe6b05` 仍待 GitHub Actions 恢复后补跑四端 CI 与 `--mode ceiling` Benchmark。

## Next Queue

1. **后续主线（进入性能专项或自举主线）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 推进 `CB-1`（`zig -> bin` 并行度与自适应分区/链接器优化）或 `SH-Phase 0`（存量越界清零准入核验）→ `SH-6`（编译器全仓删 Zig 自举）→ `FS-1`..`FS-5`；开工前优先复检 GitHub Actions 状态以决定是否同步补跑 `GW-6` 四端测试。
