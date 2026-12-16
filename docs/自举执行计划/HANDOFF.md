# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-475.md](waves/wave-475.md)：推进 `测试聚合器修复` Part 4——修复 `genz` BCE 3 处遗漏、`before.zx`/`zeroes.zx` 自引用 `splice`/`concat` 安全缺陷与编译器 `.value`/`.part` SIMD 元组消去，将 `test-midend-opt` 切至 `addMultiTestRun` 并实现 **23/23 PASS**；`test-slice-views` 6/6、`verify_tier1` 12/12（`397.1s`，烟测 `wall=10.61s` / `max_rss=334MB` / `bin=12.79MB`）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS` 全绿。

## Next Queue

1. **`测试聚合器修复` Part 5（`runtime.zig` 593 套件 & 收口）**：将 `packages/test/build/runtime.zig` 593 套件的 `addConsolidatedTest` 迁为 6 组单模块 `group_root.zig` 并物理删除 `addConsolidatedTest`；同步修复 [todos_self_hosted.md](../../todos_self_hosted.md) 所列其余 5 项既有测试失败项（`manifest_resources`、`test-application-json-gateway`、`test-process-entry`、`url_api_library`、`collections/iterate`），勾选 `[x] 测试聚合器修复`。
2. **后续主线**：`SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
