# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-463.md](waves/wave-463.md)：完成 `[x] EU-1b-2` 并收口 `[x] EU-1`（`cli/compilation/entry.rx` 正式拒绝非 `.rx` 入口的应用构建并提示迁移方案，保留 `--mode lib` 与检查/格式化；完成 Batch B 应用测试与文档迁移，`18` 组测试套件、`protocol_test.ts` 28/28 与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-2`（收敛 `packages/cli/build/source.json` 150 个碎片入口，[方案](../zx_entry_and_manifest_unification_plan.md#L72)）**：先做小范围子系统试点（按 `arguments` / `compilation` / `watch` / `package` / `library` / `lint` / `rx` 等高内聚边界，将 `.rx` 门面 + 极少量纯常量/聚合 `.zx` 收口，精简 `cli/build/source.zig` 零散拷贝），实测构建耗时、峰值 RSS、产物体积无回退且 `unref == 0` 后扩面完成全部收敛（零新增 Zig）。
2. **后续主线**：`EU-3`（标准 `pkg.yaml` `exports` 替代私有 JSON 清单）→ `EU-4`（退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
