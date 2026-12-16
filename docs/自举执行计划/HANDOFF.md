# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-438.md](waves/wave-438.md)：完成 `[x] GW-4`——`Gateway Cross-Platform Tests`（`run 49686753833`）在 Linux x64/ARM64、Windows x64（`RIO`/`IOCP` 含干净停机）与 macOS ARM64 `4/4 PASS`；`Gateway Cross-Platform Benchmarks`（`run 49681208804`）三端三档 `0` 错误且低 RSS（`linux-x64` Pipe16 `3.28M` RPS、`Large` `3.81 MB`，`linux-arm64` `2.79M` RPS、`3.73 MB`，`windows-x64` `89.6k` Micro / `71.0k` Biz）；本地 Apple M6 正式 `<Gateway>` Pipe16 `3.665M` RPS（`10.56 MB`，`5.54x` `zig_std`）。

## Next Queue

1. **`GW-5`（基于同一原生事件反应器的全协议扩展）**：依次落地 `GW-5a`（`websocket` RFC 6455）→ `GW-5b`（`tcp` 零拷贝字节流）→ `GW-5c`（`mqtt`）→ `GW-5d`（`grpc`/HTTP2）→ `GW-5e`（`udp`/`kcp`/`quic` 三端批量数据报），整段完成后统一跑跨平台测试与基准。
2. **`GW-6`（可选后量子加密覆盖与混合 TLS 1.3 / QUIC PQC，全协议完成后统一验收）**。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）** → **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**。
