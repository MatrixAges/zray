# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-460.md](waves/wave-460.md)：完成 `[x] CB-2e` 并收口 `[x] CB-2`（`SimdBlake3` 对齐 `Options`/`init(.{})`/类型级 `digest_length` 并接入编译器/CLI 缓存与 `cache-identity` 指纹，沉淀面向 `FS-2` 的 SIMD 迁移契约；`6` 份核心清单 `PARITY_EXACT=PASS` 且 `[ownership-audit] total=0`，`smoke_stage1 wall=9.87s / infer=2697ms / 335MB / 12.81MB`，`simd` `Debug`/`ReleaseSafe`、`compiler test-rx`、`cli`、`test-arena`/`test-standard-cli`/`test-rx-cli` 与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`EU-1`（应用入口统一收口为 `.rx`，[方案](../zx_entry_and_manifest_unification_plan.md)）**：`pkg.yaml` `entry` 与 CLI 应用构建/运行仅接受 `.rx`/`.gateway.rx` 并给出清晰迁移诊断，收敛 `cli/compilation` `is_rx` 双轨分流与 `policy.zig` `main.zx` 特例，分类迁移 `packages/test` 应用夹具并同步文档（无需新 `stage0`）。
2. **后续主线**：`EU-2`..`EU-4` / `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
