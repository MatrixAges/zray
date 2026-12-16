# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-462.md](waves/wave-462.md)：完成 `[x] EU-1b-1`（修复 `cli/rx/collection` 跨包/缓存依赖物理根校验并迁移 Batch A `18` 组构建、多端目标、发布与包管理测试套件至 `.rx` 应用入口，`18` 组套件与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-1b-2`（迁移 Batch B 应用测试 + 收紧 CLI 单 `.zx` 应用入口，收口 `EU-1`，[方案](../zx_entry_and_manifest_unification_plan.md#L68)）**：迁移 `collections/iterate*`、`formatting/zx/imports`、`incremental/*`、`language/expressions/loop_policy`、`modules/import_paths`、`native/references/targets`、`plugins/bridge`、`runtime/{json,process_entry,stdio}`、`rx/*`、`semantic_lint/cli_help`、`state/runtime_e2e` 至 `.rx` 应用入口；随后收敛 `cli/compilation/{entry.rx,project.rx,application.rx,state.zig}` 拒绝单 `.zx` 应用构建/运行（保留 `--mode lib` 与 `lint`/`format` 对 `.zx` 的完整支持）并补齐负向测试。
2. **后续主线**：`EU-2`..`EU-4` / `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
