# Wave 518：三容器 `CRoaring` 纯 Zig 原型与并发矩阵基准（`ST-9a` 完成）

**结论**：对照 [plan-518.md](../plans/plan-518.md) 在 `zsimd` 落地独立纯 Zig 3 容器（`Array` / `Bitmap` / `Run`）`CRoaring` 位图引擎与 `ScalarBitSet` 稠密标量基线，覆盖完整 3×3 容器组合、边界晋升/合并及 500 组随机模糊 100% 对拍，隔离基准全项达标量基线 **1.43x–30.24x** 加速并实现稀疏 **31.51x**、连续区间 **409.60x** 内存压缩；`todos_self_hosted.md` 暂保持 `[ ] ST-9` 待下一步 `ST-9b` 接入 `packages/simd` 后勾选。

- **Stage0 & Rules**：沿用 `w500-stage3`（本批仅更新 `zsimd` 独立参考库与文档，未改编译器与 `std`）；`REPO_RULES=PASS`、`AUDIT=PASS`。
- **Verify**：`zsimd` `Debug` 与 `ReleaseFast` 全测通过（含 3×3 矩阵、4096↔4097 跃迁与 500 组 PRNG 模糊零泄漏）；`x86_64-linux-gnu` 与 `x86_64_v3` 交叉编译通过；`objdump` 确认 ARM64 `cnt.16b`+`add.16b` 与 AVX2 `vpand`+`vpshufb`+`vpaddb`。
- **Benchmarks（隔离 `--only-roaring`，2M 域）**：`dense_or/and` `38.17`/`38.07 GB/s`（**3.45x/2.73x**）、`sparse_and/or` `56.16`/`61.77 GB/s`（**4.02x/5.52x**）、`sparse_dense_and` `95.60 GB/s`（**6.97x**）、`runs_or/and` `336.61`/`347.77 GB/s`（**30.24x/25.03x**，仅 `640 B`）、`and_card` `86.54 GB/s`（**2.91x**）。
- **Diff**：新增 [roaring.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/roaring.zig) 与 [roaring_test.zig](../../../skills/simd-toolchain-benchmark/zsimd/tests/roaring_test.zig)，扩展 [root.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/root.zig)、[build.zig](../../../skills/simd-toolchain-benchmark/zsimd/build.zig) 及 [main.zig](../../../skills/simd-toolchain-benchmark/zsimd/bench/main.zig)（支持 `--only-roaring`），同步更新 `plan-518.md` 与 `HANDOFF.md`。
