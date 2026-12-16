# Wave 475: 修复 `genz`/编译器 midend 真实缺陷并恢复 `test-midend-opt` 真跑（23/23 全绿）

**结论**：定位并修复 `genz` 越界消除 3 处遗漏、`uniqueness` 自引用 `splice`/`concat` 并发安全判定漏洞及编译器 `.value`/`.part` 元组消去缺失（解锁 SIMD 向量化），同步将 `test-midend-opt` 4 个子套件由 `addConsolidatedTest` 迁入 `addMultiTestRun` 真跑并实现 **23/23** 全绿（`test-slice-views` 6/6、`verify_tier1` 12/12、`test:rules` 49/49 全过）。

- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（`wall=10.61s`、`max_rss=334MB`、`bin=12.79MB`，复用已固定 `stage0`）；`verify_tier1.py` 耗时 `397.1s`
- **Verify**: `test-midend-opt` **23/23 PASS**（`midend-opt` 5/5、`midend-opt-bce` 10/10、`midend-opt-inplace` 4/4、`s4a2-slice` 4/4，32/32 步零失败）；`test-slice-views` **6/6 PASS**；`verify_tier1.py` **12/12**；`npm run test:rules` **49/49**；`REPO_RULES=PASS`（`unref=0`）；`AUDIT=PASS`

## 核心改动

- **`genz` 越界消除（BCE）3 处真缺陷修复**：[extract.zx](../../../packages/genz/src/analysis/bounds/extract.zx) 调整零字面量优先级以免 `len > 0` 被误归为 `UpperBound` 并解包循环条件 `Scope` 别名；[prove.zx](../../../packages/genz/src/analysis/bounds/prove.zx)、[model.zx](../../../packages/genz/src/analysis/bounds/model.zx)、[push_facts.zx](../../../packages/genz/src/analysis/bounds/push_facts.zx) 与 [check.zx](../../../packages/genz/src/analysis/bounds/check.zx) 新增 `FactKind.StaticLength` 证明 `const` 字面列表常量下标。
- **自引用 `splice`/`concat` 安全性收紧**：[before.zx](../../../packages/genz/src/analysis/uniqueness/sites/before.zx#L43-L45) 将同父节点冲突检查前移至 `other_parent == parent` 通用路径，阻断自引用 `ys.splice(0, 1, ys)` 误判原地修改；同步以 `copy(values)` 修复其拦截的编译器 `zeroes.zx` 真实 `concat` 自别名隐患（[zeroes.zx](../../../packages/compiler/src/rx/analysis/project/source_graph/zeroes.zx#L16)）。
- **`.value`/`.part` 元组消去解锁 SIMD**：[method_hint.zx](../../../packages/compiler/src/zx/analysis/analyzer/collections/hint/method_hint.zx)、[transform_target.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/transform_target.zx)、[projection.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/projection.zx) 与 [traversal/index.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/index.zx) 识别 `.value`/`.part` 投影，与 `[0]`/`[1]` 一致消除多余包装元组并激活向量化。
- **`test-midend-opt` 切线与语法/前言适配**：[build.zig](../../../packages/test/build.zig#L1067-L1072) 迁至 `addMultiTestRun`；[s2c1_midend_test.zig](../../../packages/test/tests/ir/s2c1_midend_test.zig)、[s2c2_bce_effects_test.zig](../../../packages/test/tests/ir/s2c2_bce_effects_test.zig)、[s2c2b_inplace_test.zig](../../../packages/test/tests/ir/s2c2b_inplace_test.zig) 与 [s4a2_slice_test.zig](../../../packages/test/tests/ir/s4a2_slice_test.zig) 补齐内嵌 ZX 格式化、限定 `executeIn` 前言切分并对齐 `.value`/SROA 用例。
- **Diff**: 17 changed files（`+431/-830`，含 perf 历史轮转 2 项）+ 本波文档，零 `--serve` 或 worktree 残留。
