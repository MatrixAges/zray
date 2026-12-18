# Wave 514：Compaction SIMD 词法扫描器纯 Zig 原型验证与基准测试（`ST-7a` 完成）

**结论**：对照 [plan-514.md](../plans/plan-514.md) 在 `zsimd` 实现 64 字节 `@ctz` 位图压缩 ZX 词法扫描器（`lexSimdInto`）与等价标量基线（`lexScalarInto`），完成 `packages/std/src` 与 `packages/compiler/src` 全仓实源差异校验、`x86_64`/`AVX2` 交叉编译与空闲隔离测速（`1.701 GB/s` 对比标量 `0.799 GB/s`，提速 **2.13 倍**），`ST-7a` 独立原型达标收尾（待下一步 `ST-7b` 迁入编译器 `ZX` 前端后勾选 `[x] ST-7`）。

- **Stage0**：沿用 `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB`，本批仅新增独立纯 Zig 原型与基准测试，未改编译器前端）。
- **Verify**：`zsimd` Debug（含 `packages/std/src` 全量 `.zx` 差异对拍）与 `ReleaseFast`（含 `packages/compiler/src` 全量 `.zx` 对拍及 Oracle）、`x86_64-linux-gnu` 与 `x86_64_v3`（AVX2）交叉编译、`run_bench.py --only-group float --assert-no-regression` 及 `REPO_RULES=PASS` / `AUDIT=PASS` 全绿。
- **Benchmarks & Assembly**：1,081,844 B 真实词法语料（186,991 token）上 `zsimd_lex` 达 `1.701 GB/s`（`636.14 us`）vs `scalar_lex` `0.799 GB/s`（`1354.07 us`，**2.13x**）；`xcrun objdump -d` 确认 `_lexer.lexSimdInto` 收敛至 `6,708 B`，单点加载 `9` 条 `movi.16b` 常量并执行 `umaxv.16b`/`cmeq.16b`/`cmhi.16b`/`addp`/`rbit`/`clz` 向量压缩。
- **Diff**：新增 [lexer.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/lexer.zig) 与 [lexer_test.zig](../../../skills/simd-toolchain-benchmark/zsimd/tests/lexer_test.zig)，更新 [root.zig](../../../skills/simd-toolchain-benchmark/zsimd/src/root.zig)、[build.zig](../../../skills/simd-toolchain-benchmark/zsimd/build.zig)、[main.zig](../../../skills/simd-toolchain-benchmark/zsimd/bench/main.zig)、`plan-514.md` 与 `HANDOFF.md`。
