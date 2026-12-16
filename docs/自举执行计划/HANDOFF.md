# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-456.md](waves/wave-456.md)：完成 `[x] CB-2a`（新建 `packages/simd/` 底座与 `SimdMap`/`SimdScanner`/`SimdBitSet`/`DenseBitSet`/`SimdBlake3`，全带 `comptime` 标量回退；`Debug`/`ReleaseSafe` 单测零泄漏通过，`ReleaseFast` 实测 `SimdScanner 7.16–76.00 GB/s`、`SimdMap 14.45–14.68 ns/op (2.07x–2.52x)`、`DenseBitSet 1.98x`、`SimdBlake3 2.27 GB/s`；`test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`）。

## Next Queue

1. **`CB-2b`（试点 1 — `SimdScanner` 接入 `std/src/bytes/{fast,find}.zig`、`core/src/utf8.zig` 及词法/XML 扫描热路径，[方案](../zx_cold_build_10s_simd_backend_plan.md#L195)）**：在 `packages/{std,core,compiler}` 局部试点接入 `SimdScanner`（严禁向用户态暴露 `mutable_opaque`），实测 `main.json` 前端 `01`/`02a` 耗时降耗及 `test-standard-runtime` / `test-rx-text` 全绿。
2. **后续主线**：`CB-2c..2e`（`SimdMap` / `SimdBitSet` / `SimdBlake3` 热路径试点）→ `EU-1` / `GW` 优先接入 → `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
