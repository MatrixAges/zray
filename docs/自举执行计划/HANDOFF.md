# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-472.md](waves/wave-472.md)：推进 `测试聚合器修复` Part 1——22 组测试套件切为 Zig 0.17 单模块真实直跑并修复暴露的 4 项编译器/标准库真缺陷（`facade.zig` 联合分组解包、`record.zx` 零复制属主路径、`validate.zig` 栈缓冲零分配、`querystring/root.zig` 值传递）与 7 份 Zig 0.17 测试 API 漂移，`test-arena (ReleaseSafe)` 从 `84.2s` 降至 `3.5s`（8/8 通过），`verify_tier1` 12/12（`382.8s`）、烟测 `wall=10.06s` / `max_rss=330MB` / `bin=12.79MB`、`test:rules` `49/49`、`REPO_RULES=PASS`、`unref=0` 全绿。

## Next Queue

1. **`测试聚合器修复` Part 2**：接续修复并切入真实执行的剩余套件——`test-midend-opt`（格式规范与过时用例对齐）、`test-backend-protocol`（`protocol.decode` 迁移）、9 项 `incremental` 套件与 6 份辅助构筑文件（`function_effects`/`detached_reader`/`evaluation_order`/`function_analysis_runtime`/`immutable_list`/`object_shorthand`）。
2. **`测试聚合器修复` Part 3**：将 `packages/test/build/runtime.zig` 593 套件的 `addConsolidatedTest` 迁为单模块 `group_root.zig`，完成并修复 [todos_self_hosted.md](../../todos_self_hosted.md) 所列其余 6 项既有测试项并勾选 `[x] 测试聚合器修复`。
3. **后续主线**：`SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
