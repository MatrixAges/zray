# Plan 564: 里程碑 A（`SH-0` + `SH-2` + `DX-23(2)`）— 基于紧凑 `AstLog` + `TypeCache` + `LowerState` 彻底清零 `AstSink`/`Lowering` 与 30 个 `genz`/宿主过渡 Zig 文件

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `SH-0` + `SH-2` + `DX-23(2)`
> 前置：`Wave 563` (`426f97bcd`) 已提交推送，当前固定 `stage0`：`.zig-cache/verification-tmp/w563-stage3/bin/zxc-bootstrap`（SHA-256 `ab1a6d50355ef49972ffaa0333ab651042b62c9250588f3e81778b356c9bafae`，`13.81 MB`，空闲 3× `smoke_stage1.py` 均值 `10.34s`、RSS `450 MB`；已补齐 `Kind.TaggedUnion` 唯一性槽位布局与 `AR-4` 互斥分支过滤）。
> 盘点实证结论：
>
> 1. `packages/genz/src/zx/uniqueness/`（11f / 2,940L）与 Group B（`host/root.zig`、`render.zig`、`zx/{names,references,function_analysis,function_analysis/generated,render}.zig`，7f / 1,414L）的 97%+ 业务逻辑已在 RX/ZX 中，余留 `.zig` 为多线程工作池 / 4-arena 生命周期 / `std.atomic` / `comptime` 宿主绑定薄壳，严禁重复迁移或造 SoA 过渡桥；
> 2. `packages/genz/src/` 真正可端到端消除的核心是 **Group C（`AstSink` + `Lowering` 单一连通分量：27 个 `.zig` 文件 / 5,183L）** + **Group A（3 个微包装 `.zig` 文件 / 21L）** + `packages/compiler/build/partition/execution_host.zig`（4 个跨分区 C-ABI 钩子）。
>    核心架构决策（先测后干，第一性原理）：
>
> - 实测直接穿透 120 列 `AstState` 比穿透紧凑 5–12 列结构慢 **3x**（`74.5ms` vs `25.1ms`）且生成 Zig 体积 `+46%`；而嵌套 `EmitState -> AstLog -> chunks.push` 在 `w562-stage3` 下已实证 100% 编译为 `zx.reserveExclusive` 原地更新（零 `loop-copy` 告警、零所有权冲突）。
> - 采用 **`AstLog` + 扩展 `TypeCache` + 纯 ZX `LowerState` = `EmitState`**：各降级步骤仅向紧凑 `AstLog`（`chunks: AstChunk[]` + 6 计数 + 9 轻量投影列 + 3 效应标记 + `capture?`）`O(1)` 追加，仅在最外层 `finish` 执行一次线性 `flattenLog -> AstBundle -> PureAstBundle` 交由 `render.zig:renderPureSpans` 输出。
>   门禁：`--wave-gate`（按完整模块/子系统端到端迁移与净删手写 Zig 验收；全仓非 `std` `mutable_opaque == 0`、`unref_repo == 0f/0e`、`REPO_RULES=PASS`、三阶段逐字节不动点 `w564-stage2 == w564-stage3`、空闲隔离 3× `smoke_stage1.py` 稳态 `<= 12.0s` / `<= 1200 MB`、核心测试矩阵全绿）。
>   策略：同一工作树内分轮严格互斥 `--owns` 并行推进（全部子代理显式 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，严禁子代理跑 `zig build`，所有新写 ZX/RX 必须使用 `snake_case` 内建属性）；第 1 轮落地底座与小试点即编译校验，随后推进全量切换并物理 `git rm` 全部退场 `.zig` 与 `.d.zx` 钩子。

---

## 一、Round 1 — 紧凑 `AstLog` / `LowerState` / 扩展 `TypeCache` 底座与 Group A 清理（3 轨并行）

- [x] **Track 1A（`AstLog` 紧凑日志引擎与 `flattenLog`）**
    - **OWNS**: `packages/genz/src/ast/log/**`
    - 新建 `packages/genz/src/ast/log/`：`model.zx`（`AstLog`、`AstChunk`、`AstProjectionSnapshot`、`EmitEffects`）、`empty.zx`、`origin.zx`（纯值替代 `ast/rows/origin.zx` 的 `memory.readU64`）、`append.zx`（完整覆盖 `AstPublication` 全部 14 类载荷：`expression`/`statement`/`body`/`field`/`declaration`/`span`/`effects`/`fresh_name`/`module_declarations`/`module_span`/`iteration_spans` 等并同步维护 9 列轻量 `readProjections` 索引）、`read_projections.zx`（替代 `readAstProjectionRows` 全部 5 处调用方）、`flatten.zx`（单趟线性展平为 `AstBundle` / `PrinterAst`，复用现有 `packages/genz/src/ast/builder/` 合并原语，零重复造轮子）、`index.zx`；
    - 全部代码通过 `zxc format --write` 与 `zxc lint` 检查（单文件 `<= 360` 行、无 `no-barrel-bypass`、无 `empty_*` 冗余样板）。

- [x] **Track 1B（扩展 `TypeCache` 与纯 ZX `LowerState` 状态机）**
    - **OWNS**: `packages/genz/src/ast/builder/types/**`, `packages/genz/src/analysis/lower_state/**`
    - 在 `packages/genz/src/ast/builder/types/` 补齐 `Representation` 的 `IterationType`/`IterationItem`/`ActiveIterationType`、`element_storage`/`unboxed` 与 `iteration_types` 缓存，新增面向 `AstLog` 的 `materializeLog` 入口（同时保持现有 `LowerModuleSignatures`/`LowerNativeFunction`/`LowerTypeOnlyEntry` 调用的 `materialize.zx` 100% 兼容）；
    - 新建 `packages/genz/src/analysis/lower_state/`：实现纯 ZX `LowerState`（替代 `lower.zig`、`expression_map.zig`、`members.zig`、`auxiliary.zig`、`iteration_value/root.zig`、`state_value/root.zig` 中的纯数据结构与作用域保存/恢复：`ExpressionMap`、`MemberSet`、`AuxiliaryState`、`FunctionRequests`、`LoopScope`、`EmitState = { log: AstLog, cache: TypeCache, lower: LowerState }`）。

- [x] **Track 1C（清理 Group A 死包装 `.zig` 与验证 `AstLog` 编排边界）**
    - **OWNS**: `packages/genz/src/gateway/**`, `packages/genz/src/root.zig`, `packages/genz/src/zx/value_call/**`, `packages/genz/src/zx/state_value/analysis.zig`, `packages/genz/src/zx/state_value/root.zig`, `packages/genz/src/zx/function_analysis.zig`, `packages/genz/src/zx/modules.zig`, `packages/compiler/src/backends/zig/library.zig`
    - 将 `gateway/root.zig`（1L `Route`）迁入 `packages/compiler/src/backends/zig/library.zig` 并移去 `packages/genz/src/root.zig:4` 的 `pub const gateway`，物理 `git rm packages/genz/src/gateway/root.zig`；
    - 内联 `packages/genz/src/zx/value_call/analysis.zig`（8L）与 `packages/genz/src/zx/state_value/analysis.zig`（12L）至调用方（`function_analysis.zig` / `state_value/root.zig` / `modules.zig`）并物理 `git rm` 上述 2 个 `.zig` 文件。

---

## 二、Round 2 — `StateConversionEmit` 与第一批叶子/中层子系统切换至 `EmitState` / `AstLog`（3 轨并行）

