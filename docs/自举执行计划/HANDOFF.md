# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-429.md](waves/wave-429.md)：完成 `S5c` 并收官 `[x] S5`——实现 `useRequest` / `useSignal` / `useDeadline`（含 `std.Io` 代理无 TLS 透传、`clock.sleepMs` & `http.request` 取消/截止时间截断、Gateway `<Gateway/Route timeout_ms>` 与 `504` 响应、socket EOF 断连取消与 CLI `SIGTERM` 感知、及 `<Provider>` 支持）；`test-state` `119/119`、`test-state-runtime` `33/33`、`test-gateway` `9/9 + 90/90`、`test-rx-state-app` `8/8`、`test-standard-resources` `268/268`、`test:rules` `44/44`、Tier 1 `12/12`、`smoke_stage1.py` `wall=9.45s max_rss=335MB`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S6`（[方案](../zx_state_hooks_plan.md) §15）**：一次性迁移存量 47 个 `.store.rx` 与全部 `$store` / `setter`，删除旧 Store 语法并同步更新 `AGENTS.md` / 门禁 / 规范文档，Tier 2 晋升新 `stage0` 并补齐 `calc.zx`（冷/暖/热）与 `boot_cold` 实测指标。
2. **`GW-2`–`GW-4`（优先接入：[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：`GW-1` 已四端全绿，紧随 `S6` 优先消除现行 `genz` Gateway 5 项瓶颈，并以协议无关通用传输底座（`Reactor(ProtocolHandler)`）接入 `io_uring`/`epoll`、`kqueue`、`RIO`/`IOCP`（HTTP 优先 + 大包零拷贝优化）；随后在 `GW-5` 扩展 `websocket`/`tcp`/`mqtt`/`grpc` 及 `udp`·`kcp`·`quic`，并在 `GW-6` 提供基于 Zig 内置 `std.crypto` 的可选后量子加密（`X25519+ML-KEM` + `ML-DSA` + `AEGIS-256`）。**硬门禁：`GW-2`–`GW-6` 每阶段实现均必须通过 GitHub Actions 跑通 Linux（`io_uring`/`epoll`）与 Windows（`RIO`/`IOCP`）另外两个平台的测试用例和 Benchmark 方可验收收口。**
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
