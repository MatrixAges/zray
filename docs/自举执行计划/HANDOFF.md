# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w434-stage3/bin/zxc-bootstrap` (`12.77 MB`, `13,390,592 B`, `Segment __TEXT=13,185,137 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-447.md](waves/wave-447.md)：完成 `[x] GW-6c` 代码落地与本地全门禁验收（`test-gateway 105/105`、`test-gateway-reactor 27/27`、`smoke_stage1 12.74 MB`、4 目标交叉编译 4/4、`AEGIS-256 11.8 GB/s`）；`GW-6a/6b`（`3cc022f6c`）已过 CI 4/4，最新提交 `fe3fe6b05` 因 GitHub Actions 外部 0s `startup_failure` 暂待 CI 恢复后补跑四端测试与 Benchmark。

## Next Queue

1. **`CLI-brocli`（`B1` → `B4`：通用 CLI 标准库 `std:cli` 与 `zxc` 命令注册重构，[方案](../zx_cli_brocli_plan.md)）**：先执行 `B1`（扩展 `packages/std/modules.json`、编译器与 CLI 支持纯 RX/ZX 源码型 `std:*` 模块 + 实现 `std:cli` 与单测 + 晋升 `stage0`），随后推进 `B2` → `B4`；期间适时复检 GitHub Actions 补跑 `GW-6` 四端测试与 `--mode ceiling` Benchmark。
2. **后续主线**：`CB-1`/`CB-2`（可选性能波）→ `SH-0` → `SH-6`（编译器全仓删 Zig 自举）→ `FS-1`..`FS-5`。