- [x] **Track 2A（`StateConversionEmit`、`types/lowering`、`iteration/types` 与 `types/cache`）**
    - **OWNS**: `packages/genz/src/analysis/state/**`, `packages/genz/src/analysis/construction/**`, `packages/genz/src/analysis/entry/**`, `packages/genz/src/analysis/types/**`, `packages/genz/src/analysis/iteration/types/**`
    - 将 `StateConversionEmit`、`construction/execute`、`entry/emit`、`types/lowering`、`iteration/types`、`types/cache` 全面切至纯 `EmitState` / `AstLog`，消除对 `convertStateValue`、`materializeType`、`readAstProjectionRows`、`publishAstRows` 的依赖。

- [x] **Track 2B（集合 / 聚合 / 排序 / 变换 / 值 / 状态 / 捕获 / FMV / 并行映射子系统）**
    - **OWNS**: `packages/genz/src/analysis/collections/**`, `packages/genz/src/analysis/aggregate/**`, `packages/genz/src/analysis/sorting/**`, `packages/genz/src/analysis/transform/**`, `packages/genz/src/analysis/value/**`, `packages/genz/src/analysis/store/**`, `packages/genz/src/analysis/capture/**`, `packages/genz/src/analysis/fmv/**`, `packages/genz/src/analysis/parallel_map/**`, `packages/genz/src/analysis/binding/**`, `packages/genz/src/analysis/allocator/**`
    - 全面切换上述子系统至纯 `EmitState` / `AstLog`（叶子函数优先返回纯 `AstPublication` 或线性透传 `EmitState`）。

- [x] **Track 2C（语句 / 函数体 / 调用 / 模块声明 / 外部 / 增长 / 匹配 / 对象更新 / 并行 / 作用域）**
    - **OWNS**: `packages/genz/src/analysis/statements/**`, `packages/genz/src/analysis/functions/**`, `packages/genz/src/analysis/invocation/**`, `packages/genz/src/analysis/module/**`, `packages/genz/src/analysis/external/**`, `packages/genz/src/analysis/growth/**`, `packages/genz/src/analysis/match/**`, `packages/genz/src/analysis/object_update/**`, `packages/genz/src/analysis/parallel/**`, `packages/genz/src/analysis/scope/**`, `packages/genz/src/analysis/public_exports/**`
    - 全面切换上述子系统至纯 `EmitState` / `AstLog`，并消除 `functions/body/execute/signature_facts.zx` 与 `invocation/execution/bind_address.zx` 最后 2 处 `readAstProjectionRows` 调用。

---

## 三、Round 3 — 表达式 / 迭代 / 顶级纯 RX 迭代求值器与模块入口合流（3 轨并行）

- [x] **Track 3A（`analysis/expressions/**` 全量切换）**
    - **OWNS**: `packages/genz/src/analysis/expressions/**`
    - 全面切换表达式降级、缓存、算子、求值与 `buffered.rx` 至 `EmitState` / `AstLog`，移除 `evaluate/{transform,collections}.d.zx`。

- [x] **Track 3B（`analysis/iteration/**` 与 `analysis/iteration_value/**` 全量切换）**
    - **OWNS**: `packages/genz/src/analysis/iteration/**`（不含 `iteration/types/**`）, `packages/genz/src/analysis/iteration_value/**`
    - 全面切换循环、字段投影、容量预留、字符串拼接循环与延迟列表至 `EmitState` / `AstLog`。

- [x] **Track 3C（`tasks/parallel`、`simd`、`functions/body`、`module/workflow` 全部切至 `EmitState` 且 8/8 独立探针全绿）**
    - **OWNS**: `packages/genz/src/analysis/tasks/**`, `packages/genz/src/analysis/simd/**`, `packages/genz/src/analysis/expressions/evaluate/value*.zx`
    - 8/8 独立入口（`state_conv`、`shared`、`simd`、`fn_decl`、`entry`、`buffered`、`body`、`parallel` + `par_loop`）在 `w562-stage3` 下全部 `rc=0` 零所有权冲突通过；已物理删除零引用残留 `iteration/workflow/execute/project_fields.zx`，并补充 `AstLog` `AbiImport`/`MergedBundle` 支持与 `lower_state/driver.zx` 共享契约。

---

## 三·续、Round 3D — 重复 `AstLog` 辅助收敛（`DX-23(2)`）+ 纯 RX 迭代求值/函数体/模块驱动（3 轨并行）

- [x] **Track 3D-Dedup（收敛 Round 2 重复 `AstLog` 辅助至 `lower_state/emit/` 与 `aggregate/binding/`，对应 `DX-23(2)`）**
    - **OWNS**: `packages/genz/src/analysis/lower_state/emit/{publish_binding,publish_span,collect_spans,index}.zx`, `packages/genz/src/analysis/aggregate/binding/{publish_operand,index}.zx`, `packages/genz/src/analysis/{store,transform,value/call/argument,collections/workflow,collections/update,sorting,fmv,parallel_map,entry/public/state,statements/row_emit,functions/requests/reference,invocation/regular/emission}/**`
    - 已统一上提 `publish_binding`、`publish_operand`、`collect_spans`、`publish_span` 并删除全部 21 份重复辅助文件（净减约 884 行重复样板），无环且通过 `zxc format` 与 `zxc lint`。

