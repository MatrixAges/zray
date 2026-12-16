# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-443.md](waves/wave-443.md)：完成 `[x] GW-5e`——落地三端批量 UDP 反应器与原生 `udp`/实时 `kcp`/`quic` 协议簇及 `<Gateway>` 全 8 协议接入；`smoke`、`test-gateway-reactor 20/20`、`test-gateway 103/103`、四端交叉编译与门禁全绿。

## Next Queue

1. **`GW-5` 收口（GitHub Actions 全协议跨平台测试与压测）**：补充 `gateway-test.yml` / `gateway-bench.yml` 跨协议覆盖，一次性在 Linux / Windows / macOS 跑通测试与 `gateway-bench.yml --mode ceiling`（并发/流水线/连接数爬坡寻顶）并勾选 `[x] GW-5`。
2. **`GW-6`（可选后量子加密覆盖与混合 TLS 1.3 / QUIC PQC，全协议完成后统一跑测试与上限探测压测验收）**。
3. **`CLI-brocli`（通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）** → **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**。
