# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w384-stage3/bin/zxc-bootstrap` (`12.75 MB`, `13,374,192 B`)
- **SHA-256**: `ca1d2ddf06dc291bab9ad101ba5a5844671a45b0995828c3c4dcea4c88e9617c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-384.md](waves/wave-384.md)：全冷三阶段位一致晋升 `w384-stage3`（含 `S0–S2 + S2-多Root`）、修复 `--standard-abi` 与 `watch.zig` Store 生命周期（`smoke=8.14–8.16s/274–275MB`, `boot_cold=109.77s/1,095.9 MiB`, `calc=1.35s/309.6 MiB`, `Tier 2 PASS`）。

## Next Queue

1. **S2 收口（第二波）**：结构化迁移全仓 45 个有副作用 std 函数调用至 `use*` hooks 并移除 std 裸函数导出后再晋升 `stage0`，见 [todos_self_hosted.md](../todos_self_hosted.md) 与 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md)。
2. **S3 推进**：实现 `ref` / `useRef` / `createRef` 并退役非 `std` 的 `opaque` / `mutable_opaque`。
