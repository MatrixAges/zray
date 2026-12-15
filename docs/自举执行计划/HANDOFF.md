# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-430.md](waves/wave-430.md)：完成 `S6a`——迁移 `packages/pkgs`（`1` 个清理）与 `packages/cli` 全部 `29` 个 `.store.rx` / `$store` / `setter` 至 `.state.zx` / `<State>` / `useState`，修复 `--watch` 宿主 `stores.request()` 生命周期；`cli test` PASS、`test-state-runtime` `33/33`、`test-state` PASS、`test-gateway` `90/90`、`test-rx-state-app` `8/8`、`test:rules` `44/44`、Tier 1 `12/12`、`smoke_stage1.py` `wall=9.27s max_rss=335MB`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S6b`（迁移 `packages/test` 存量 `.store.rx` 至 `.state.zx`）**：把 `packages/test` 剩余 `17` 个 `.store.rx` 及关联 `.rx`/`.zx` 测例迁移到 `.state.zx` / `<State>` / `useState`，保持既有行为与断言不变。
2. **`S6c`（移除编译器旧 Store 语法并晋升新 `stage0`）**：删除编译器/文档/门禁中旧 Store 语法并归档 `Store设计.md`，补齐 `calc.zx`（冷/暖/热）与 `boot_cold` 实测，Tier 2 晋升新 `stage0` 并勾选 `[x] S6`。
3. **`GW-2`–`GW-4`（优先接入：[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：`GW-1` 已四端全绿，紧随 `S6` 优先消除现行 `genz` Gateway 5 项瓶颈，并以协议无关通用传输底座（`Reactor(ProtocolHandler)`）接入 `io_uring`/`epoll`、`kqueue`、`RIO`/`IOCP`（HTTP 优先 + 大包零拷贝优化）；随后在 `GW-5` 扩展 `websocket`/`tcp`/`mqtt`/`grpc` 及 `udp`·`kcp`·`quic`，并在 `GW-6` 提供基于 Zig 内置 `std.crypto` 的可选后量子加密（`X25519+ML-KEM` + `ML-DSA` + `AEGIS-256`）。**硬门禁：`GW-2`–`GW-6` 每阶段实现均必须通过 GitHub Actions 跑通 Linux（`io_uring`/`epoll`）与 Windows（`RIO`/`IOCP`）另外两个平台的测试用例和 Benchmark 方可验收收口。**
4. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
5. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
