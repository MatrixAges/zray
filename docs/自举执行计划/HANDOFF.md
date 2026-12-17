# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-489.md](waves/wave-489.md)：双轨并行自举三类探测 AST 修补与包装链接（`state_hooks.zig -65L`、`effect_hooks.zig -41L`、`local_states.zig -17L`）及 `zx.zig` `compileDispatch` 合成函数 IR 构造（`-36L`），净减 `159` 行生产 Zig（`MAX_SINGLE=-17 <= 0`）；`STAGE1_SMOKE=PASS`（`wall=11.76s`、`max_rss=335MB`、`bin=12.86MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、`test-rx-{inference,text,cli}` 全绿、`test:rules` `49/49`、`zxc lint packages/compiler/src` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波优先从剩余大纯逻辑 `.zig` 切入高 ROI 轨道：如 `compiler/src/rx/analysis/project/prepare.zig`（1,333L）、`compiler/src/zx/modules/unreferenced.zig`（751L，或 `SH-1`/`SH-2` 整文件如 `genz/src/zx/state_value/` / `construction/publication.zig`），优先实现大块净删或整文件物理删除并控制 `zxc-bootstrap <= 12.90 MB`。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
