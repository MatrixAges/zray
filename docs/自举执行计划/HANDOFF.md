# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB`)
- **SHA-256**: `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-382.md](waves/wave-382.md)：缓存清理（`-7.52 GiB`）+ `state_hooks`/`prepare`/`ahead` 纯 Zig 瘦身（`PROD_ZIG NET=-175L`, `bin=12.74 MB`, `smoke=8.47s/276MB`, `boot_cold=113.33s/1106.7 MiB`, `Tier 1 12/12 PASS`）。

## Next Queue

1. **S2-多Root-b2**：完成跨 Root `<Transaction>` 与 `<Parallel>` 并行不交集校验收尾，见 [todos_self_hosted.md](../todos_self_hosted.md) 与 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md)。
2. **S2 收口晋升**：全量自举 3 阶段（`stage2 == stage3`）+ Tier 2 验收通过后刷新 pinned `stage0`。
