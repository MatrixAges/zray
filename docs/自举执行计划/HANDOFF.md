# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w467-stage3/bin/zxc-bootstrap` (`12.81 MB`, `13,431,536 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `41b742a1bf76815e6687c79a2c39b4e855455e251cf61c11c341a75d1f51e75c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-468.md](waves/wave-468.md)：完成 `EU-3b`（`packages/pkgs` 首批试点将 `build/source.json` 迁至标准 `pkg.yaml`，实测 `PARITY_EXACT=PASS`、冷生成 `0.11s`/`66.09 MB`、`cli` `18,990,192 B` `+0 B`，9 组包与发布套件、`49/49` 规则测试及 `unref=0` 全通过）。

## Next Queue

1. **`EU-3c`（`packages/cli` 迁至标准 `pkg.yaml` → `packages/compiler`）**：参照 `pkgs` 试点，将 [packages/cli/build/source.json](../../packages/cli/build/source.json)（`52` 入口、`3` 包别名、`native_interfaces`）迁至标准 `pkg.yaml` 并验证 `cli` 构建/测试/符号/RSS 一致；随后迁移 `packages/compiler` 4 分区清单。
2. **后续主线**：`EU-4`（测试夹具迁移与退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
