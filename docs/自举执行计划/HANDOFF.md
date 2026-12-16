# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w454-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,928 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `8eca2473667d3141901936c3adc2214aab954a66a1b1a89ed84ea28b6d7bbdb9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-457.md](waves/wave-457.md)：完成 `[x] CB-2b`（`SimdScanner.isAsciiOnly` 接入 `core/src/utf8.zig`；`std/src/bytes/{fast,find}.zig` 与 `bytes.zig` 升级为 16B ARM64 NEON `shrn` 扫描、`findScalar` 与非 LLVM 标量回退且保持 `packages/std` 零外部依赖；`compiler/src/rx/syntax/{until,starts,comment,whitespace}.zx` 迁至 `std:bytes` 消除 4 处逐字节循环；`smoke_stage1 wall=9.98s / infer=2715ms / 334MB / 12.79MB`，`test-standard-runtime`/`test-rx-text`/`test-standard-cli`/`test-rx-cli`/`test-bytes-index` 与 `test:rules 49/49` 全绿）。

## Next Queue

1. **`CB-2c`（试点 2 — `SimdMap` 接入 `BytesIndex` / `U64Map` / `TypeTable` 去重与语义缓存查找，[方案](../zx_cold_build_10s_simd_backend_plan.md#L196)）**：实测 `main.json` `infer` 降耗、峰值 RSS 无退化且 6 清单输出与 `stage0` **逐字节完全一致（`PARITY_EXACT`）**。
2. **后续主线**：`CB-2d`（`SimdBitSet` 接入 `genz` `05a`/`05c`）→ `CB-2e`（`SimdBlake3` 接入指纹与缓存 + `FS-2` 契约）→ `EU-1` / `GW` → `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
