# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-428.md](waves/wave-428.md)：完成 `S5b-2`——实现 `createListener` / `<Emit>` / `useEmit` 事件与动作订阅调度、Kahn 编译期监听环路检测、CLI `*.listener.zx` 自动发现及事务提交后置 Outbox 协同（含 `useEffect` 捕获排除与回滚丢弃）；`test-state` `114/114`、`test-state-runtime` `31/31`（含 `S5b-2` Node & CLI E2E）、`test-gateway` `9/9 + 90/90`、`test-rx-state-app` `8/8`、`test:rules` `44/44`、Tier 1 `12/12`、`smoke_stage1.py` `wall=9.38s max_rss=333MB`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S5c`（[方案](../zx_state_hooks_plan.md) §8/§15）**：实现 Gateway 请求动态上下文 `useRequest` / `useSignal` / `useDeadline`（含取消与超时透传）并验收收官，完成后勾选 [todos_self_hosted.md](../todos_self_hosted.md) `[x] S5`。
2. **`S6`**：一次性迁移存量 `.store.rx` / `$store` / `setter`，修订 `AGENTS.md` 与门禁，Tier 2 晋升新 `stage0`。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
