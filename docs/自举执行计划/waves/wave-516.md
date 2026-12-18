# Wave 516：`simdcsv` 纯 Zig 原型验证与 RFC 4180 基准测试（`ST-8a` 完成）

**结论**：对照 [plan-516.md](../plans/plan-516.md) 在 `zsimd` 落地两阶段 64 字节 `simdcsv`（引号奇偶前缀异或 + 结构逗号/LF/独立 CR 位图索引 + 零拷贝/按需转义 RFC 4180 解析）与独立字节标量基线，全量边界及 600 组随机模糊对拍 100% 一致，隔离实测索引最高 **`13.507 GB/s`**（最高 **8.16x** 提速）、解析最高 **`4.710 GB/s`**（最高 **5.43x** 提速），待下一步 `ST-8b` 迁入 `std:csv` 后勾选 `[x] ST-8`。

- **Stage0 & Rules**：沿用 `w500-stage3`（本批仅更新 `zsimd` 独立参考实现与文档，未改编译器与 `std`）；`REPO_RULES=PASS`、`AUDIT=PASS`。
- **Verify**：`zsimd` `Debug` 与 `ReleaseFast`（含 5 组 CSV 测试与 600 份 PRNG 模糊文档对拍）、`x86_64-linux-gnu`、`x86_64_v3` 及 `x86_64_v3+pclmul` 交叉编译全绿；`objdump` 确认 ARM64 `_csv.indexCsvInto` 发射 `16x cmeq.16b`/`16x addp.16b`/`rbit`/`clz`，`x86_64_v3+pclmul` 发射 `pclmulqdq` + `vpmovmskb`。
- **Benchmarks（隔离实测）**：`csv_numeric_1mb`（10.890 GB/s 索引 **8.16x**、4.710 GB/s 解析 **5.43x**）、`csv_quoted_1mb`（13.507 GB/s 索引 **5.81x**、2.292 GB/s 解析 **2.84x**）、`csv_wide_1mb`（3.722 GB/s 索引 **3.14x**、1.227 GB/s 解析 **2.41x**）。
- **Diff**：新增 [csv.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/csv.zig) 与 [csv_test.zig](../../../skills/simd-toolchain-benchmark/zsimd/tests/csv_test.zig)，扩展 [simd_ops.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/simd_ops.zig)、[root.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/root.zig)、[build.zig](../../../skills/simd-toolchain-benchmark/zsimd/build.zig) 及 [main.zig](../../../skills/simd-toolchain-benchmark/zsimd/bench/main.zig)（支持 `--only-csv`），同步更新 `plan-516.md` 与 `HANDOFF.md`。
