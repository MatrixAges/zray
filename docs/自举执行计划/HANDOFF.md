# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-486.md](waves/wave-486.md)：`G2-5` 完成——清洗 `prefer-cursor-step` 配置初始化对象误报并在常规 `zxc lint` 启用 `[prefer-cursor-step]` / `[prefer-cursor-machine]`，完成 [prepare_argv.zx](../../../packages/cli/src/arguments/prepare_argv.zx) `Cursor<string>` 试点迁移，同步 §10 全部五份文档并勾选 `[x] G2-1..5`；`STAGE1_SMOKE=PASS`（`wall=10.93s`、`max_rss=336MB`、`bin=12.89MB`）、`cli test` `35/35`、`test-generators` `29/29`、`test-generators-cursor` `41/41`、`test:rules` `49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **恢复自举主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波立即推进 **`SH-0` / `SH-1`（`genz` 越界收口；`pkgs` + `lint` + `dsl` + `syntax_adapter` 并行清零 Zig，`~2,500L`）** → `SH-2` → `SH-3` → `SH-4` → `SH-5` → `SH-6`。
2. **后续主线与能力**：`FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
