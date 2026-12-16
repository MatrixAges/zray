# Wave 474: 测试聚合器修复（Part 3 — `backend-protocol` 与 4 组辅助测试套件恢复真跑）

**结论**：将 `test-backend-protocol` 切至新版命令行 `backend_frames_decode` 实测并恢复全绿（43/43），同步将 `detached-reader`、`evaluation-order`、`immutable-list`、`object-shorthand` 4 组辅助构建套件由 `addConsolidatedTest` 切为 `addMultiTestRun` 真跑并修齐隔离、ABI 与关键词适配（5/5 套件共 396/396 步零失败，Tier 1 12/12 与规则测试全绿）；排查暴露 `test-midend-opt` 含 `genz` 真实 BCE/SIMD 回归（`extract.zx` 未解包循环条件 `Scope`、`check.zx` 未解常量列表别名等），按“功能修复单波隔离”原则拆至下一波专项修复。

- **Stage0**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap`（复用已固定版本，`12.79 MB`，SHA-256 `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`）
- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（`wall=9.39s`、`max_rss=334MB`、`bin=12.79MB`）；`verify_tier1.py` 耗时 `194.8s`；`cli` 产物 `18,989,360 B`
- **Verify**: **5/5 已恢复套件 100% 通过**（`test-backend-protocol` 43/43、`test-detached-reader` 156/156、`test-object-shorthand`/`test-evaluation-order`/`test-immutable-list` 合跑 396/396 步全绿）；`verify_tier1.py` 12/12、`npm run test:rules` `49/49`、`REPO_RULES=PASS`（`unref=0`）、`AUDIT=PASS`

## 核心改动

- **`test-backend-protocol` 对接真实解码流水线**：[pkg.yaml](../../../packages/cli/build/pkg.yaml#L58) 导出 `./backend_frames_decode`，[build.zig](../../../packages/test/build.zig#L775-L804) 接入 `cli_source`/`cli_abi` 并切至 `addTestRun`；[fixture.zig](../../../packages/test/tests/incremental/backend_protocol/fixture.zig) 以 `ArenaAllocator` 封装 `backend_frames_decode.executeIn`，完整保留全部 43 项帧边界、诊断与 OOM 清理断言。
- **4 组辅助测试套件直跑切线与适配**：[detached_reader.zig](../../../packages/test/build/detached_reader.zig)、[evaluation_order.zig](../../../packages/test/build/evaluation_order.zig)、[immutable_list.zig](../../../packages/test/build/immutable_list.zig)、[object_shorthand.zig](../../../packages/test/build/object_shorthand.zig) 统一改用 `addMultiTestRun`；隔离 `logical_check.zig` 每套件独立模块副本并修复 `emit_logical_trace_tests.ts` 参数传递；[detached_reader/model.zig](../../../packages/test/tests/collections/detached_reader/model.zig#L26) 对齐 `seed.pointers` 与 [shape.zig](../../../packages/test/tests/collections/detached_reader/shape.zig) 内联调用判据；[identifier_from.zx](../../../packages/test/tests/language/expressions/object_construction/identifier_from.zx) 替代已成保留关键字的 `yield` 并同步 [suites.json](../../../packages/test/suites.json)。
- **Diff**: 18 changed files（`+134/-63` 含删改 2 份旧 `yield` 夹具、新增 2 份 `from` 夹具）+ 本波文档，零 `--serve` 或 worktree 残留。
