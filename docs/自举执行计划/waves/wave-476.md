# Wave 476: 迁移 `runtime.zig` 537 套件至单模块直跑、删除 `addConsolidatedTest` 并修复拆箱循环投影缺陷

**结论**：将 `packages/test/build/runtime.zig` 全部 6 组 537 套测例（84,825 条用例）迁为单模块 `group_root.zig` + 静态用例表直跑并物理删除 `addConsolidatedTest`，顺藤定位并修复 `genz` 单字段结构体拆箱后循环消费投影漏消字段的真实缺陷，6 组 **537/537** 全过、`verify_tier1` 12/12 与规则审计全绿。

- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（`wall=9.93s`、`max_rss=334MB`、`bin=12.79MB`，CLI `19,022,496 B`）；`verify_tier1.py` 总耗时 `357.8s`
- **Verify**: `test-runtime-{control-a,control-b,collections-a,collections-b,standard,floating}` **537/537 PASS**（128+128+77+77+57+70，84,825 用例；组编译 `1s–6s`、峰值 RSS `274MB–1GB`）；`verify_tier1.py` **12/12**；`npm run test:rules` **49/49**；`REPO_RULES=PASS`（`unref=0`）；`AUDIT=PASS`

## 核心改动

- **`runtime.zig` 单模块迁移与物理删旧**：[batch_compile_suites.mjs](../../../packages/test/scripts/batch_compile_suites.mjs) 生成每组 `group_root.zig` 与各套件静态 `cases` 表（按 `.zx` 类型区分支配值结构体/元组/切片及 `floating_*` 形态）；[runtime.zig](../../../packages/test/build/runtime.zig) 按 `support_<kind>` / `program_<id>` 单模块组装并暴露 6 组独立步骤；[consolidate.zig](../../../packages/test/build/consolidate.zig) 彻底删除 `addConsolidatedTest`（全仓非文档零残留）。
- **`genz` 拆箱单字段结构体投影修复**：[consumer/read/{model,prepare,step,project}.zx](../../../packages/genz/src/analysis/consumer/read/project.zx)、[{run,publish_row}.rx](../../../packages/genz/src/analysis/consumer/read/publish_row.rx) 与 [iteration/{result/apply/buffered_input,projection/model,projection/plan/{row,build},projection/emit/field}.zx](../../../packages/genz/src/analysis/iteration/projection/emit/field.zx) 在普通与缓冲两条循环读取路径透传 `active`/`raw`/`unboxed`，跳过已拆箱单字段结构体的多余 `.field` 访问，修复 `assignment-boundaries-keyword_extends` 生成 `f64.extends` 编译错误。
- **浮点夹具与 8 份陈旧测例对齐**：[floating_optional.zig](../../../packages/test/tests/support/floating_optional.zig) 导出共享 `Input`；[state_update.zig](../../../packages/test/tests/support/state_update.zig) 与 [state_update_whitespace.zig](../../../packages/test/tests/support/state_update_whitespace.zig) 改按值读取返回结构体；[restored_row.zx](../../../packages/test/tests/built_ins/list/nested/restored_row.zx)、[whitespace.zx](../../../packages/test/tests/language/expressions/comparison/whitespace.zx)、[boolean.zx](../../../packages/test/tests/language/expressions/conditional/boolean.zx)、[neighbors.zx](../../../packages/test/tests/built_ins/list/callbacks/filter/selection/neighbors.zx) 与 4 份 [every/*/cases.zx](../../../packages/test/tests/built_ins/list/callbacks/every/value/cases.zx) 对齐风格与显式零值类型，零削弱 `.jsonl` 断言。
- **Codex 调度规范收紧**：[ORCHESTRATOR.md](../../../skills/codex-executor/ORCHESTRATOR.md) 明确要求先写 `/tmp` 任务书传单行命令、轻量转发壳禁止后台轮询；当前会话同步定型 `codex-runner`。
- **Diff**: 26 changed files（`+268/-123`）+ 本波归档，零 `--serve` 或 worktree 残留。
