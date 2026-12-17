# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发且严禁私自回滚其他轨道文件）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-490.md](waves/wave-490.md)：自举 `UnionStores` 与监听器 `ResolveTarget` 至 `listener_plan/`、合并 `buildDeferWrapperPub`、复用 `linkSimpleFn` 并统一 `zx.zig`/`listeners.zig` 导入收集逻辑，净减 `180` 行生产 Zig（`MAX_SINGLE=-24 <= 0`）；`STAGE1_SMOKE=PASS`（`wall=11.83s`、`max_rss=331MB`、`bin=12.86MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、`test-rx-{inference,text,cli}` 全绿、`test:rules` `49/49`、`zxc lint packages/compiler/src` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波优先自举大纯逻辑切片或整文件切口：例如 `rx/analysis/project/prepare.zig` `<Dispatch>`/`<Emit>` 解析与 `flow/`（`SH4-B`）+ `rx/analysis/app_state.zig` 片段编译收口（`SH4-G`），以及 `SH-2`（`genz/src/zx/state_value/` / `construction/publication.zig`）与 `SH-3`（`zx/modules/unreferenced.zig`），保持 `zxc-bootstrap <= 12.90 MB`。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
