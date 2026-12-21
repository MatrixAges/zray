# Plan 558: `SH-0` / `SH-2` 推进——纯 ZX `AstBuilder` 引擎 + 试点 B（`TypeBundle` & `LowerModuleSignatures` 去 `AstSink`/`Lowering`）+ `SH2-G` 死代码清理

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `SH-0`、`SH-2.1`、`SH-2.2`、`SH-2.3`
> 前置：`BP-1..5`、`DX-16`、`CB-cold-copy`、`CB-1/2` `[x]`（当前固定 `stage0`：`.zig-cache/verification-tmp/w557-stage3/bin/zxc-bootstrap`，严格 `snake_case` 内建属性，SHA-256 `4ff72382...`）
> 门禁：`--wave-gate`（生产 `.rx`/`.zx` 新增 `>= 3,000` 行、有效新增 `>= 1,500` 行、无注水、零新增越界、`op_switch <= 0`、`entries <= 0`、`unref_repo == 0f/0e`、三阶段 `stage1 == stage2 == stage3` 逐字节不动点、空闲隔离连续 3 次 `smoke_stage1.py` 稳态 `<= 11.4s` / `<= 1200 MB`）。
> 策略（遵循 `WAY.md` 先试点再扩面 + `AGENTS.md` 同波累积达标）：
>
> 1. **Stage 1（试点 B）**：先用 2 轨并发（Track A + Track B）构建永久纯 ZX `AstBuilder`/`TypeCache`/`PrinterSelection.slices`/`TypeBundle` 并清理 `SH2-G` 死代码，再由 Track C 端到端切换 `LowerModuleSignatures` 与 `modules.zig`/`render.zig`/`output.zig`/`library.zig`，由主控完成 `w558-pilot` 编译、`smoke_stage1.py`、测试与 `unref` 校验；
> 2. **Stage 2（扩面，按实测决定）**：试点 B 验收通过且零回退后，按 `audit_wave.py` 实际新增行数决定是否在同一未提交工作树中扩面至下一批 `genz` 子系统（如 `StateConversionEmit` / `LowerBuffered` / `ExecuteSimd` / `LowerParallel`），直至自然满足 `>= 3,000` 生产 `.rx`/`.zx` 新增后执行最终三阶段不动点并提交推送。

---

## 一、跨轨共享接口契约（实施前锁定）

1. **`packages/genz/src/ast/builder/model.zx`（与 `@/printer/model.Ast` 零拷贝对齐）**
    - 保持现有全部导出向后兼容（`Span`, `AlignedFieldColumns`, `TypeDefinitionsExpressions`, `MergedExpressions`, `MergedStatements`, `MergedDeclarations`, `MergedAst`, `ExpressionState`, `StatementState`, `DeclarationState`, `MergedState`, `AbiTypeChunk`, `StateTypeChunk`, `GrowthExtra`, `MapExtra`, `ArenaExtra`, `GrowthChunk`, `MapChunk`, `ArenaChunk`, `BundleInput`）；
    - `MergedExpressions` 补齐与 `Printer.Expressions` 差异的 4 列（`return_value: u32?[]`, `selection_subject: u32[]`, `selection_arms_start: u32[]`, `selection_arms_len: u32[]`）；
    - `MergedDeclarations` 补齐与 `Printer.Declarations` 差异的 11 列（`variable_*`, `field_*`, `comptime_scope_*`）；
    - `MergedState` 与 `MergedAst` 增加 `arms: Arms`（来自 `@/printer/model`），使 `toPrinterAst(ast: MergedAst): Printer.Ast` 为零拷贝 O(1) 结构投影；
    - `AstState = MergedState & { root_spans: Span[], serial: u64, uses_allocator: bool, uses_io: bool, uses_process: bool }`。
