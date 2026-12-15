# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-435.md](waves/wave-435.md)：完成 `[x] GW-2`——消除 `genz` Gateway 主循环每请求 `setsockopt`、连接重建、反复创建/销毁请求 Arena 与强制分块响应瓶颈，并将全响应统一至连接复用 Arena 支撑的定长 `Content-Length` 直写路径；`test-gateway 90/90`、`test-state-runtime 33/33`、四平台交叉编译、Tier 1 `12/12`（`254.8s`，`smoke wall=9.24s max_rss=333MB bin=12.77MB`）、`test:rules 44/44`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`GW-3`–`GW-4`（优先接入：[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：`GW-1` 与 `GW-2` 已完成，紧接着在 `packages/std/` 与 `packages/genz/src/analysis/gateway/` 抽象并接入协议无关通用传输反应堆 `Reactor(comptime ProtocolHandler)`（复用 `io_uring`/`epoll`、`kqueue`、`RIO`/`IOCP` + `ChunkedConnPool` + `WorkerScratch` 及双大包专项优化），先挂 `http` 适配器跑通本地 + 三端交叉编译与 `test-gateway`（`GW-3`），随后一次性触发 Actions 全套测试与 Benchmark（`GW-4`）；再推进 `GW-5`（`websocket`/`tcp`/`mqtt`/`grpc`/`udp`/`kcp`/`quic`）与 `GW-6`（`std.crypto` 可选 PQC）。
2. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
