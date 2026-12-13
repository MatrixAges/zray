# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB`)
- **SHA-256**: `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-381.md](waves/wave-381.md)：去双遍所有权审计 + 非自举网关拆离（`bin=12.74 MB`, `smoke=8.54s/276MB`, `Tier 1 12/12 PASS`）。

## Next Queue

1. **Wave 382**：按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 完成剩余 W376–W379 纯 Zig 瘦身（目标是压回 `zxc-bootstrap < 12.40 MB` 与冷 RSS 改善）。
2. **S2-多Root-b2**：见 [todos_self_hosted.md](../todos_self_hosted.md) 与 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md)。
3. **S2 收口晋升**：全量自举 3 阶段（`stage2 == stage3`）+ Tier 2 验收通过后刷新 pinned `stage0`。
