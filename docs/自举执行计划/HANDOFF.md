# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w384-stage3/bin/zxc-bootstrap` (`12.75 MB`, `13,374,192 B`)
- **SHA-256**: `ca1d2ddf06dc291bab9ad101ba5a5844671a45b0995828c3c4dcea4c88e9617c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-385.md](waves/wave-385.md)：S2 第二波-a 全仓 `use*` capability hooks 迁移与移除 `std` 45 项裸有副作用导出（`smoke=8.06s/275MB`, `bin=12.72 MB`, `Tier 1 12/12 PASS`, `test-standard-resources/process-entry/gateway/state PASS`）。

## Next Queue

1. **S2 收口（第二波-b：clean-cache 三阶段 `stage0` 晋升）**：基于 `HEAD` 跑全冷三阶段固定点自编译（固化不含 45 项裸有副作用导出的新 `stage0`），完成 Tier 2 + `calc.zx` + 6 清单零差异后勾选 [todos_self_hosted.md](../todos_self_hosted.md) 中 `S2 收口`，并释放旧 `w384-stage3` 缓存。
2. **S3 推进**：实现 `ref` / `useRef` / `createRef` 并退役非 `std` 的 `opaque` / `mutable_opaque`。
