# Wave 513：Batch 1 SIMD 工具链整批回归与三方隔离对标验收（`ST-6` 完成）

**结论**：对照 [plan-513.md](../plans/plan-513.md) 完成 `ST-1..5` 全量标准库/编译器/独立 Oracle 测试、`x86_64`/`AVX2` 交叉编译及 6 组 30 项算子三方空闲隔离性能对标——`zray` RX/ZX 实现全数达到同机纯 Zig `zsimd` 的 `>= 94%`（`30/30 PASS`，区间 `94.79%`–`247.50%`），`ST-6` 正式收官。

- **Stage0**：沿用 `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB`，本批纯验证与文档落盘无编译器源码改动）。
- **Verify**：`test-standard-utf` + `test-standard-bytes-scan`、`test-standard-hash` + `test-standard-rand`、`test-simd-{vectors,semantics}` + `test-writable-buffers`、`zsimd` Debug/Oracle、`x86_64-linux-gnu` 基线与 `x86_64_v3`（AVX2）交叉编译、`REPO_RULES=PASS` 与 `AUDIT=PASS` 全绿（连同 `be46bbcc3` 的 `test-standard-float` / `test-standard-json` / `compiler` 构成完整闭环）。
- **Benchmarks（`30/30 PASS`）**：UTF 校验 `131.86–132.45 GB/s`（`97.67–98.20%`）、Base64 编解码 `29.36 / 19.55 GB/s`（`131.66% / 209.32%`）、换行统计 `126.89 GB/s`（`99.10%`）、`rapidhash_1mb` `81.03 GB/s`（`98.46%`）、SWAR 关键字 `5.30 GB/s`（`119.25%`）、浮点解析/输出 `2.52 / 2.23 GB/s`（`114.69% / 100.78%`）、`Xoshiro8x` `37.25 GB/s`（`196.19%`）。
- **Diff**：更新 [zx_simd_toolchain_plan.md](../../zx_simd_toolchain_plan.md) §2.1 实测表、[todos_self_hosted.md](../../todos_self_hosted.md)（勾选 `[x] ST-6`）、`plan-513.md` 与 `HANDOFF.md`。
