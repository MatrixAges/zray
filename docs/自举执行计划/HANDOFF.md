# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-464.md](waves/wave-464.md)：完成 `EU-2a` 小范围试点（[packages/cli/build/source.json](../../packages/cli/build/source.json) 入口由 `150 -> 100`，删除 `32` 个零 Zig 调用冗余入口 + 合并 `cli_constants` + 试点 `watch_exports` 多导出 `.zx` 聚合，体积 `18,989,344 B` `+0 B`，`12` 组测试与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-2b`（扩面收敛 `packages/cli/build/source.json` 剩余 `100` 个入口并精简 `source.zig`，收口 `EU-2`，[方案](../zx_entry_and_manifest_unification_plan.md#L72)）**：沿用经 `EU-2a` 验证的多导出 `.zx` 桶 + `.rx` 子系统边界（按 `package`/`library`/`compilation`/`lint`/`rx`/`sources`/`toolchain` 等正交分组），将剩余碎片入口收敛至 ~20–25 个目标粒度并精简 [packages/cli/build/source.zig](../../packages/cli/build/source.zig)，实测构建耗时/体积/RSS 无回退与 `unref == 0`。
2. **后续主线**：`EU-3`（标准 `pkg.yaml` `exports` 替代私有 JSON 清单）→ `EU-4`（退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
