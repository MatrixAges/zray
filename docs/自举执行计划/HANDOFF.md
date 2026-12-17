# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发且严禁私自回滚其他轨道文件）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-492.md](waves/wave-492.md)：自举 `buildStoreBindings` 至 `RxListenerOp` 并统一 `mixed/` 探针/Hook/局部初始化辅助，同时收口 `backends/zig/library.zig` 与 CLI `semantic.zig`/`loop_copy.zig` 重复逻辑，净减 `258` 行生产 Zig（`MAX_SINGLE=-9 <= 0`）；`STAGE1_SMOKE=PASS`（`wall=11.96s`、`max_rss=336MB`、`bin=12.84MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、`test-rx-{inference,text,cli}` 全绿、`test:rules` `49/49`、`zxc lint packages/compiler/src` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波继续从 `cli`（`rx/load.zig`、`rx/collection.zig`、`compilation/state.zig`）与 `compiler`/`genz`（`rx/analysis/project.zig`、`flow_compile.zig`、`zx/modules/project.zig`、`genz/src/zx/expressions/evaluate.zig`）挑选低序列化成本纯逻辑或整文件切口，并在 `zxc-bootstrap <= 12.86 MB` 窗口安排一次 Tier 2 `stage0` 刷新。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
