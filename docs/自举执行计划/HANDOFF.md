# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-436.md](waves/wave-436.md)：完成 `GW-3a`——在 `packages/std/src/gateway/` 实现协议无关跨平台事件反应器 `Reactor(comptime Handler)`、`ChunkedConnPool`/`WorkerScratch`、RFC 9112 `Http1Handler` 及 Linux/Unix 散列写出与 Windows `RIO` 128 KB 懒大槽双大包优化；`test-gateway-reactor 5/5`（`ReleaseSafe`+`ReleaseSmall` 零泄漏）、`test-gateway 90/90`、四端交叉编译、Tier 1 `12/12`（`167.8s`，`smoke wall=9.29s max_rss=333MB bin=12.77MB`）、`test:rules 44/44`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`GW-3b` & `GW-4`（优先接入：[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：将 `packages/genz/src/analysis/gateway/` 正式接入 `zxc_standard.gateway.serveHttp` 反应器（完整兼容 `useRequest` / `useSignal` / `useDeadline` 与 `State` 并发快照读写并消除旧每连接阻塞循环），跑通全量 `test-gateway`、`test-state-runtime` 与 Tier 1（`GW-3b`），随后一次性触发 GitHub Actions `.github/workflows/gateway-{test,bench}.yml` 跑通三端测试与三档 Benchmark（`GW-4`）；再推进 `GW-5` 与 `GW-6`。
2. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
