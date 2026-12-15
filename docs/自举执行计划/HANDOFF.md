# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w417-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,603,984 B`, `Segment __TEXT=13,400,304 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `993a9eefbe38aff1ddbdcc9389bc6817f77b3533f9a8454efc246d970d9084a4`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-417.md](waves/wave-417.md)：完成 `S2-rev` 第二波并勾选 `[x] S2-rev`——全仓迁移 `compiler`/`genz`/`cli`/`test` 为 Effect Module 直调并折叠删除 16 个纯 1 行 capability 转发 `.zx` 文件，从 `packages/std/interfaces/**` 删除 9 个无参 `use*` hooks，冷三阶段 bit-exact 不动点 `w417-stage2 == w417-stage3`（`SHA-256=993a9eefbe38aff1ddbdcc9389bc6817f77b3533f9a8454efc246d970d9084a4`，`12.97 MB`，`__TEXT=13,400,304 B`）、4 清单所有权 `total=0`、`test-state` 89/89、`test-state-runtime` 22/22、`test-standard-resources`/`test-process-entry`/`test-gateway`/`test-http` 与 `TIER1_VERIFY=PASS (12/12, 324.7s)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S4`（立即进入 Plan Mode 设计并执行）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) 在现有三纪元回收（`promote_T` / `evacuate_T`）基础上实现 slice 独立记账与疏散、位置局部状态 `useState(initial)` / `useReducer` / `useMemo`（`{ key, capacity }` LRU）及 10⁶ 次更新 RSS 平台基准验证。
2. **S5 → S6**：`Parallel` 按 effect 行判定冲突、`createListener` / `useEffect` / `Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx` / `$store` / `setter` 并修订红线。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
