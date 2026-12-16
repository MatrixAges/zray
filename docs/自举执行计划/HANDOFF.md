# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-466.md](waves/wave-466.md)：完成 `EU-2c` 并正式收口 `[x] EU-2`（将 [packages/cli/build/source.json](../../packages/cli/build/source.json) 余量无状态 `.rx` 合并为 `5` 个正交 `<Switch>` 门面，入口总计从 `150 -> 52`、`packages` `10 -> 3`，精简 [packages/cli/build/source.zig](../../packages/cli/build/source.zig)，顺带修复 `native_backend.rx` 工具链错误前缀，`cli` 构建 `43.15s` / 体积 `18,990,192 B`，`15` 组测试与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-3`（标准 `pkg.yaml` `exports` 替代内部私有 JSON 清单，[方案](../zx_entry_and_manifest_unification_plan.md#L79)）**：先做最小试点 **`EU-3a`：`packages/pkgs`**（仅 `3` 个入口：2 个 `.rx` + `lock/const.zx`），以标准 `pkg.yaml`（`exports`）替代 `packages/pkgs/build/source.json` 并验证构建耗时、RSS 与输出符号一致；再扩面 `packages/cli` 与 `packages/compiler`。
2. **后续主线**：`EU-4`（退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
