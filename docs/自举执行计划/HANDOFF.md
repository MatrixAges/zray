# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-446.md](waves/wave-446.md)：完成 `[x] GW-6b`——落地协议无关量子加密信封 `ProtocolOverlay` 与 `PqcClient`（兼容全 8 协议、双模式 `REKEY`、真实 HTTP/TCP/UDP 套接字端到端验证通过），`test-gateway-reactor 25/25` 与四目标交叉编译 4/4 通过。

## Next Queue

1. **`GW-6c`（传输层标准混合后量子 TLS 1.3 / QUIC 与 `<Gateway security=...>` 集成 + 4 端 CI 验证）**：扩展 `<Gateway>` `security="none|pqc_envelope|tls_pqc_hybrid"` 编译期透传，对接标准 `TLS 1.3 (X25519MLKEM768)` 与 PQC-QUIC 数据报加密，完成后一次性跑 GitHub Actions 4 端 PQC 测试与 Benchmark（`--mode ceiling` + 加解密吞吐/握手延迟）。
2. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）** → **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**。