- [x] **Track 3D-A（纯 RX 迭代式表达式求值器 `expressions/driver/**`）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`
    - 已落地 `expressions/driver/`（38 文件 / 6,747L，单文件最大 338L），交付 `resolve.rx`、`evaluate_expr.rx`、`pointer_invocation.rx` 与共享 `<Loop>` 迭代引擎（零递归、零 `EmitState` 进栈/进联集、零 `.omit("emit")` 展开），待主控联调拆平多导出辅助函数并跑通 `w562-stage3` 独立探针。

- [x] **Track 3D-B（纯 RX 函数体驱动与模块声明顶层驱动）**
    - **OWNS**: `packages/genz/src/analysis/functions/body/execute/driver/**`, `packages/genz/src/analysis/module/workflow/execute/driver/**`
    - 已落地 `functions/body/execute/driver/`（38 文件）与 `module/workflow/execute/driver/`（40 文件，共计 78 文件 / 4,120L，单文件最大 257L，零 lint 错误），完整覆盖 `body.zig`、`frame.zig`、`types.zig`、`lower.zig` 全部协议步骤与 `flattenLog -> DriverOutput{ valid, bundle? }`。

- [x] **Track 3D-C（主控合流 `facade/execution.rx`、删除废 `.d.zx` 与整仓探针全绿）**
    - 已接线 `facade/execution.rx` 使 `LowerEntryDeclarations` / `LowerFunctionDeclarations` 直调 `module/workflow/execute/driver/{entry,lower_function}.rx` 返回 `DriverOutput`（`AstBundle`）；已删除 `ast/rows/{write,write_values}.d.zx`、`evaluate/{transform,collections}.d.zx` 与 `AstSink`/`AstWriter` 声明，修复全部 6 处真实局部线性冲突后，在 `w563-stage3` 下 `facade/execution.rx` 5,948 模块 0 冲突编译通过（15s）。

---

## 四、Round 4 — 驱动整洁收口 + 物理删除 27 个 `genz` 与 `execution_host` 过渡 `.zig` + 三阶段不动点与全量验收（3 轨并行）

- [x] **Track 4A（`expressions/driver/` 超长文件瘦身与 `modes/` 微碎片合并）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`
    - 落实 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 整改项：将 `step.rx`（383L）与 `handle_regular_result.zx`（375L）拆分瘦身至 `<= 360L`，并将 `modes/` 下 11 个 11–17L 微碎片文件收敛为内聚模块，`zxc lint` 与 `zxc format --check` 全绿。

- [x] **Track 4B（`packages/genz/src/` 宿主切换 `PureAstBundle` 并物理删除 24 个 Group C `.zig`）**
    - **OWNS**: `packages/genz/src/{root,render,builder,node}.zig`, `packages/genz/src/node/**`, `packages/genz/src/zx/**`
    - 更新 `zx/{modules,render,function_analysis,function_analysis/generated,names,references,state_value/root,uniqueness/root,uniqueness/basis}.zig`、`render.zig`、`root.zig` 全部切换至 `LowerEntryDeclarations`/`LowerFunctionDeclarations`/`LowerTypeOnlyEntry`/`LowerNativeFunction`（统一 `PureAstBundle`，移除 `Lower`/`TypeScratch`/`Builder`/`node/*`/`execution_hooks`/`resolveNative`）；内联 `node/columns.zig` `Schema` 与 `node/view.zig` `join` 后物理删除 28 个 `.zig` 文件并保留极薄无状态 `zx/lower.zig` 适配层（所有修改 `.zig` 均净减）。

- [x] **Track 4C（`packages/compiler/` 构建与后端去 `TypeScratch`/`execution_host` 并清理 `isBootstrapOpaque`）**
    - **OWNS**: `packages/compiler/build/{parser,compiler,entries}.zig`, `packages/compiler/build/partition/execution_*.zig`, `packages/compiler/src/backends/zig/{modules,library}.zig`, `packages/compiler/src/backends/zig/output/type_shards/scope/scan.zx`, `packages/compiler/src/zx/modules/native/interface/refs.zx`
    - 清理 `parser.zig`/`compiler.zig`/`entries.zig`（移除 4 个已删 `.d.zx`、`execution_host_bridge`、3 个已废 facade `members_facade`/`auxiliary_facade`/`requests_facade`），物理删除 `packages/compiler/build/partition/execution_{host,host_noop,bridge}.zig`，清理 `backends/zig/{modules,library}.zig` 全部 `TypeScratch` 与 `refs.zx` `isBootstrapOpaque` 的 `AstSink`/`Lowering`。

---

## 五、Round 5 — 消除 `06b_funcs_done` 实测性能回退（`12.08s / 664 MB -> <= 12.0s wall`，3 轨严格互斥并行）

> 实测定位（`ZXC_PROFILE=1` 对比 `w563-stage3` vs `w564-small`）：`01_inputs`–`06_types_done` 及 `06c_sigs_done` 均完全持平，全部 `+10.24s` 耗时与 `+207 MB` 峰值 RSS 均来自 `06b_funcs_done`（`1.84s -> 12.08s`），锁定 3 处确定性根因：
>
> 1. `zx/lower.zig:lowerDriver` 对每个函数（5,791 次）重分配并遍历全部 5,657 项 `function_symbols` 与 `function_plans`（`O(F²)` 6,550 万次迭代 + 15 GB arena 抖动），而 `LowerFunctionDeclarations` 仅访问目标单函数 `[id]`；
> 2. `ast/builder/types/materialize_rows.zx:ensureSharedTables` 在每个函数首次物化 `State`/`View` 类型即分配 5 张 `12,000` 项稠密 `Array.filled` 表（`240 KB/fn` × ~5,000 fn = `1.2 GB`）；
> 3. `ast/log/model.zx` 直接把 160 列 `AstState`（~4 KB）内嵌进 `AstLog`/`EmitState`（~6.3 KB），且每次 `append_*` 立即合并 50–90 列，未落实“紧凑块日志 + 终局单趟 `flatten`”。

- [x] **Track 5A（消除 `lower.zig` 每函数 `O(F²)` 封送）**
    - **OWNS**: `packages/genz/src/zx/lower.zig`, `packages/genz/src/analysis/lower_state/driver.zx`, `packages/genz/src/analysis/module/workflow/execute/driver/install_function_body.zx`
    - 在 `ProgramContext` 增加可选 `target_symbol?: Symbols` 与 `target_plan?: UniquenessPlan`；`lower.zig` 在 `kind == .function` 时栈上直接绑定目标单函数 `symbols[id]` / `plans[id]` 并传入空 `function_symbols` / `function_plans`（零堆分配、`O(1)`）；`install_function_body.zx` 优先读取 `target_symbol` / `target_plan`。

- [x] **Track 5B（`TypeCache` 全面稀疏化至 64 项再升稠密）**
    - **OWNS**: `packages/genz/src/ast/builder/types/**`, `packages/genz/src/analysis/types/abi/{model,dependencies,construct,lookup_child}.zx`, `packages/genz/src/analysis/types/shared/{model,lookup}.zx`
    - 将 `Abi` 稀疏阈值由 8 提至 64 并为 `State`/`View` 新增 `sparse_shared: Entry[]`（`<= 64` 项全程零 `Array.filled(12000)` 分配）；在 `abi/{dependencies,lookup_child}` 与 `shared/lookup` 增加可选稀疏回退查询（对现有稠密调用方零破坏）。

- [x] **Track 5C（消除 `AstLog` `T[]` `element_storage` 退化与冗余 `projections`/`expr_tag_counts`/双次 `rebaseOffsets`）**
    - **OWNS**: `packages/genz/src/ast/log/**`, `packages/genz/src/ast/builder/index.zx`, `packages/genz/src/analysis/construction/origin/read_ast.zx`
    - 实证复盘：将 `FieldRows`/`ExpressionChunk`/`MergedAst` 等构建表放入 `T[]` 会触发 `genz/state_value` 的 `element_storage` 传播，将 `ast/fields` 等核心构建表全局降级为 `typ_*`（`cap = 0`），导致 `fields/append.zx` 退化为 `O(N²)` 并在 `06_types_done` 爆涨至 `11.9 GB`。因此 `AstLog` 直接持有值态 `state: AstState`（保住全部 `val_*` + `reserveExclusive` 就地扩容），并彻底删除重复的 `projections`（10 列冗余 `.concat`）、`expr_tag_counts`（每函数 `Array.filled(52, 0)` + 双次 `rebaseOffsets`）、重复 `root_spans` 与冗余文件 `ast/log/{rebase_offsets,expr_tag_index}.zx`；`read_projections`/`read_error_union`/`read_ast` 零拷贝直读 `log.state`。

---

## 六、Round 6 — 消除 `EvalFrame` `18.4 KB` 巨型栈帧分配（`94.2 GB -> < 3 GB`）与 4 个转发微文件清理（2 轨严格互斥并行）

> 实测定位（`w564-small` `ZXC_PROFILE=1` + 临时分桶分配统计）：Track 5A/5B/5C-Clean 落地后，`06_types_done` 恢复至 `0 MB / 132 ms`（峰值 RSS `648 MB`），而 `06b_funcs_done` 仍占 `11.7s`（`wall = 20.23s`），5,791 个函数合计分配高达 **`94,189 MB`（94.2 GB，平均 16.3 MB/函数、峰值 137 MB/函数）**；分桶与单次分配日志精确锁定唯一大头：`EvalFrame`（`expressions/driver/model.zx`）是一个 **`18,424 B`（18 KB）的扁平大结构**（第 2 大 `reserveExclusive` 元素类型的 12 倍），每次调用 `expressions/driver/run.rx` 哪怕只推 1 个极小的 `FinishTerm`/`EvalExpr`/`Operand` 帧也会立刻分配 `8 × 18,424 = 147,392 B`（144 KB），深度 9..27 时倍增至 `216 KB -> 1.6 MB`！且全目录 178 处 `frames` 引用已核实为 **100% 严格 LIFO 栈**、零外部引用、全部载荷子类型已在 `EvalFrame[]` 内（拆为并行类型化 LIFO 侧栈不会引入任何新的 `element_storage` 传播）。

- [x] **Track 6A（`expressions/driver` 紧凑 LIFO `FrameStack` 重构）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`
    - 彻底移除 `18,424 B` 的扁平 `EvalFrame[]`，替换为纯线性 pop-then-push 的紧凑 LIFO `FrameStack`（零 `peek*`、零 `replace`、零 `EvalFrame`），并落地 `handle_regular_result` 单步直通快路径；实测 `arena_total_mb` 暴降 **6×**（`94,189 MB -> 15,681 MB`）、峰值 RSS 降至 `459 MB`（与基线 `458 MB` 持平）、二进制体积缩减 `-0.82 MB`（`15.14 MB -> 14.32 MB`）、`smoke_stage1.py` 降至 `16.92s`。

- [x] **Track 6B（落实健康诊断整洁项：清理 4 个 2–3L 纯转发微文件）**
    - **OWNS**: `packages/genz/src/analysis/construction/**`, `packages/genz/src/analysis/state/conversion/**`, `packages/genz/src/analysis/state/list/**`
    - 按 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 第 3 条要求，已上提 `originExecute` 至 `construction/index.zx`、`boundItems`/`selectListType` 至 `state/list/index.zx` 并彻底删除 `state/list/emit/api.zx`；其余 3 处非标 `export.zx`/`api.zx` 受 `zxc lint` `prefer-barrel-import` 约束规范化为标准目录桶 `index.zx`，全部 `zxc format`/`zxc lint` 全绿。

---

## 七、Round 7 — 消除每函数 5×12k `workspace/shared` 重建与 `rebaseOffsets` 1200 万次微小分配（冲刺 `<= 12.0s`）

> 实测精确定位（`w564-small` `ProfAlloc` 精确尺寸统计）：
>
> 1. `module/workflow/execute/driver/build_abi_input.zx:44` 硬编码 `reuse_workspace: false`，导致全部 5,791 个函数在 `types_step.rx` 中反复执行 `types/workspace/shared.zx` 的 5 路 `.push(max_u32)` 循环（`5 × 12,000 × 5,791 = 3.47 亿次 push`、54.5 万次 `9KB -> 14KB -> 21KB -> 31KB -> 46KB -> 70KB` 几何扩容、`~7.5 GB` 分配，并覆盖掉 Track 5B 稀疏 `TypeCache`）；
> 2. `ast/builder/rebase_offsets.zx` + `commit_expression_rows.zx` / `merge_statements.zx` 在每次提交表达式/语句块时分配 `tags.map(...)` + `Array.withCapacity` + `copy(in.counts)`（`208 B`），产生约 1,255 万次 `32..256 B` 小分配（`1,042 MB`）。

- [x] **Track 7A（启用 `reuse_workspace: program.shared_types`、`workspace/shared.zx` 改 `Array.filled`，并消除 `rebase_offsets` / `commit_expression_rows` / `merge_statements` 每块 3 次临时分配）**
    - **OWNS**: `packages/genz/src/analysis/module/workflow/execute/driver/build_abi_input.zx`, `packages/genz/src/analysis/types/workspace/shared.zx`, `packages/genz/src/ast/builder/rebase_offsets.zx`, `packages/genz/src/ast/builder/commit/commit_expression_rows.zx`, `packages/genz/src/ast/builder/merge_statements.zx`
    - 已落地并补齐 `state/resources/cache.zx` 与 `state/conversion/view/{model,query,satisfy,walk}.zx` 稀疏回退；`arena_total_mb` 再降 **2×**（`15,681 MB -> 7,896 MB`，较峰值 `94.2 GB` 降 **12×**），峰值 RSS 降至 **`447 MB`**（优于基线 `458 MB`），体积 `14.30 MB`，`smoke_stage1.py` 降至 `16.87s`（`06b_funcs_done = 8.21s`）。

---

## 八、Round 8 — 消除 `SIGPROF` 32,768 样本锁定的 5 大 CPU 热点（`06b_funcs_done 8.21s -> <= 3.0s`，冲刺 `wall <= 12.0s`，3 轨严格互斥并行）

> 实测精确定位（`ReleaseFast` A/B + 32,768 样本 `SIGPROF` PC/LR 热点剖析，覆盖 `~65–75%` `06b_funcs_done` CPU）：
>
> 1. `expressions/driver/modes/push_regular_frame.zx`（`12.63%` CPU）+ `push_guard_frame.zx`（`1.35%`）+ `step_eval.rx`（`157 万 × 128 B` 分配）+ `expressions/driver/run.rx`（`54,712 × 22 KB` `FrameStack` 重建 = `~2.2 GB`）：`pushCompact` 双次按值复制 `8,275 B` `RegularFrame`、`enter_regular.zx` 无条件置 `restore_thread_return`/`restore_allow_pointer` 使 100% 栈帧压入 `523 B` `GuardRestore`、单步快路径仍构造 `8,275 B` `RegularFrame` + `3,968 B` `empty_dispatch`、`owned_iter_cache.zx` 双克隆 `iter`、`step_eval.rx` 对象展开导致 `iteration_spans`/`scoped_bindings` 反复 `reserve`；
> 2. `names.map(n => n.bytes)` 与 `toBytesList`（`scope/resume.zx` `6.2%` + `build_body_input.zx` `1.36%` + `scope/start.zx` `0.89%` + `task_in`/`transform`/`loop/input`/`tagged_union` = `~10%` CPU）：`LowerState.names` 与 `ReadEnv.names` 存为 `string[]` 却几乎全被每步转成 `u8[][]`，且 `apply_scope_setup.zx` 反向 `decodeUtf8` 再转回；
> 3. `tasks/parallel/execute/loop/mode.zx`（`1.59%` CPU）：`loop` 闭包捕获整个 `7.5 KB` `Evaluation.Omit(...)` 在每次迭代按值拷贝；
> 4. `lower_state/emit/bind_expression.zx`（`1.28%` CPU）：在调用已内置 COW 的 `putExpression` 前手动双次 `copy(cache.gens)`/`copy(cache.values)`；
> 5. `state/borrowing/eligible_non_atomic.zx`（`3.67%` CPU + 巨量 `reserveExclusiveRaw`/`copyBytesLarge`）：每次调用从 `0..id`（最高 `17,434` 项）全表线性重建并几何扩容 `words: u64[]`（`140 KB`），实则仅需以 `in.id` 为根按 `child < parent` 迭代遍历（早停于 `minimum_words = 4`，深度 `<= 4`）。

- [x] **Track 8A（`expressions/driver` 单步零 `RegularFrame` 快路径、紧凑 guard 标记、可复用 `FrameStack` 接口、`names: u8[][]` 适配与双克隆消除）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`
    - 已落地；`push_regular_frame` 热点从 `12.63% -> 2.00%`，`push_guard_frame` 清零，`PendingState[]` `22 KB` 分配从 `54,712` 次（`1,312 MB`）暴降 22× 至 `2,490` 次（`52 MB`）。

- [x] **Track 8B（`LowerState`/`ReadEnv.names` 切换 `u8[][]` 消灭 `~10%` `names.map`、`build_body_input` 缓存预转字节、`loop/mode.zx` 消 `7.5 KB` 循环拷贝、`bind_expression` 去双拷贝、接线 `FrameStack` 复用）**
    - **OWNS**: `packages/genz/src/analysis/lower_state/**`, `packages/genz/src/analysis/expressions/read/**`, `packages/genz/src/analysis/expressions/tagged_union/**`, `packages/genz/src/analysis/tasks/parallel/execute/**`, `packages/genz/src/analysis/functions/body/execute/driver/**`, `packages/genz/src/analysis/module/workflow/execute/driver/**`
    - 已落地（`bind_expression.zx` 因所有权约束保留 COW 复制）；`scope/resume`（`6.56%`）、`scope/start`（`0.89%`）、`loop/mode`（`1.59%`）、`toBytesList`（`1.36%`）全部清零，`arena_total_mb` 再降近 **3×**（`7,896 MB -> 2,875 MB`，较峰值 `94.2 GB` 降 **33×**）。

- [x] **Track 8C（`state/borrowing/eligible_non_atomic.zx` 改 O(depth<=4) 迭代求值，消除 `3.67%` CPU 与巨量 `copyBytesLarge`）**
    - **OWNS**: `packages/genz/src/analysis/state/borrowing/eligible_non_atomic.zx`, `packages/genz/src/analysis/state/borrowing/const.zx`
    - 已落地零分配快路径 + 紧凑迭代栈求值；`eligible_non_atomic`（`3.67%`）与大块 `copyBytesLarge` 清零；叠加 `modules.zig` 工作池 scratch 保留 `2 MB` 与 `render.zig` 切回无锁 `zx.Arena` 后，`PageAllocator.map` 降至 `2.27%`，`reserveExclusiveRaw` 降至 `4.11%`。

---

## 九、Round 9 — 消除 5 帧栈剖析锁定的 `62.8%` `_memcpy` + `7.1%` `_memset` + `O(N²)` `copy(...)`（3 轨严格互斥并行，目标 `wall <= 11.8s`）

> 5 帧 `SIGPROF`（23,659 样本）精确解剖：`62.82%` 为 `_memcpy`、`7.07%` 为 `_memset`（合计 **`69.89%`**），锁定三大结构性元凶：
>
> 1. **`expressions/driver`（占全仓 `43.12%` 含内联，`~31%` 纯直接 `_memcpy`）**：
>     - `NextAction` 扁平内联 26 个可选字段达 **`3,576 B`**（主要因内联 `EvalMode.transform: TransformInput` `1.8 KB`），每步驱动反复拷贝/清零；
>     - `body/execute/driver` 每条语句调用嵌套 `<Loop>` `expressions/driver/run.rx`（`mod_exr2ooce` 占 **`7.63%` 直接 `_memcpy`** + `54,712 × 26` 次 `zx.renew` + `zx_iteration_arena`）；
>     - `step_eval.rx`（**`4.47%` 直接 `_memcpy`**）与 `handle_regular_result.zx`（**`3.90%` 直接 `_memcpy`**）无谓包透传 `4.3 KB` `AstLog+TypeCache` 与 `10.5 KB` `DriverState`；
>     - `handle_return.zx`（`2.90%`）、`handle_start.zx`（`1.94%`，还传了从未使用的 `2.4 KB` `program`）、`handle_regular_finish.zx`（`0.81%`）、`push_regular_frame.zx`（`0.45%`）在入口解构 `const { ... } = in` 强制按值拷贝 `8–9 KB`。
> 2. **`lower_state/emit/publish.zx`（`7.12%`）+ `ast/log/append.zx`（`5.81%`）+ `commit_expression_rows.zx`（`2.19%`）+ `merge_statements.zx`**：
>     - 95% 仅发布单 `expression`/`statement` 却走 5 次 `LowerState`（`2.2 KB`）辅助 + `AstPublication`（`2.7 KB`）拷贝 + 12 级 `AstLog`（`3.8 KB`）串联；`commit_expression_rows` 与 `merge_statements` 的 `loop` 闭包捕获整个 `in`（`5 KB`/`2.7 KB`）每项按值拷贝。
> 3. **显式 `O(N²)` / 全量 `copy(...)` 热点（`~5%` `Alloc.dupe`）**：
>     - `expressions/aggregate/execute/sequence_operand.zx`（`mod_zmmkq0tn`，**`2.35%`**）等对每元素 `copy(values).push(...)`；
>     - `scope/reuse/plan.zx:7`（**`1.81%`**）无条件 `runPlan(copy(in))` 深拷贝整个 `Work`（99% 调用 `in_place_state == null` 无需二次运行）；
>     - `expressions/driver/snapshot/{consumer_facts,represent_facts}.zx`（**`0.81%`**）拷贝 `cache.{gens,values}`。

- [x] **Track 9A（`expressions/driver` 瘦身 `NextAction` `3.6 KB -> ~350 B`、合流 `step_once.rx` 消 `step_eval`/`handle_regular_result` `EmitState` 拷贝、去大结构入口解构与 `resolve.rx`）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`
    - 已落地并在合并 `ZC-1..4` (`a66c4da0e`) 后全部编译通过，`test-zc-zero-copy` `ReleaseSafe` 19/19 全绿。

- [x] **Track 9B（`body/execute/driver` 直驱 `expressions/driver/step_once` 消灭 `7.63%` `mod_exr2ooce` + `publish.zx`/`ast/log/append.zx` 单载快路径 + `commit_expression_rows`/`merge_statements` 消 `loop` 捕获拷贝与单标签快路径）**
    - **OWNS**: `packages/genz/src/analysis/functions/body/execute/driver/**`, `packages/genz/src/analysis/lower_state/emit/publish.zx`, `packages/genz/src/ast/log/**`, `packages/genz/src/ast/builder/commit/commit_expression_rows.zx`, `packages/genz/src/ast/builder/merge_statements.zx`
    - 已落地并合流至主线。

- [x] **Track 9C（消除 `sequence_operand.zx` `2.35%` 与 `scope/reuse/plan.zx` `1.81%` 等显式 `copy(...)` 炸弹）**
    - **OWNS**: `packages/genz/src/analysis/expressions/aggregate/execute/**`, `packages/genz/src/analysis/scope/reuse/plan.zx`, `packages/genz/src/analysis/match/evaluation/advance.zx`, `packages/genz/src/analysis/object_update/emit/selected_step.zx`
    - 已落地（`sequence_operand.zx` 遗留 `Array.withCapacity(len + 1)` 仍在 Round 10C 收口为几何扩容）。

---

## 十、Round 10 — 第一性原理根治 `Debug` 8 MB 栈溢出与 `06b_funcs_done` 13.01s 热点（3 轨严格互斥并行，目标 `wall <= 11.5s` 且 `Debug` 全绿）

> 55,524 样本链接器符号表 `SIGPROF` + ARM64 反汇编精确锁定全部根因（总耗时 `20.83s`，`06b_funcs_done = 13.01s` vs 手写 Zig `1.89s`，`sys` 持平、`user` 满核 11× 并行，其中 `_memcpy` `29.03%` + `_memset` `18.95%` 合计占 `06b_funcs_done` **80.7%**）：
>
> 1. **块级 `reference_storage` 缺失（同时导致 `Debug` 8 MB 栈溢出与 `16.63%` 全局 `_memset(0xaa)`）**：`genz` 将全函数所有 `if`/`switch` 分支内的 `var state_reference_N = undefined;` 全部提升至函数顶部；`mod_o5jxdyrn`（`tasks/parallel/execute/run.rx`）顶部堆积 **91 个槽位**导致 `ReleaseSmall` 栈帧达 **`3.02 MB`**（`Debug` > 8 MB 崩溃）且每次调用对 90 个不执行分支做 `_memset(0xaa)`（`8.33%`）；`mod_65s1q74t`（`body/driver/run` 内联 `step.rx`）每次表达式步对冷 `else` 分支 4 个槽位（`53 KB`）做 `_memset(0xaa)`（`4.95%`）；`mod_3zja6562`（`step_once.rx`）对 6 个互斥 `switch` 臂槽位做 `_memset(0xaa)`（`3.35%`）。
> 2. **入口只读上下文未借用**：`ProgramContext`（`2,400 B`）全程序零构造、零逃逸出公开输出/Store/容器，但因 `borrowing/collect.zx` 将 `public_inputs` 与 `Iteration` 纳入 `roots` 而无法借用为 `*const`，每步按值拷贝 4–5 次（`~10 KB/expr`）。
> 3. **热驱动路径按值拷贝与 `O(N²)` 分配**：`body/driver/step.rx` 每步打包 `6.8 KB` 调 `step_once.callValue` 再回拷 `3.5 KB`（`mod_65s1q74t` `3.42%` `_memcpy` + `mod_3zja6562` `4.21%` `_memcpy`）；`handle_regular_result.Input` 达 `17.2 KB`（`StartRegular` 传入 `8.65 KB` `new_frame: null` + `928 B` 整包 `ActiveBody` 只读 1 个 `bool`）；`EvaluationResume` 内嵌整包 `4,168 B` `DispatchNoEmit` 却只读 `.pending`（`2,848 B`）；`sequence_operand.zx` 用 `Array.withCapacity(len + 1)` 逐项重分配（`1.04%` `_memcpy`）；`publish.zx` / `ast/log/append.zx` 入口按值解构拷贝 `2.7 KB` / `4.1 KB`。

- [x] **Track 10A（`genz` 核心：块级作用域 `reference_storage` 消灭 91 槽栈爆与 16.6% `_memset` + 入口只读借用使 `ProgramContext` `2.4 KB -> 8 B`）**
    - **OWNS**: `packages/genz/src/analysis/statements/traversal/execute/{model,init_state,save_scope,close_scope,step}.zx`, `packages/genz/src/analysis/statements/traversal/execute/{next_action,resume_scope}.rx`, `packages/genz/src/analysis/state/borrowing/**`, `packages/test/tests/ownership/zc2_borrowing_test.zig`
    - 已落地并验证：`ProgramContext` 39/39 全部借用为 `*const`（0 按值）、`mod_o5jxdyrn` 顶部槽位从 91 降至 1（90 个入分支）、全局 `_memset` 暴降 **17.6×**（`18.95% -> 1.48%`），`smoke_stage1.py` 单轮骤降 **`-7.45s`**（`21.42s -> 13.97s`，`max_rss=434 MB`）。

- [x] **Track 10B（`expressions/driver` + `body/execute/driver` + `tasks/parallel/execute`：`step.rx -> step_expr.rx` `callThread` 尾调零拷贝 + 拆分 `handle_start_result`/`handle_resume_result` + 瘦身 `EvaluationResume`）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`, `packages/genz/src/analysis/functions/body/execute/driver/**`, `packages/genz/src/analysis/tasks/parallel/execute/**`
    - 已落地并配合 `thread_tails.zx` / `thread_call_target.zx` 融合尾调用扩展，`step.rx` 实测直接调用 `step_expr.callThread(allocator, in, zx_scratch_allocator)`。

- [x] **Track 10C（优化 `aggregate/execute/` 显式构造 + 消除 `publish.zx` / `ast/log/append*.zx` 入口按值拷贝）**
    - **OWNS**: `packages/genz/src/analysis/expressions/aggregate/execute/**`, `packages/genz/src/analysis/lower_state/emit/publish.zx`, `packages/genz/src/ast/log/append.zx`, `packages/genz/src/ast/log/append_expressions.zx`
    - 已落地并验证编译通过。

---

## 十一、Round 11 — 彻底消除 `Debug` 10.3 MB 单函数栈爆 + 冲刺 `smoke_stage1.py <= 11.5s`（3 轨严格互斥并行）

> `w566-s2`（`13.97s / 434 MB`，仅差 `1.97s` 达标）实测反汇编与 `40,339` 样本 `SIGPROF` 精确锁定最后瓶颈：
>
> 1. **`Debug` 栈溢出唯一元凶**：`tasks/parallel/execute/run.rx`（2,115 行单函数）在 `Debug` 下单帧独占 **`10.30 MB`**（直接突破 macOS 8 MB 栈上限！）、`ReleaseSmall` 下单帧仍占 **`2.91 MB`**（其余全部 10 帧合计仅 `3.1 MB`）；拆分为 6 个内聚 `<= 360L` 子分发器可将 `Debug` 栈压至 `~4.5 MB`（安全通过 8 MB）并将 `ReleaseSmall` 栈帧压低 `15×`；
> 2. **热驱动剩余 `_memcpy`（`step_expr` `3.26%` + `step_once` `1.28%` + `step_regular` `0.84%` + `push/pop_regular_frame` `1.19%` + `resume_regular` `0.42%` + `handle_start_result` `0.40%`）**：`step_expr.rx` `<Default>` 仍经 `step_once` 走 `handleStart`、`step_regular.rx` 做多余 `6.9 KB` `strip_dispatch` 且 `StartRegular` 仍传 `2,960 B` `resume: null`、`RegularFrame` 携带 `4,168 B` `dispatch` 使 `resume_regular.Output` 达 `13.5 KB`；
> 3. **非嵌入式调用入参冗余 `state_reference_`（占全部剩余 `1.48%` `_memset`）+ `publish.zx -> appendPublication -> appendExpressions` 多跳拷贝（`1.20%` `_memcpy`）**：`borrowing/select.zx` 对 `!embedded` 的单点调用入参仍发 `var state_reference_N = undefined;`，而 `callValue(&operand_N)` 本身已是指针传参；`publish.zx` 表达式快路径经 `appendPublication` 多拷 `4.14 KB`。

- [x] **Track 11A（将 2,115 行 `tasks/parallel/execute/run.rx` 拆分为内聚 `<= 360L` 子分发器，根治 `Debug` 10.3 MB 栈溢出与 `ReleaseSmall` 2.91 MB 栈帧）**
    - **OWNS**: `packages/genz/src/analysis/tasks/parallel/execute/**`
    - 已落地（拆为 `run.rx` 169L + 13 个 `dispatch_*.rx` 子分发器，全部 `<= 291L`），修复 5 处 fallthrough/value_mode 所有权路径后 `Debug` `test-zc-zero-copy` 彻底消除 8 MB 栈溢出。

- [x] **Track 11B（`step_expr.rx` 直调 `handleStart` + 删 `strip_dispatch` + `step_start_regular` 消 `resume: null` + 瘦身 `RegularFrame` 与 `resume_regular.Output`）**
    - **OWNS**: `packages/genz/src/analysis/functions/body/execute/driver/**`, `packages/genz/src/analysis/expressions/driver/**`
    - 已落地：`RegularFrame` 瘦身 `-5,748 B`（`8,640 B -> ~2,892 B`）、`CompactRegularFrame` `~4.5 KB -> ~450 B`、删除 `strip_dispatch.zx` 与死 `dispatch_works`/`dispatch_actions` 字段、`step_expr.rx` 冷分支入 `step_expr_cold.rx` 且 `<Default>` 直调 `handleStart`。

- [x] **Track 11C（`borrowing` 仅对 `embedded` 结构生成 `state_reference_` 消除剩余 `_memset` + `publish.zx` 表达式直通快路径跳过 `4.14 KB` `appendPublication`）**
    - **OWNS**: `packages/genz/src/analysis/state/borrowing/{select,select_fixpoint}.zx`, `packages/genz/src/analysis/lower_state/emit/publish.zx`, `packages/genz/src/ast/log/{index,append,normalize_expression}.zx`
    - 已落地并两阶段实测：`w566-s2` 空闲 `smoke_stage1.py` 再降 `-0.83s`（`13.97s -> 13.14s`、`max_rss=435 MB`），全局 `_memset` 降至 **`0.98%`**，`Debug` `test-zc-zero-copy` 零栈溢出（19/21 PASS，仅新增 2 条 ZC-2 单测待对齐）。

---

## 十二、Round 12 — 消除 `visit_levels` 帧栈重分配（`16.2%` CPU + `7%` `reserveExclusive`）+ 消除 `step_expr` `8.3 KB` `.omit("emit")` 与 `handle_return` `928 B` 拷贝 + 补齐嵌套 `callThread` 更新与 ZC-2 测试（3 轨严格互斥并行，目标 `wall <= 11.2s` 且 `Debug` 21/21 全绿）

> `ZXC_PROFILE=1`（`w565-stage3` vs `w566-s2` 逐阶段毫秒对照）+ `38,776` 样本 `SIGPROF` + `objdump` 反汇编精确锁定全部剩余开销：
>
> 1. **`05c1_settle_done`（`2,114 ms`）**：`mod_uwauw1ps.callValue`（`uniqueness/function/levels/visit_levels.zx`）独占全编译器 **`16.22%`** CPU（单条 `stp x15, x14, [x12]` 占 **`11.27%`**，因每次 `visit()` 从 `frames: []` 重新申请 arena 页触发大量内核缺页中断、`7.03%` `reserveExclusiveRaw+copyBytesLarge` 与每体 3–5 MB 瞬态内存分配）；`visit()` 退出时 `frames` 已天然为空（`.pop()` 完整保留 `.ptr/.cap`），沿 `settle_simple` / `settle` + `settle_slot` 复用同一 `frames` 缓冲可消除绝大多数缺页与扩容复制，预计直降 **`-1.0s ~ -1.4s`**。
> 2. **`06b_funcs_done`（`5,212 ms` vs 基线 `2,027 ms`）**：
>     - `step_expr.rx`（`_exec_mod_hafe1wdn_callThread`，`#1 _memcpy` `2.88%`）在每次 `StartRegular`/`ResumeRegular` 对 `Parallel.Dispatch` 调 `.omit("emit")` 构造 `4,168 B` `DispatchNoEmit` 再拷贝进 `handle*Result` 入参（每步 **`8.3 KB`** 冗余拷贝），且每次 `Return*`/`<Default>` 的 `{ ...$in, emit: { ...$in.emit, lower: X } }` 把整个 `emit` 拷贝进临时 `z_upd_*` 再回拷 `in.emit`（`1.2 KB/step`）；
>     - `handle_return.zx`（`mod_83nan583`，`#5 _memcpy` `0.76%` + `#1 _memset` `0.24%`）14/16 分支根本不读 `program`/`body`，但每次 `ReturnValue` 都按值拷贝 `928 B` `ActiveBody` 且表达式 `match` 把 2 个 `state_reference` 槽位提升至函数顶层；`handle_start.zx`（`mod_ke0zmej8`）同样有 6 个顶层 `state_reference` 槽位。
> 3. **2 条新增 ZC-2 回归测试待修复**：`zc2_borrowing_test.zig` 新增的 Test 5（`block-scoped reference_storage`）与 Test 6（`entry-owned read-only struct`）在 `Debug` 首次执行时触发断言失败，需核查根因（`emitModules` 生成函数名 / `borrowing/collect.zx` 边界入参）并严格修绿（严禁放宽断言）。

- [x] **Track 12A（`uniqueness/function/levels`：`visit_levels` 与 `visit_tracked` 复用 `frames` 栈缓冲，消灭 `16.2%` 缺页与 `7%` `reserveExclusive`）**
    - **OWNS**: `packages/genz/src/analysis/uniqueness/function/levels/**`
    - 已落地并一次编译通过（零所有权冲突）；`05c1_settle_done` 下降 `-149ms`（`2,114ms -> 1,965ms`），并实测暴露剩余 `3–5 MB/body` 的 `visit` 分配几乎全部来自 `summary/{contributions,outputs}.zx` 仍调用 `visit_plain`（`frames: []`）。

- [x] **Track 12B（`expressions/driver` + `body/execute/driver`：消灭 `8.3 KB` `.omit("emit")`、`handle_return` `928 B` `ActiveBody` 拷贝与 `handle_return`/`handle_start` 顶层 `_memset`）**
    - **OWNS**: `packages/genz/src/analysis/expressions/driver/**`, `packages/genz/src/analysis/functions/body/execute/driver/**`
    - 已落地并验证：`DispatchNoEmit` 全仓清零，`step_expr.rx` 生成代码缩小近 3×（`71.3 KB -> 25.8 KB`），`06b_funcs_done` 再降 `-355ms`（`5,212ms -> 4,857ms`），空闲 `smoke_stage1.py` 降至 **`12.89s`**（距 `<= 12.0s` 仅差 `0.89s`）。

- [x] **Track 12C（排查 `zc2_borrowing_test.zig` 2 条新增测试根因 + `object_update` 嵌套 `callThread` 原地字段更新优化）**
    - **OWNS**: `packages/test/tests/ownership/zc2_borrowing_test.zig`, `packages/test/tests/ownership/zc3_thread_update_test.zig`, `packages/genz/src/analysis/state/borrowing/**`, `packages/genz/src/analysis/object_update/**`
    - 已精准锁定 2 条 ZC-2 测试失败根因（Test 5 因缺少容量原语未进 `state_active`、Test 6 因 `frozen.zx` 在 `borrowing/plan` 前将无增长列表的入口只读结构标为 `boxed`），并落地通用多层嵌套 `object_update/emit/{inspect_nested,expand_nested,clear_type_origin}.zx` 与 `zc3_thread_update_test.zig`。

---

## 十三、Round 13 — 收口 `summary/{contributions,outputs}` 帧栈复用（直打 `1,965ms` `05c1_settle_done`）+ 修复 `inspect_nested` `unboxed` 过滤与 2 条 ZC-2 测试（2 轨严格互斥并行，冲刺 `wall <= 11.4s` 且 `test-zc-zero-copy` 23/23 全绿）

> Round 12 `ZXC_PROFILE=1` 与生成 Zig 实证：
>
> 1. `summary/contributions.zx` 与 `summary/outputs.zx` 是全仓唯一仍经 `visit_plain.zx`（每次新建 `frames: []`）调用 `visit_levels` 的高频循环，占 `05c1_settle_done`（`1,965ms`）绝大多数的 `3.5–4.9 MB/body` 分配与内核缺页；直接改为复用单函数体 `frames: Frame[]`（并顺手接通 `plan/{flags,growth_flags,renewal_keys,buffer_flags}.zx`、删除 `visit_plain.zx`）预计单点直降 **`-1.0s ~ -1.4s`**；
> 2. `object_update/emit/inspect_nested.zx:66` 误把 `flagAt(environment.unboxed, type_idx)` 当作排除项（而 `match/root.zx` 不排除 `unboxed`）且 `checkEvaluation` 未放行 `evaluated == true`，导致 `EmitState`（`unboxed = true`）在 `step_expr.rx` / `step_expr_return.rx` 中仍退回 `var z_upd_ = ((in).*).emit` 拷贝；
> 3. 修复 `zc2_borrowing_test.zig` Test 5（使用 `Array.withCapacity(4)` 进入 `state_active = true` 严格验证分支内 `var state_reference_`）与 Test 6（`state/select.rx` / `frozen.zx` 放行 `entry_readonly` 结构不被提前 `boxed`），并将 `zc3_thread_update_test.zig` 接入 `packages/test/build.zig`。

- [x] **Track 13A（`uniqueness/function/{summary,plan}` 接通 `visit_levels` / `query_reuse` `frames` 复用并移除 `visit_plain.zx`）**
    - **OWNS**: `packages/genz/src/analysis/uniqueness/function/summary/**`, `packages/genz/src/analysis/uniqueness/function/plan/**`, `packages/genz/src/analysis/uniqueness/function/levels/index.zx`, `packages/genz/src/analysis/uniqueness/function/levels/visit_plain.zx`
    - 已落地并验证：`visit_levels` 自占比暴降 **18×**（`16.22% -> 1.07%`），总采样量下降 **15.2%**（`38,776 -> 32,889`），`05c1_settle_done` 降至 `1,842ms`（较基线 `2,139ms` 快 `297ms`）。

- [x] **Track 13B（修复 `inspect_nested.zx` 使 `EmitState` 嵌套更新真正命中 `((in).emit).lower = ...` + 放行 `entry_readonly` 不被 `frozen.zx` 拦截 + 修绿 ZC-2 Test 5/6 并接入 `zc3_thread_update_test.zig`）**
    - **OWNS**: `packages/genz/src/analysis/object_update/**`, `packages/genz/src/analysis/state/select.rx`, `packages/genz/src/analysis/state/frozen.zx`, `packages/test/tests/ownership/zc2_borrowing_test.zig`, `packages/test/tests/ownership/zc3_thread_update_test.zig`, `packages/test/build.zig`
    - 已落地并补充修复 `resume.rx` 回退完成路径与 `borrowing/collect.zx` `frozen` 构造闭包健全性；`step_expr_return.rx` 实测生成纯原地 `((in).emit).lower = z_upd_...`（零 `var z_upd_`），`Debug` `zc2-borrowing-tests` **6/6 全绿**（`test-zc-zero-copy` 23/24 PASS，仅 `zc3` 第 3 条被内联的 `handle_src` 触发字面匹配），空闲 `smoke_stage1.py` 降至 **`12.64s`**（仅差 `0.64s`）。

---

## 十四、Round 14 — 清除 `380 B` 死 `ConstructEnv`、瘦身 `PendingState`（`2.9 KB -> ~1.4 KB`）、消除 `visit_levels` `2.6%` 拷贝与 `convert` 并修绿 `zc3` 第 3 条（3 轨严格互斥并行，冲刺 `wall <= 11.4s` 且 `Debug` 24/24 全绿）

> Round 13 `32,889` 样本 `SIGPROF` + ABI 类型字节精确剖析锁定最后 3 块高信噪比收益（仅差 `0.64s` 达标，本轮目标直砍 `-1.3s ~ -2.0s`）：
>
> 1. **`visit_levels.zx`（`mod_uwauw1ps` `#2 _memcpy` `1.49%` + `convert__func_1105/1106` `1.10%` + 自耗时 `1.07%` = `3.66%`）**：在缓存命中检查前按值拷贝 `context`（`~500 B`）与 `body`（`~400 B`），且 `const expressions = body.expressions` 每次调用触发 `typ_Expressions -> val_Expressions` 转换（`1.10%`），循环内 `resolve({ body, ... })` 每步重复拷 `400 B` `body`。
> 2. **`LowerState.env.construct?: ConstructEnv`（`380 B`）100% 为死代码**：实测 `construction/prepare/borrow.zx` 仅读 `state.cache.borrowed`、`construction/shape.zx` 仅读 `state.cache.types`，`ConstructEnv` 6 个大表字段全仓零读取，却白白膨胀每个 `LowerState`（`1,099 B -> 719 B`，**-35%**）、`EmitState`、`Parallel.Dispatch`、`Parallel.Evaluation` 与所有 `handleReturnFast`/`handleStart`/`openRegular` 传参。
> 3. **`PendingState`（`2,916 B`）撑大 `Parallel.Dispatch` 至 `6,872 B`**：仅 3 个变体撑爆联合体——`Scope.step.CollectWork`（`2,887 B`，重复存 `work: 535 B` + 冗余 `source: 599 B`）、`Loop.Exit.Projection`（`1,954 B`）与 `Collection.progress`（`1,827 B`，两个互斥可选字段 `arguments?` `942 B` + `target?` `885 B` 未合为 tagged union）；瘦身至 `<= 1,450 B` 将为全热链每次表达式步省下 `~1.5 KB × 5`。

- [x] **Track 14A（`uniqueness/function/levels`：`visit_levels`/`visit_tracked` 缓存命中前移、消除 `convert__func_1105` `1.10%` 与 `resolve` 每步 `400 B` `body` 拷贝）**
    - **OWNS**: `packages/genz/src/analysis/uniqueness/function/levels/**`
    - 已落地：将缓存命中早退移至 `visit_levels.zx` 与 `visit_tracked.zx` 顶部（早于读取 `environment.context`/`body`），去除 `const expressions = body.expressions` 整表转换，改为透传 8B `*const Environment`。

- [x] **Track 14B（彻底删除 `380 B` 死 `ConstructEnv`，使 `LowerState` 直降 `-42%` 并连带瘦身 `EmitState`/`Dispatch`/`handle*` 全热链）**
    - **OWNS**: `packages/genz/src/analysis/lower_state/**`, `packages/genz/src/analysis/construction/**`, `packages/genz/src/analysis/module/workflow/execute/driver/**`, `packages/genz/src/analysis/functions/body/execute/driver/**`, `packages/genz/src/analysis/state/conversion/**`
    - 已落地：删除 `ConstructEnv` 与 5 个全仓零读取死字段（`ProgramEnv.{slot_counts,slot_first,transfers}`、`LowerState.{native_names,uniqueness_flags}`），`LowerState` 从 `1,099 B` 降至 `~640 B`（`-42%`）。

- [x] **Track 14C（瘦身 `PendingState` `2,916 B -> ~1,310 B`：`Collection.progress` 改 tagged union + 瘦身 `Scope.step` 与 `Loop.Exit.Projection` + 修绿 `zc3_thread_update_test.zig` 第 3 条）**
    - **OWNS**: `packages/genz/src/analysis/collections/workflow/**`, `packages/genz/src/analysis/scope/**`, `packages/genz/src/analysis/iteration/**`, `packages/genz/src/analysis/tasks/parallel/execute/**`, `packages/test/tests/ownership/zc3_thread_update_test.zig`
    - 已落地：`PendingState` 缩减 `-1,606 B`（`2,916 B -> ~1,310 B`），修绿 `zc3_thread_update_test.zig` 第 3 条，全部 24/24 `Debug`/`ReleaseSafe` `test-zc-zero-copy` 全绿。

- [x] **主控串行两阶段验证（`stage1` + `stage2` 实测 `Debug` `test-zc-zero-copy` 24/24 全绿且 `smoke_stage1.py <= 12.0s`）、三阶段逐字节不动点（`ReleaseSmall`）与全量验收推送**：
    - 已完成冷态 `ReleaseSmall` 三阶段逐字节不动点 `w566-stage2 == w566-stage3`（SHA-256 `b5c8587431f6a54d84c4379d0fd29a97f6baf1ee0b4c34b5d20e3fb44d2fc0ba`，`14,929,280 B` / `14.24 MB`），连续 3 次空闲隔离 `smoke_stage1.py` **`11.38s / 11.53s / 11.67s`**（均值 `11.53s`，峰值 RSS `439–440 MB`），全量回归矩阵、lint 与未引用清零全绿，晋升 `w566-stage3` 为新 `stage0`。
