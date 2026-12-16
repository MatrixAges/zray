# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` 转发壳先写 `/tmp` 提示词单行派发、禁止轮询）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-476.md](waves/wave-476.md)：完成 `测试聚合器修复` Part 5——将 `packages/test/build/runtime.zig` 6 组 537 套（84,825 用例）迁为 `group_root.zig` 单模块直跑并物理删除 `addConsolidatedTest`，顺藤修复 `genz` 单字段结构体拆箱后循环消费漏消字段缺陷及浮点夹具/8 份陈旧测例；`runtime` **537/537 PASS**、`verify_tier1` 12/12（`357.8s`，烟测 `wall=9.93s` / `max_rss=334MB` / `bin=12.79MB`）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`测试聚合器修复` Part 6（收口并勾选 `[x]`）**：修复 [todos_self_hosted.md](../../todos_self_hosted.md) 所列剩余 7 项既有失败（`test-rx-parallel-inference` OOM 双释放、`test-package-manifest-resources`、`test-application-json-gateway`、`test-process-entry`、`test-url-api-library`/`native` 与 `collections/iterate` + `iterate_calls` `iteration_value` `ownership-conflict`），全部验证通过后勾选 `[x] 测试聚合器修复`。
2. **后续主线**：`SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