2. **`packages/genz/src/ast/builder/commit/` & `types/`（供 Track B & Track C 直接复用）**
    - `mergeNativeBundle({ bundle: MergedAst, native: NativeEmitOutput }): MergedAst`（供 Track B 在 `types/definitions/build.rx` 合并 `native_namespaces/emit/build` 输出）；
    - `emptyState({})`, `astOrigin(state)`, `astCounts(state)`, `stateToPrinterAst(state)`, `toPrinterAst(ast)`；
    - `commitTypeExpressions`, `commitModuleImportExpressions`, `commitSignaturePrototypeExpressions`, `commitSignatureModuleExpressions`, `commitNativeNamespaceExpressions`, `pushPointer`, `pushThreadPair`（所有稀疏列拼接均先判 `is_not_empty`）；
    - `commitConstants`, `commitFunctions`, `commitModuleDeclarations`, `commitMinimalStatements`, `commitFields`, `finishDeclarations`（纯 ZX 对等实现 `DeclarationSequence.finish`，连续则零拷贝返回，否则紧凑重排至末尾并返回连续 `Span`）；
    - `TypeCache` + `initTypeCache` + `materializeType` + `resolveSignatureTypes`（纯 ZX 直调 `@/analysis/types/abi/{dependencies,construct}` 与 `@/analysis/types/shared/{plan,construct}`，彻底替代 `Lowering` `mutable_opaque` 与 `types.zig:SharedTypes.fill`）。
3. **`packages/genz/src/printer/selection/`（`host_facade` 原地扩展，不把 `printer` 复制进 `execution` 分区）**
    - `SourceSelection` 新增可选字段 `slices?: u32[]`；`slices.zx` 将指定声明行索引逐行经 `expand_chunks` 渲染进单块摊还 `u8[]` 缓冲、剥离末尾 `\n`，返回 `ChunkBatch { chunks: u8[][], size }`（`chunks[i]` 即第 `i` 条声明源码）。
4. **`packages/genz/src/analysis/types/definitions/bundle_model.zx`（`TypeBundle` 纯 RX/ZX 合流）**
    - `Bundle.Input` 新增可选字段 `native_namespaces?: NativeNamespaceSource`（`{ modules, functions }`）；提供时在 `AbiDefinitions` 内直接执行纯 ZX `native_namespaces/emit/build` 并经 `mergeNativeBundle` 合并入 `bundle`，彻底退役 `execution` 门面的 `NativeDeclarations` 分支（`-1` op）。

---

## 二、Stage 1 并行实施轨道（严格互斥 `--owns`，`Model="Gemini Helium (High)"`，`Workspace="inherit"`）

### Phase 1（2 轨并行）

- [x] **Track A（纯 ZX `AstBuilder` 状态/提交/Span/`TypeCache` 引擎；OWNS: `packages/genz/src/ast/builder/**`）**
    - 升级 `model.zx`, `empty_ast.zx`, `merge_bundle.zx`, `merge_declarations.zx`, `merge_expressions.zx`, `wrap_namespace.zx` 与 `Printer.Ast` 完全对齐，保持 `AbiDefinitions` 既有行为与 `types.zig:appendOwned` 兼容；
    - 实现 `state/{model,empty,origin,to_printer_ast}.zx`；
    - 实现 `commit/{expressions,declarations,statements,fields,spans,merge_native}.zx`（对所有稀疏列先判 `is_not_empty`，保持线性状态流避免 `loop-copy`）；
    - 实现 `types/{model,init,materialize,resolve_signature}.zx`（支持 `AbiType`/`AbiLayout`/`StateType`/`StateLayout`/`ViewType`/`Type`/`Layout` 全表示缓存与签名类型解析）；
    - 在 `index.zx` 仅导出本波实际使用的入口，确保 `unref == 0`；全部内建属性严格使用 `snake_case`，并在 `--owns` 范围内运行 `zxc format --write` 与 `zxc lint`。
- [x] **Track B（`PrinterSelection.slices` + 纯 ZX `TypeBundle` 合流 + `SH2-G` 死代码清理；OWNS: `packages/genz/src/printer/selection/**`, `packages/genz/src/analysis/native_namespaces/emit/**`, `packages/genz/src/analysis/types/definitions/{build.rx,bundle_model.zx}`, `packages/genz/src/analysis/facade/{emit.rx,emit_model.zx,execution.rx,execution_model.zx,execution_response.zx}`, `packages/genz/src/host/root.zig`）**
    - 在 `packages/genz/src/printer/selection/{model.zx,render.rx,slices.zx}` 实现 `slices?: u32[]` 逐声明切片渲染；
    - 将 `packages/genz/src/analysis/native_namespaces/emit/{build.rx,model.zx}` 改造为纯 RX/ZX（输入 `Positioned` 输出 `Output`，不再依赖 `AstWriter`），物理删除 `publish_rows.rx`, `publication.zx`, `expression_publication.zx`, `root_span.zx`；
    - 在 `packages/genz/src/analysis/types/definitions/{bundle_model.zx,build.rx}` 接入可选 `native_namespaces`，当非空时直调 `native_namespaces/emit/build` 与 `@/ast/builder.mergeNativeBundle`，并同步从 `analysis/facade/{execution.rx,execution_model.zx,execution_response.zx}` 删除 `NativeDeclarations` 分支；
    - `SH2-G` 死代码清理：从 `packages/genz/src/host/root.zig` 删除无调用者的 `host.reexports` 与 `host.library`，并从 `packages/genz/src/analysis/facade/{emit.rx,emit_model.zx}` 移除 `LibraryBuild` 分支（保留 `analysis/host/library/**` 供 `packages/cli` 继续直接调用）。

