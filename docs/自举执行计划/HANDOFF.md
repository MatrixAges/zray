# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-454.md](waves/wave-454.md)：完成 `[x] CB-1c`（解除 `zxc_bootstrap_host`/`zxc_host` 对生成分区的串行依赖与重复归档，`standard`/`string`/`host-metadata` 透传剥离标志，`packages/genz` 落地类型擦除 `zx.reserveExclusiveRaw` 缩减 `-133 KB`；`boot_cold=94.98s / 1,118.8 MiB` at `N=4`，`N=8` 实测 `83.64s / 1,017.4 MiB / 13.19 MB`；三阶段 SHA-256 不动点验证并晋升 `w454-stage3` `12.79 MB`，全套编译器/CLI/`packages/test`/`test:rules 45/45` 全绿，并同步 `codex-executor` `gpt-6.3-astra` `medium` 配置）。

## Next Queue

1. **`CB-1d`（`x86_64` 原生 `--optimize debug` 开放 `-fno-llvm` + `scripts/probe_zig_self_hosted.py`，[方案](../zx_cold_build_10s_simd_backend_plan.md#L154)）**：在 CLI 构建参数生成层增加 `--backend=llvm|self-hosted` 回退并开放 `x86_64` 原生 `debug` `-fno-llvm` 快速通道；新增 `scripts/probe_zig_self_hosted.py` 检测本机 Zig 对 `main()`、`@Vector/@reduce`、`std.hash` 的自托管编译支持。
2. **后续主线**：`CB-2`（`packages/simd`：`SimdMap` / `SimdScanner` / `SimdBitSet` / `SimdBlake3`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5`。
