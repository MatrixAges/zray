# Plan 554: `SH0-A` 钩子收敛 + `SH-2`（`genz` 唯一性/类型/执行降级纯 RX/ZX 吸收）+ `SH-4`（`rx/analysis` 残留纯逻辑收口）

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `SH0-A`（移除 `readAstAddressRows` 跨分区钩子 `5 -> 4`）、`SH2-B`/`SH2-D`/`SH2-E`/`SH2-F`（`genz` `uniqueness/program/{visits,driver}.zig`、`types.zig`、`expressions/evaluate.zig`、`functions/{body,scope}.zig`、`module/execution/frame.zig`、`modules.zig`、`lower.zig`）与 `SH4-B`/`SH4-C`/`SH4-G`（`rx/analysis/{project/flow,flow_compile,module_compile,store,project/mixed/{ahead,zx,listeners}}.zig`）。
> 门禁：`--wave-gate`（生产 `.rx`/`.zx` 新增 `>= 3,000` 行且有效新增 `>= 1,500` 行，零注水、`op_switch <= 0`、`ptrCast <= 0`、`MAX_SINGLE_ZIG <= +50`、`entries.zig == +0`、`unref_repo == 0f/0e`）；验收三阶段自编译逐字节不动点（`w554-stage1 == w554-stage2 == w554-stage3`）、空闲隔离连续 3 次 `smoke_stage1.py <= 11.4s`（`<= 12.0s` / `<= 1200 MB`）、全套回归（15 组 `packages/test` + `compiler zig build test` + `doc_examples_drift_test`）与 `AUDIT=PASS POW=PASS`。

## 一、迁移范围与架构约定

1. **Track 1（`SH2-D` + `SH2-E` `types.zig` — `genz_analysis_facade` 侧）**
    - 严守保护目录 `packages/genz/src/analysis/uniqueness/atomic/` 零改动红线。
    - 将 `zx/uniqueness/program/visits.zig` 中的 `Reuse.apply`、`retainVisit`、`Analysis.finishIntake`、`Analysis.finishVisit` 及 `batch` 槽位/分块与结果规划吸收至既有 `UniquenessVisitReuse`、`UniquenessBodyVisit`、`UniquenessProgram`；将 `zx/uniqueness/program/driver.zig` 中的 `OpenRounds` 活跃体扫描、`VisitBatch` `rev_write`/`plan_writes` 批处理、`RecoverVisit` 恢复解包与 `Replay.markHits`/`copyPlans` 吸收至 `analysis/uniqueness/program/` 纯 RX/ZX。
    - 将 `zx/types.zig` 中的 `appendRuntimeRows`、`publishZxNamespace`、`appendTypeRows`、`appendOwned` 合并收敛至既有 `AbiDefinitions`（`analysis/types/definitions/build.rx`），一次性输出统一声明与 `zx` 命名空间。
2. **Track 2（`SH0-A` 钩子收敛 + `SH2-B`/`SH2-F` — `execution_genz_facade` 侧）**
    - 将 `readAstAddressRows` 的唯一切片 `field_target` 合入 `AstProjectionRows`（复用 `readAstProjectionRows`），删除 `write_values.d.zx`、`execution_host.zig`、`execution_hooks.zig`、`publication.zig` 中的 `readAstAddressRows` / `AstAddressRows` 跨分区钩子（`5 -> 4`）。
    - 将 `zx/expressions/evaluate.zig` 中的非 worker `LowerTerm` 分派（`Match`/`Union*`/`Object`/`Collection*`/`ValueScope`/`Iteration*`）、`evaluate` 模式谓词（`plain_eval`/`is_object`/`is_scope`/`is_loop`/`need_call`/`restore_transform_state`）、`finishGrowth` 前置判定与 `zx/lower.zig` `StringAppendLoop.findMatch` 收敛至既有 `LowerParallel`（`tasks/parallel/execute/run.rx`）。
    - 将 `zx/functions/body.zig`（`effectiveMode`/`atomicMask`/`resolveDispatch` 消除 `.resolve_dispatch` 往返）、`zx/functions/scope.zig`（`toggleMutable`/`restoreScope`）、`zx/module/execution/frame.zig`（`Delivery.perform` `.Body` AST 签名元数据提取 `returns_error`/`takes_ptr`/`param_count`）与 `zx/modules.zig`（`threadNeededFor`）吸收至既有 `LowerFunctionBody` / `LowerParallel` / `LowerModuleSignatures`。