### Phase 2（待 Phase 1 完成并清理子代理后启动）

- [x] **Track C（纯 ZX `LowerModuleSignatures` + Zig 适配层大幅瘦身；OWNS: `packages/genz/src/analysis/module/workflow/execute/signatures.rx`, `packages/genz/src/analysis/module/workflow/execute/signature/**`, `packages/genz/src/zx/modules.zig`, `packages/genz/src/render.zig`, `packages/compiler/src/backends/zig/{library.zig,output.zig}`）**
    - 重写 `LowerModuleSignatures`（`signatures.rx` 与 `signature/**`）为 100% 纯 RX/ZX：以 `AstState` + `TypeCache` 替代 `AstWriter`/`AstSink`/`Lowering`/`frame.zig` 协程，物理删除 `signature/{open.zx,consume.rx,resume.rx,expression_publication.zx,statement_publication.zx}`；
    - 在 `packages/genz/src/zx/modules.zig` 删除 `AstBundle`、`renderDeclarationSlices`、`TypeBundle.{lowerTypes,appendNamespaces,extractWithText}` 及 `functionSignatureDeclarations` 中的 `Lower`/`frame.zig` 协程与无用 `renderStored`；引入轻量值类型 `PureAstBundle` 直连 `AbiDefinitions`（含 `native_namespaces`）与纯 ZX `LowerModuleSignatures`；
    - 在 `packages/genz/src/render.zig` 删除 42 行 Zig `renderDeclarationSlices` 循环，改由 `PrinterSelection(.slices)` 与 `PrinterSelection(.ranges)` 直接渲染 `PureAstBundle`；
    - 在 `packages/compiler/src/backends/zig/{library.zig,output.zig}` 将 `extractRawSource` 切至 `PureAstBundle` 直通 `TypeShardsPrepare` + `renderDeclarationSlices`。

---

## 三、试点验收与 Stage 2 扩面计划

- [x] **Pilot B 主控串行校验**：`w558-pilot` 一次编译通过；`smoke_stage1.py` 实测 `11.11s` / `430 MB`（对比 `w557-stage3` `11.03s` / `430 MB`），`06c_sigs_done` 由 `219ms` 降至 `187ms`（比手写 Zig 快 `14.6%`）；全量 5,763 份生成 Zig 文件逐字节一致（`diff -rq` 仅 `.zxc-inputs` 编译器哈希不同）；`--report-unreferenced --workspace` 为 `0f / 0e`；当前 `audit_wave.py` `PROD_RXZX_ADD = +1,889`（`eff +1,400`），按计划进入 Stage 2 扩面。

### Stage 2（扩面至原生函数单元与纯类型入口单元，3 轨严格互斥并行，`Model="Gemini Helium (High)"`，`Workspace="inherit"`）

**跨轨共享接口契约（实施前锁定）**：

- `@/ast/builder/state`: 新增 `stateFromMergedAst(ast: MergedAst): AstState`；
- `@/ast/builder/types`: 新增 `typeCacheFromWorkspace({ types, names?, selected, borrowed, keys, workspace }): TypeCache`；
- `@/ast/builder/commit`: 新增
    - `commitExpressionRows({ state: AstState, source: ExpressionRows, forms?: ExpressionForms, details?: ExpressionDetails }): AstState`
    - `commitStatementRows({ state: AstState, rows: StatementRows, variables?: StatementVariables, loops?: ScopeColumns }): { state: AstState, span: Span }`
    - `commitFunctionDeclaration({ state: AstState, fields: FieldColumns, functions: FunctionColumns }): AstState`

