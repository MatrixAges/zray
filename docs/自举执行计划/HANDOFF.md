# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-445.md](waves/wave-445.md)：完成 `[x] GW-6a`——落地纯 Zig 后量子密码底座 `packages/std/src/gateway/pqc.zig`（`X25519+ML-KEM-768/1024`、`ML-DSA-65/87`、`AEGIS-256`/`AES-256-GCM` 就地零拷贝 + `rekey` + 防重放窗），`test-gateway-reactor 23/23`、四目标交叉编译 4/4 通过，`AEGIS-256` 吞吐达 `10.95 GB/s`。

## Next Queue

1. **`GW-6` 后续（`GW-6b` → `GW-6c`）**：接下来实现 `GW-6b`（协议无关上层端到端量子加密信封 `ProtocolOverlay`，兼容全部 8 协议并支持自动 `REKEY`）→ `GW-6c`（声明式 `<Gateway security="none|pqc_envelope|tls_pqc_hybrid">` 与标准混合 `TLS 1.3 X25519MLKEM768` / PQC-QUIC），整段完成后一次性跑 4 端 CI 测试与 Benchmark。
2. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）** → **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**。
