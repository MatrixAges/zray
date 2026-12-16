# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-runner` 先写 `/tmp` 提示词单行派发、禁止轮询）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-477.md](waves/wave-477.md)：完成 `测试聚合器修复` Part 6 并勾选 `[x]`——修复 `std/gateway/{backend_kqueue,backend_linux}` >8 KB 请求提前置 `peer_eof` 与 `ahead.zig` 并行分配器竞态，对齐 `manifest_resources`/`url_api`（`6,193+6,193`）/`process_entry`（46/46）/`iterate`/`iterate_calls`/`primitive_libraries`；`rx-parallel-inference` 106/106、`verify_tier1` 12/12（`367.8s`，烟测 `wall=9.96s` / `max_rss=335MB` / `bin=12.79MB`）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`SH-Phase 0`（Zig → RX/ZX 自举盘点与 `genz`/`compiler` 首批可退役 `.zig` 目标确认）**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与 [自举执行计划总览](../README.md) 对照当前 ~30,000 L 存量 `.zig`，先小步试点端到端迁出并物理删除可独立退役的 `.zig` 业务文件，通过 `--wave-gate`（`PROD_ZIG_NET <= -150`、`DELETED_PROD_ZIG >= 2`、`POW=PASS`）。
2. **后续主线**：`SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