- [x] **Track D（扩展永久 `AstBuilder` 提交引擎 + 懒分配稀疏转稠密 `TypeCache`；OWNS: `packages/genz/src/ast/builder/**`）**
    - 新增 `commit/commit_expression_rows.zx`（复用 `mergeExpressionRows`/`mergeFormsPayload`/`rebaseOffsets`）、`commit/commit_statement_rows.zx`（返回 `{ state, span }`）与 `commit/commit_function_declaration.zx`（提交 `fields` + `functions` 并登记 `root_spans`）；
    - 将 `TypeCache` 升级为零预分配懒初始化 + 小表直查（`<= 8` 个类型免分配 60 KB 稠密表，超过自动晋升 O(1) 稠密表，`state_types`/`view_types` 仅在首次 State/View 查询时按需分配）；
    - 按健康诊断纠偏移除未引用的 `state/from_merged_ast.zx`、`types/from_workspace.zx`、`declaration_tag_index.zx`、`statement_tag_index.zx`，跑通 `zxc format --write` 与 `zxc lint`。
- [x] **Track E（纯 RX/ZX `LowerNativeFunction` + 退役 `frame.zig` `.OpenNative`；OWNS: `packages/genz/src/analysis/module/workflow/execute/native_function/**`, `packages/genz/src/analysis/module/workflow/execute/{function_sections.rx,open_function.rx,kind/operation.zx}`, `packages/genz/src/zx/module/execution/frame.zig`, `packages/genz/src/zx/functions/scope.zig`）**
    - 在 `native_function/` 实现 100% 纯 RX/ZX 原生函数文件生成流水线（`standard` + `abi_import` + 可选 `pending_store` + `native_imports` + `external` + `resolveSignatureTypes` + `external/prototype` + `function_rows` -> `finishDeclarations` -> `AstBundle`），零 `AstWriter`/`AstSink`/`Lowering`/`frame.zig`；
    - 物理移除 `frame.zig` 的 `.OpenNative` 分支、`open_function.rx` 与 `function_sections.rx` 的原生分支、`kind/operation.zx` 的 `OpenNative`、`functions/scope.zig` 的 `.Native` 及死文件 `native_imports/{function_module.rx,function_import.zx}`。
- [x] **Track F（纯 RX/ZX `LowerTypeOnlyEntry` 收敛去重；OWNS: `packages/genz/src/analysis/module/workflow/execute/type_only/**`）**
    - 在 `type_only/` 实现 100% 纯 RX/ZX 共享类型模式 `type_only` 入口模块生成流水线（`init_prelude` -> `emit_abi_import` -> `emit_exports` -> `emit_constants` -> `emit_public` -> `finish`），零 `AstWriter`/`AstSink`/`Lowering`/`frame.zig`；
    - 按健康诊断纠偏删除重复 835L SoA 列合并样板 `merge_{expr_rows,expr_forms,decl_columns}.zx` 与含整表 `copy()` 的 `merge_types_bundle.zx`，消除 `run.rx` 重复编排尾段，保持零重复样板与零整表深拷贝。
- [x] **Stage 2 主控集成**：在 `analysis/facade/{execution.rx,execution_model.zx,execution_response.zx}` 接入 `LowerNativeFunction` 与 `LowerTypeOnlyEntry`（`genz` 门面净增 `0` op），在 `packages/genz/src/zx/modules.zig` 将原生 `functionPrepared` 与 `type_only && c_exports.len == 0` 的 `entryWithMembers` 切至纯 RX/ZX + `renderPureSpans`，撤销 `zx/types.zig:buildPrecomputed` 与 `zx/render.zig` 临时 FFI 装箱胶水以严控 Zig 胶水净增。

## 四、终局全量验收与提交推送

- [x] **终局全量验收与提交推送**：三阶段不动点（`w558-stage1 == w558-stage2 == w558-stage3`，SHA-256 `e8cfe906...`，`13.80 MB`）、`packages/cli` 重建、空闲隔离连续 3 次 `smoke_stage1.py`（`10.98s / 11.07s / 11.18s`，均值 `11.08s`，RSS `428–429 MB`）、全量 5,763 份生成文件逐字节一致、18 组 `packages/test` + `compiler`/`cli` 单测 + `store_paths` 16/16 + `watch` 1/1 + `doc_examples_drift` 28/28 + `test_repo_rules`/`test_run_bounded` 48/48 + `check_repo_rules` + `audit_wave.py --wave-gate --unreferenced-bin`（`AUDIT=PASS POW=PASS unref_repo=0f/0e`）全绿。
