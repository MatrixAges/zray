# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-461.md](waves/wave-461.md)：完成 `[x] EU-1a`（`pkg.yaml` `entry` 收口仅接受 `.rx`/`.gateway.rx`，清除 `policy.zig` `main.zx` 微包装特例，同步 CLI 帮助、文档、`test_repo_rules.py` 与 `27` 份测试夹具；`15` 组核心包/发布/检查/运行时套件与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-1b`（应用单文件入口收敛 `.rx`，[方案](../zx_entry_and_manifest_unification_plan.md#L68)）**：收敛 `cli/compilation/{entry.rx,project.rx,application.rx,state.zig}` 应用构建与运行双轨逻辑，拒绝直接对单 `.zx` 文件做应用构建/运行并给出清晰迁移提示，保持 `zxc build --mode lib` 与 `zxc lint`/`format` 对 `.zx` 的完整支持，并分类迁移剩余 `packages/test` 应用 CLI 夹具。
2. **后续主线**：`EU-2`..`EU-4` / `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
