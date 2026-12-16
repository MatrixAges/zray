# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-474.md](waves/wave-474.md)：推进 `测试聚合器修复` Part 3——`test-backend-protocol`（对接真实 `backend_frames_decode`，43/43）、`test-detached-reader`（156/156）与 `evaluation-order`/`immutable-list`/`object-shorthand` 共 5 组套件切至单模块直跑并全部通过（396/396 步），`verify_tier1` 12/12（`194.8s`，烟测 `wall=9.39s` / `max_rss=334MB` / `bin=12.79MB`）、`test:rules` `49/49`、`REPO_RULES=PASS`、`unref=0` 全绿；`test-midend-opt` 暴露 `genz` BCE/SIMD 回归，拆至下波专修。

## Next Queue

1. **`测试聚合器修复` Part 4（`genz` BCE/SIMD 修复 + `test-midend-opt`）**：修复 `packages/genz/src/analysis/bounds/` 边界消除退化（`extract.zx` 解包 `ExpressionKind.Scope`、`check.zx` 解析常量列表别名、`non-empty` 分支证明）与 SIMD/原地降级问题，并将 `test-midend-opt` 4 个子模块切入 `addMultiTestRun` 验证通过（涉及 `packages/genz` 视需要走 Tier 2 晋升新 `stage0`）。
2. **`测试聚合器修复` Part 5（`runtime.zig` 593 套件 & 收口）**：将 `packages/test/build/runtime.zig` 593 套件的 `addConsolidatedTest` 迁为 6 组单模块 `group_root.zig` 并物理删除 `addConsolidatedTest`，同步修复 [todos_self_hosted.md](../../todos_self_hosted.md) 所列其余 5 项既有测试失败项（`manifest_resources`、`test-application-json-gateway`、`test-process-entry`、`url_api_library`、`collections/iterate`）并勾选 `[x] 测试聚合器修复`。
3. **后续主线**：`SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
