# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发且严禁私自回滚其他轨道文件）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-491.md](waves/wave-491.md)：自举 `unreferenced` 文本报告渲染/路径批归一化/参数解析、自举 `prepare.zig` 字符串转义与 `Dispatch` 解析并统一合成调用注册，同时合并 `app_state.zig` 四段片段编译，净减 `243` 行生产 Zig（`MAX_SINGLE=-75 <= 0`）；`STAGE1_SMOKE=PASS`（`wall=10.65s`、`max_rss=331MB`、`bin=12.84MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、`test-rx-{inference,text,cli}` 全绿、`test:rules` `49/49`、`zxc lint packages/compiler/src` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波继续挑选大纯逻辑切片或整文件切口（优先从 `cli` `loop_copy`/`rx/collection`/`compilation/state` 与 `compiler` `backends/zig/{modules,library,cache}.zig`、`rx/analysis/project.zig`、`zx/modules/project.zig`、`genz/src/zx/expressions/evaluate.zig` 提取低序列化成本切口，并在 `zxc-bootstrap <= 12.86 MB` 时规划一次 Tier 2 `stage0` 刷新）。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
