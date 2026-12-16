# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-487.md](waves/wave-487.md)：三轨并行推进自举删 Zig（`PROD_ZIG NET=-381`、`DEL_FILES=2`、`MAX_SINGLE=+16`、`zxc-bootstrap` 降至 `12.83 MB`）——清理编译器 `store/initializer.zig`（`-157L`）与 `.store.rx` 死外观并自举 `collectAppStateAliases`（`registry.zig` `-52L`），退役 CLI `rx/store_types.zig`（`-156L`），自举 `loop_copy` 路径过滤/源码收集与 `shortcuts` 诊断格式化（`-46L`）；`STAGE1_SMOKE=PASS`（`wall=11.86s`、`max_rss=337MB`、`bin=12.83MB`）、`compiler test` 与 `cli test` 全绿、`state-tests` `119/119`、定向 `test-rx-*`/`shortcut-lint`/`loop-string-copy` 全绿、`test:rules` `49/49`、`zxc lint` 0 错、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **继续自举删 Zig 主线（见 [todos_self_hosted.md](../../todos_self_hosted.md)）**：
    - 下一波优先推进 **`SH-2.1`（`genz/src/zx/state_value/` 3 个 `.zig` 272L + `construction/publication.zig` 318L + `node/`）** 与 **`SH-1`/`SH-3`（`rx/syntax_adapter/root.zig`、`zx/ir/` 或 `cli/library/`）** 正交组合，保持整文件物理删除与 `<= 13.00 MB`。
2. **后续主线与能力**：`SH-2`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
