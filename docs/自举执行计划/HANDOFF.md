# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-437.md](waves/wave-437.md)：完成 `[x] GW-3`——正式将 `packages/genz/src/analysis/gateway/` 接入 `zxc_standard.gateway.serveHttp` 跨平台反应器并整片移除旧阻塞循环与 HTTP/1.1 代码生成，同步修复 `packages/test` 分片构建与官方 Zig 归档缓存；`test-gateway 90/90`、`test-state-runtime 33/33`（`S5a 7,524 rps`）、四端交叉编译（macOS `544,976 B`）与 Tier 1 `12/12` 全绿（`test-verification` `2.0s`），`smoke` `12.74 MB`（`__TEXT=13,149,421 B`）、`test:rules 45/45`、`unref=0`、`AUDIT=PASS`。

## Next Queue

1. **`GW-4`（[Gateway 跨平台反应器方案](../zx_http_gateway_reactor_plan.md)）**：`GW-2`–`GW-3` HTTP 全量实现已收口，下一步触发 GitHub Actions `.github/workflows/gateway-{test,bench}.yml` 在 Linux（`io_uring`/`epoll`）、Windows（`RIO`/`IOCP`）和 macOS 上对正式 `zray` Gateway 编译产物跑通全套测试与三档 Benchmark。
2. **`GW-5` & `GW-6`（全协议扩展与可选混合 PQC）**：基于同一原生事件反应器扩展 `websocket`/`tcp`/`mqtt`/`grpc`/`udp`/`kcp`/`quic` 与可选后量子加密信封/TLS 1.3。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）** → **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**。
