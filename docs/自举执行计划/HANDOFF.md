# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-465.md](waves/wave-465.md)：完成 `EU-2b`（将 [packages/cli/build/source.json](../../packages/cli/build/source.json) 余下 `44` 个单函数 `.zx` 入口全部收敛至 `cli_exports`、`compilation_exports`、`rx_exports`、`lint_exports` `4` 个多导出桶，总入口 `100 -> 60`，补齐目录 `index.zx` 并通过 `zxc lint`，`cli` 构建 `43.82s` / 体积 `18,989,392 B`、`14` 组测试与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-2c`（收敛剩余 `.rx` 子系统入口并精简 `source.zig`，收口 `[x] EU-2`，[方案](../zx_entry_and_manifest_unification_plan.md#L72)）**：按 `compilation`、`library`、`lint`、`rx`、`package`/`store`/`toolchain`/`sources`、`watch`/`observation` 等正交边界合并关联无状态 `.rx` 入口，精简 [packages/cli/build/source.zig](../../packages/cli/build/source.zig) 散拷贝与 `"packages"` 清单条目（严禁硬塞巨型 `<Switch>`），实测耗时/RSS/体积无回退与 `unref == 0` 后正式勾选 `[x] EU-2`。
2. **后续主线**：`EU-3`（标准 `pkg.yaml` `exports` 替代私有 JSON 清单）→ `EU-4`（退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
