# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-425.md](waves/wave-425.md)：完成 `S4b-2` 暨 `[x] S4` 收官——实现位置隔离 `useMemo`（自动推断外部依赖 + 有界 `{ key, capacity }` Map-LRU 记忆化、纯度与类型校验、零拷命中与 `<Transaction>` 回滚）及百万次有界 LRU 淘汰 RSS 平台压测（`live_1m=84,100 B`、`rss=3,194,880 B` 无增长、`evac=142,855`）；`test-state` `104/104`（0 泄漏）、`test-state-runtime` `26/26`、`TIER1_VERIFY=PASS (12/12)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S5`（紧接 `[x] S4` 收官，[方案](../zx_state_hooks_plan.md) §8/§11/§15）**：`Parallel` effect 冲突判定（替代一律禁止 setter）、`createListener` / `useEffect`（提交后执行 + 编译期监听环检测）/ `Emit` 订阅调度、Gateway 宿主接入 `useRequest` / `useSignal` / `useDeadline`、`MAX_READER_SLOTS = 128` 越限报错及 HTTP Gateway 多线程基准。
2. **`S6`**：一次性迁移存量 `.store.rx` / `$store` / `setter`，修订 `AGENTS.md` 与门禁，Tier 2 晋升新 `stage0`。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：参考 Brocli 在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`；`B1` 打通纯 RX/ZX `std:*` 源码模块加载并晋升 `stage0`，为 `FS-1` 铺路），消除 `zxc` 手写静态 usage 与分散参数解析器（不早于 `S4b`/`S5`/`S6` 插队）。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