3. **Track 3（`SH4-B`/`SH4-C`/`SH4-G` — `compiler/src/rx/analysis/` 侧）**
    - `rx/analysis/project/flow.zig`：`refineFlowCase` 标签联合变体收窄与 `controlHasWritableParallel`/`hasWritableParallel` 吸收至既有 `RxTraverseFlow` / `RxPrepareFlow`。
    - `rx/analysis/flow_compile.zig` 与 `rx/analysis/module_compile.zig`：`checkParallelGroup`/`checkParallelCall` 预扫描与错误分支位置映射、`resolveContextBinding`/`pushContext`/`shrinkContextScope`、`compileWrappedArgument` 及 `required_contexts`/`default_contexts` `$__ctx_in_`/`$__ctx_def_` 合成参数/前置步骤规划吸收至既有 `RxCheckParallelRoots` / `RxBuildWrappedArgIr` / `RxLowerProgram`。
    - `rx/analysis/store.zig`：`findStateRef`/`countRefInitializers`/`appendRefInitializers` 吸收至既有 `RxStoreInitializerSelection`。
    - `rx/analysis/project/mixed/{ahead,zx,listeners}.zig`：`Preparation.{collectKnownCapabilities,collectCallEdges,collectStoreSlots,packRootInputs}`、`HookNameLists`/`collectContextCallees`/`Callees.tagLocalTx`/`registerGenModule` 私有/别名拼接、`scanTriggers`/`finalizeGroup` Store 表展平规划吸收至既有 `RxListenerOp` / `RxMixedImportBindings` / `RxPlanCapRewrite` / `RxScanFlowContexts`。

## 二、Stage 554-A 严格互斥 3 轨并发清单（`Model="Gemini Helium (High)"`, `Workspace="inherit"`）

- [x] **Track 1（`SH2-D` + `SH2-E` `types.zig` — OWNS: `packages/genz/src/zx/{uniqueness/**,types.zig}`, `packages/genz/src/analysis/{uniqueness/**,types/definitions/**}`, `packages/genz/src/analysis/facade/{analysis.rx,analysis_model.zx,analysis_response.zx,dispatch_uniqueness_visit.rx,exports.zx}`；严禁触碰 `packages/genz/src/analysis/uniqueness/atomic/**`）**
    - 吸收 `visits.zig`/`driver.zig` 纯调度/恢复/重放规划与 `types.zig` 运行时/命名空间发布至纯 RX/ZX（`op_switch <= 0`、`ptrCast <= 0`、`MAX_SINGLE_ZIG <= +50`）
- [x] **Track 2（`SH0-A` 钩子收敛 + `SH2-B`/`SH2-F` — OWNS: `packages/genz/src/ast/rows/write_values.d.zx`, `packages/genz/src/ast/rows/value_expressions.d.zx`, `packages/genz/src/zx/{execution_hooks.zig,construction/publication.zig,expressions/**,functions/**,module/**,modules.zig,lower.zig}`, `packages/genz/src/analysis/{invocation/execution/**,expressions/evaluate/**,functions/**,tasks/parallel/execute/**,module/workflow/**}`, `packages/genz/src/analysis/facade/{execution.rx,execution_model.zx,execution_response.zx,dispatch_lowering.rx}`, `packages/compiler/build/partition/execution_host*.zig`）**
    - 合并删除 `readAstAddressRows` 跨分区钩子并吸收 `evaluate.zig`/`lower.zig`/`functions/{body,scope}.zig`/`module/execution/frame.zig`/`modules.zig` 纯逻辑至纯 RX/ZX（`op_switch <= 0`、`ptrCast <= 0`、`MAX_SINGLE_ZIG <= +50`）；保留 `finishGrowth` 98% 空操作快路径守卫以守住冷生成稳态耗时
