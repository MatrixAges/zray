# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-434.md](waves/wave-434.md)：完成 `S6c-3` 收口与 `[x] S6`——归档 `Store设计.md`、更新全仓规则/文档/门禁并执行全冷三阶段自编译晋升 `w434-stage3` 为新固定 `stage0`（`12.77 MB`，比特一致，`boot_cold=85.07s / 1137.7 MiB`），补齐 `calc.zx` 冷/暖/热基准（`cold=5.00s` / `b1=4.19s` / `warm=0.66s` / `hot=10.8ms`），Tier 1 `12/12`、`test-state` `119/119`、`test-state-runtime` `33/33`、`test-rx-text` `91/91`、`test-rx-inference` `128/128`、`test:rules` `44/44` 全过。

## Next Queue

1. **`GW-2`–`GW-4`（优先接入：[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：`GW-1` 已四端全绿，紧随 `S6` 优先消除现行 `genz` Gateway 5 项瓶颈，并以协议无关通用传输底座（`Reactor(ProtocolHandler)`）接入 `io_uring`/`epoll`、`kqueue`、`RIO`/`IOCP`（HTTP 优先 + 大包零拷贝优化）；随后在 `GW-5` 扩展 `websocket`/`tcp`/`mqtt`/`grpc` 及 `udp`·`kcp`·`quic`，并在 `GW-6` 提供基于 Zig 内置 `std.crypto` 的可选后量子加密（`X25519+ML-KEM` + `ML-DSA` + `AEGIS-256`）。**验收节奏：测试（`gateway-test.yml`）与压测（`gateway-bench.yml`）分开，本地完成整段实现与交叉编译后，再一次性通过 Actions 跑完 Linux/Windows 测试与 Benchmark。**
2. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
