# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-426.md](waves/wave-426.md)：完成 `S5a`——按分片精确判定 `<Parallel>` 冲突与 `>128` 分支报错、线程安全 `dirty[i]` 刷新与局部 `commit_scratch` 隔离、`MAX_READER_SLOTS=128` 越限 `error.TooManyReaderSlots`/Gateway `503`、打通 `.state.zx` HTTP Gateway 链接/Arena/映射转发，并实测多线程状态（`1T=73.7M/s`, `4T=16.3M/s`, `8T=23.8M/s`）与 HTTP Gateway（`8,287 rps`，评估后跳过 flat combining）；`test-state` `107/107`、`test-state-runtime` `27/27`、`test-gateway` `9/9 + 90/90`、`TIER1_VERIFY=PASS (12/12, 102.5s)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S5b`（[方案](../zx_state_hooks_plan.md) §8/§11/§15）**：实现 `useEffect`（依赖变更判断 + cleanup + 提交后执行）、`createListener` / `<Emit>` / `useEmit` 事件驱动订阅调度与编译期监听环路检测，并补齐单测与运行期 E2E。
2. **`S5c`（[方案](../zx_state_hooks_plan.md) §8/§15）**：实现 Gateway 请求动态上下文 `useRequest` / `useSignal` / `useDeadline`（含取消与超时透传）并验收收官，完成后勾选 [todos_self_hosted.md](../todos_self_hosted.md) `[x] S5`。
3. **`S6`**：一次性迁移存量 `.store.rx` / `$store` / `setter`，修订 `AGENTS.md` 与门禁，Tier 2 晋升新 `stage0`。
4. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
5. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