- [x] **Track 3（`SH4-B`/`SH4-C`/`SH4-G` — OWNS: `packages/compiler/src/rx/analysis/**`）**
    - 吸收 `project/flow.zig`、`flow_compile.zig`、`module_compile.zig`、`store.zig` 与 `project/mixed/listeners.zig` 残留纯逻辑至纯 RX/ZX（遵循 `07:05` 诊断跳过 `mixed/{ahead,zx}.zig` 过渡桥税切分，`op_switch <= 0`、`ptrCast <= 0`、`MAX_SINGLE_ZIG <= +50`）

## 二（续）、Stage 554-B 严格互斥 2 轨并发清单（`SH-0` 试点 A + `SH3-B` C-ABI 校验 + 平台无关收口；`Model="Gemini Helium (High)"`, `Workspace="inherit"`）

- [x] **Stage 554-B Track 1（`SH-0` 试点 A：`packages/genz/src/ast/builder/` 纯 ZX SoA AST 合并与 `zx` 命名空间装配引擎 + `AbiDefinitions`/`zx/types.zig` 收口 — OWNS: `packages/genz/src/ast/builder/**`, `packages/genz/src/analysis/types/definitions/**`, `packages/genz/src/zx/types.zig`）**
    - 建立永久可复用的纯 ZX SoA `AstBuilder`（`merge_expressions`/`merge_forms`/`merge_extensions`/`merge_statements`/`merge_declarations`/`merge_fields`/`wrap_namespace`/`merge_bundle`），在 `AbiDefinitions`（`build.rx`）内将 `abi`/`state` 与全部 7 组运行时表合并为单一 `bundle` 并纯 ZX 生成 `pub const zx = struct { ... };` 命名空间声明（保留 `shared_types == true` 零开销快路径），彻底删除 `zx/types.zig` 中的 `publishZxNamespace`、10 路分派与 `DeclarationSpans`（消除过渡桥税，为后续全量清零 `AstSink` 铺路）
- [x] **Stage 554-B Track 2（`SH3-B` `zx/ir/validate.zig` C-ABI 校验迁纯 ZX + `rx/analysis` 平台无关/绕写清理 — OWNS: `packages/compiler/src/zx/ir/{validate.zig,canonical/validation/**}`, `packages/compiler/src/rx/analysis/project.zig`, `packages/compiler/src/rx/analysis/project/compact/**`, `packages/compiler/src/rx/analysis/project/prepare/flow/tx_rewrite.zx`, `packages/compiler/src/rx/analysis/expression/scope/merge_extra.zx`）**
    - 将 `zx/ir/validate.zig` 中 `isValidCAbiType` / `validateCExports`（`-48L` Zig，含 `Set<string>` `O(n)` 符号查重）迁入既有 `IrValidation` 纯 ZX 校验器；同步清除 `project.zig` 与 `project/compact/{partition_sources,relative_alias_root}.zx` 中的 `is_windows: bool` 与手写 `isAbs`（统一改用平台无关 `std:path`），并用 `.pop().value` / `Array.filled` / `Map` 消除 `tx_rewrite.zx` `popFrame`、`compact/plan.zx` `zeroList` 与 `merge_extra.zx` 线性查重

## 三、主控串行集成与全量验收

- [x] 核查各轨交付，经 `w553-stage3` 快速校验全部清单并修正任何类型/所有权/集成胶水问题；确认 `audit_wave.py --base HEAD --wave-gate` 达标（`prod_rxzx_add >= 3,000`、`eff >= 1,500`、`op_switch <= 0`、`ptrCast <= 0`、`entries <= 0`、`MAX_SINGLE_ZIG <= +50`、`unref_repo == 0f/0e`）
- [x] 串行执行三阶段自编译不动点（`w554-stage1 == w554-stage2 == w554-stage3`，`ReleaseSmall`）并刷新 `packages/cli/zig-out/bin/zxc`
- [x] 跑通全套 15 组 `packages/test` 套件 + `packages/compiler zig build test -j2 -Dgenerated-partitions=0` + `doc_examples_drift_test.ts`
- [x] 空闲隔离连续 3 次运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w554-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0` 验证稳态 `<= 11.4s`（实测 `11.09s / 11.09s / 11.05s`，均值 `11.08s`）
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin ...` 全绿，更新 `todos_self_hosted.md`、`plan-554.md`、`wave-554.md`、`HANDOFF.md` 并全量提交推送
