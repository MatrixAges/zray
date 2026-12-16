# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-455.md](waves/wave-455.md)：完成 `[x] CB-1d` 并收口 `[x] CB-1`（`zxc build` 新增 `--backend=llvm|self-hosted` 覆盖开关并在原生 `x86_64` `debug` 下开放 `-fno-llvm`；新增 `scripts/probe_zig_self_hosted.py` 3 项探针，实证 `aarch64-macos` Zig `0.17.1` `main_exe` 触发 `OOM_GUARD` `2634.2 MB`、`vector_reduce` 报 `CallAbiIterator` 错误、`UNLOCK_AARCH64_FNO_LLVM=no`；`packages/cli` 构建、`test-backend-publish`、`test-standard-cli`/`test-rx-cli`/`test-semantic-lint` `194/194`、`test:rules 49/49` 全绿，并同步纳入 `EU-1..4` 方案更新）。

## Next Queue

1. **`CB-2a`（新建 `packages/simd/` 底座与 4 大向量化核心原语 + 微基准/单测，[方案](../zx_cold_build_10s_simd_backend_plan.md#L163)）**：搭建 `packages/simd/`（`SimdMap` SwissTable 16-way 探测、`SimdScanner` 16B NEON LUT 扫描、`SimdBitSet` 向量化/Roaring 混合位集、`SimdBlake3`，全部带 `comptime` 标量回退以兼容 `-fno-llvm` 且零污染用户态 `packages/std`），校验 `SimdMap >= 3x` 与 `SimdScanner >= 2 GB/s`。
2. **后续主线**：`CB-2b..2e`（`packages/simd` 热路径试点）→ `EU-1` / `GW` 优先接入 → `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
