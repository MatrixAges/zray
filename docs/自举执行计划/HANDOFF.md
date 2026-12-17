# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-488.md](waves/wave-488.md)：双轨并行自举 `local_states.zig`（`-126L`）与 `listeners.zig`（`-36L`），净减 `162` 行生产 Zig（`MAX_SINGLE=-36 <= 0`），同步校准纯瘦身波免删文件门槛；`STAGE1_SMOKE=PASS`（`wall=11.86s`、`max_rss=338MB`、`bin=12.84MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、`test-rx-{inference,text,cli}` 全绿、`test:rules` `49/49`、`zxc lint` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波优先推进 **`SH-2.1`（`genz/src/zx/state_value/` 3 个 `.zig` 272L + `construction/publication.zig` 318L + `node/`）** 与 **`SH-1`/`SH-3`（`packages/dsl` / `rx/syntax_adapter/root.zig`、`zx/ir/` 或 `cli/library/`）** 正交组合，优先选择完整函数组或整文件自举切口并保持 `<= 13.00 MB`。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
