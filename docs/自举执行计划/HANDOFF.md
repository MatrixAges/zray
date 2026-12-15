# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-424.md](waves/wave-424.md)：完成 `S4b-1`——实现位置隔离局部状态 `useState(initial)` / `useReducer` 与有界容量 `{ key, capacity }` Map-LRU 淘汰（含 `<Call fn>`/`<Call module>` 调用点特化与纯局部 `<Transaction>` 事务回滚），修复 `TypeConstruction` 对象/联合体字段名 UAF 及多模块特化泄漏；`test-state` `99/99`（0 泄漏）、`test-state-runtime` `25/25`、`TIER1_VERIFY=PASS (12/12)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S4b-2`（完成 `S4` 收官，[方案](../zx_state_hooks_plan.md) §2/§3/§15）**：实现局部 `useMemo(fn, deps)` 依赖记忆化、10⁶ 级并发 key 有界淘汰 RSS 平稳压测，验收通过后勾选 `[x] S4`。
2. **`S5` → `S6`**：`Parallel` effect 冲突判定、`createListener`/`useEffect`/`Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx`/`$store`/`setter`。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：参考 Brocli 在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`；`B1` 打通纯 RX/ZX `std:*` 源码模块加载并晋升 `stage0`，为 `FS-1` 铺路），消除 `zxc` 手写静态 usage 与分散参数解析器（不早于 `S4b`/`S5`/`S6` 插队）。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
