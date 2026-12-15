# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-432.md](waves/wave-432.md)：完成 `S6c-1`——清零 `packages/test` 最后 `3` 个 `.store.rx`（仓内实存 `0` 个）及库/导入路径/所有权/命令行路径/仓规单测，修复 `check-rx` `.state.zx` 依赖图分流与悬空软链接 `FileNotFound` 诊断；`test-rx-store-paths` `16/16`、`test-rx-attribute-runtime` `6+55`、`test-zx-import-paths` `14/14`、`test-state-runtime` `33/33`、Tier 1 `12/12`（`107.4s`，`smoke` `wall=9.35s max_rss=335MB`）、`test:rules` `44/44`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S6c-2`（移除编译器/CLI/Lint 旧 Store 语法、文档规则收口并晋升新 `stage0`）**：清理剩余内联纯旧语法测试与 `library_publish/rx_rejections.ts:40`，删除编译器/CLI/Lint 中的 `<Store>` / `.store.rx` / `$store` / `setter` / `{ $store }` 语法（保留 `store_paths_test` `.state.zx` 语义校验），更新文档/红线/`audit_wave.py`/`check_repo_rules.py` 门禁并归档 `Store设计.md`，补齐 `calc.zx`（冷/暖/热）与 `boot_cold` 实测，Tier 2 晋升干净 `stage0` 并勾选 `[x] S6`。
2. **`GW-2`–`GW-4`（优先接入：[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：`GW-1` 已四端全绿，紧随 `S6` 优先消除现行 `genz` Gateway 5 项瓶颈，并以协议无关通用传输底座（`Reactor(ProtocolHandler)`）接入 `io_uring`/`epoll`、`kqueue`、`RIO`/`IOCP`（HTTP 优先 + 大包零拷贝优化）；随后在 `GW-5` 扩展 `websocket`/`tcp`/`mqtt`/`grpc` 及 `udp`·`kcp`·`quic`，并在 `GW-6` 提供基于 Zig 内置 `std.crypto` 的可选后量子加密（`X25519+ML-KEM` + `ML-DSA` + `AEGIS-256`）。**验收节奏：测试（`gateway-test.yml`）与压测（`gateway-bench.yml`）分开，本地完成整段实现与交叉编译后，再一次性通过 Actions 跑完 Linux/Windows 测试与 Benchmark。**
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：在 `packages/std/src/cli/` 实现纯 RX/ZX `std:cli`（`B1`–`B4`）。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
