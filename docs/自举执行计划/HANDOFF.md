# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-386.md](waves/wave-386.md)：S2 第二波-b 全冷三阶段位一致晋升 `w386-stage3`（固化移除 45 项裸有副作用 `std:*` 导出、`smoke=8.16–8.18s/275–276MB`、`boot_cold=110.57s/1095.5 MiB`、`Tier 2 PASS`，已勾选 `[x] S2 收口`）。

## Next Queue

1. **S3 推进**：实现 `ref` 声明（owned/borrowed、dispose、sync）、`useRef` / `createRef` 与宿主注入 borrowed ref，并退役非 `std` 的 `opaque` / `mutable_opaque` 关键字，见 [todos_self_hosted.md](../todos_self_hosted.md) 与 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md)。
2. **S4 推进**：在三纪元回收基础上按 slice 独立记账疏散，并实现位置局部状态 `useState(initial)` / `useReducer` / `useMemo`。
