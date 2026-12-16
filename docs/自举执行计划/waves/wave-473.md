# Wave 473: 测试聚合器修复（Part 2 — 9 项增量测试与函数效应/运行时分析套件恢复真跑）

**结论**：接续将剩余 **9** 项增量编译器套件及 `function-effects`、`function-analysis-runtime` 共 **11** 组套件切回 Zig 0.17 单模块直跑，并修复暴露的 **1 项编译器 OOM 漏映射真缺陷** 与 **6 份测试适配**，11 组套件全部通过，Tier 1 12/12 与规则测试全绿。

- **Stage0**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap`（复用已固定版本，`12.79 MB`，SHA-256 `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`）
- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（`wall=9.86s`、`max_rss=335MB`、`bin=12.79MB`）；`verify_tier1.py` 耗时 `332.6s`
- **Verify**: **11/11 已恢复套件 100% 通过**（`type-merge` 123/123、`native-link` 6/6、`artifact-slots` 7/7、`module-generation` 23/23、`link-boundaries` 18/18、`module-artifacts` 105/105、`nominal-origins` 27/27、`module-records` 10/10、`parse-cache` 14/14、`function-effects` 40/40、`function-analysis-runtime` 8 子目标全过）；`verify_tier1.py` 12/12、`npm run test:rules` `49/49`、`REPO_RULES=PASS`（`unref=0`）、`AUDIT=PASS`

## 核心改动

- **编译器 OOM 映射缺陷修复**：[project.zig](../../../packages/compiler/src/zx/modules/project.zig#L682-L689) `executionError` 补全 `error.WriteFailed => error.OutOfMemory`，避免 `ProjectImportDelivery` 内 `std:path` 写入缓冲耗尽在 `ReleaseSmall` 落入 `unreachable` 引发误报 `.lexical` 诊断（`test-module-records` 10/10 通过）。
- **测试入口直跑切线**：[build.zig](../../../packages/test/build.zig#L930-L938) 将 `type-merge` 至 `parse-cache` 9 项增量套件统一改由 `consolidate.addTestRun` 驱动；[function_effects.zig](../../../packages/test/build/function_effects.zig) 补齐 `zxc_string` 依赖并切为 `addTestRun`；[function_analysis_runtime.zig](../../../packages/test/build/function_analysis_runtime.zig) 切为 `addMultiTestRun`。
- **测试签名与接口对齐**：[effects/fixture.zig](../../../packages/test/tests/ir/effects/fixture.zig) 改用 `frontend.isProgramPure` 并补全 `allow_state_writes`/`readonly_stores`（40/40 通过）；同步对齐 `preflight/fixture.zig`、`oracle.zig`（补 `.map`/`.set`）、`columns_test.zig`（`externals` + `external` 布局）与 `module_records/resources_test.zig` 顶行空行规范。
- **Diff**: 9 changed files (`+42/-38`) + 本波文档，零 `--serve` 或 worktree 残留。
