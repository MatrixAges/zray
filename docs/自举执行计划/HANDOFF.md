# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-441.md](waves/wave-441.md)：完成 `[x] GW-5c`——在同一 `Reactor` 上实现 MQTT 3.1.1/5.0 处理器与 `<Gateway protocol="mqtt">`；`smoke`、`test-gateway-reactor`、`test-gateway 98/98`、四端交叉编译、10k 长连接保活（`518 ms` / `166.70 MB` RSS）与门禁全绿。

## Next Queue

1. **`GW-5` 后续协议扩展**：依次落地 `GW-5d`（`grpc`/HTTP2）→ `GW-5e`（`udp`/`kcp`/`quic` 三端批量数据报），整段完成后统一跑跨平台测试与基准。
2. **`GW-6`（可选后量子加密覆盖与混合 TLS 1.3 / QUIC PQC，全协议完成后统一验收）**。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）** → **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**。
