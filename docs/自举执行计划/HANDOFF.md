# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发且严禁私自回滚其他轨道文件）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-493.md](waves/wave-493.md)：自举 `bindDefImport` 与被调 `<State>` 授权检查至 `RxListenerOp`（`ResolveDefImport`/`CheckCalleeStores`），统一 `expression.zig` 门面错映/上下文解析及 `app_state.zig`/`project.zig` 源码预处理，净减 `183` 行生产 Zig（`MAX_SINGLE=-5 <= 0`）；`STAGE1_SMOKE=PASS`（`wall=10.71s`、`max_rss=333MB`、`bin=12.84MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、`test-rx-{inference,text,cli}` 全绿、`test:rules` `49/49`、`zxc lint packages/compiler/src` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波推进 `mixed/{listeners,zx}.zig` 导入绑定共享批处理、`flow_compile.zig` 并行 `<State>` 校验收口及 `cli/rx/{load,collection}.zig` 诊断/宿主收敛，并在 `zxc-bootstrap <= 12.86 MB` 窗口安排一次 Tier 2 `stage0` 刷新。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
