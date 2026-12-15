# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-427.md](waves/wave-427.md)：完成 `S5b-1`——实现 `useEffect(fn)` 事务后置 Outbox（捕获 `__ZxEffEnv`、事务内 FIFO 入队/嵌套回滚丢弃/提交后同步 drain 执行 `State`/`useRef`/`std:fs` 副作用）并修复 Zig 0.17.1 指针常量属性、已指针 env 传参与局部 `useRef` 复合赋值解糖；`test-state` `109/109`、`test-state-runtime` `29/29`（含 `S5b-1` Node & CLI E2E）、`test-gateway` `9/9 + 90/90`、`test-rx-state-app` `8/8`、`TIER1_VERIFY=PASS (12/12)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S5b-2`（[方案](../zx_state_hooks_plan.md) §8/§11/§15）**：实现 `createListener` / `<Emit>` / `useEmit` 事件驱动订阅调度与编译期监听环路检测，并补齐单测与运行期 E2E。
2. **`S5c`（[方案](../zx_state_hooks_plan.md) §8/§15）**：实现 Gateway 请求动态上下文 `useRequest` / `useSignal` / `useDeadline`（含取消与超时透传）并验收收官，完成后勾选 [todos_self_hosted.md](../todos_self_hosted.md) `[x] S5`。
3. **`S6`**：一次性迁移存量 `.store.rx` / `$store` / `setter`，修订 `AGENTS.md` 与门禁，Tier 2 晋升新 `stage0`。
4. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
5. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
