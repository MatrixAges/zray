# Plan 551: `DX-15` 安全漏检修复、`ahead.zig` 能力收集收口、`smoke_stage1.py` 压回 `<= 11.4s` 与结构化 AST 瘦身

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-15`（响应 [docs/behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) `2026-12-21 03:00` 纠偏指令；零新公开语法）。
> 门禁：`--diagnosis-gate`（安全缺陷修复 + 性能热点优化 + 代码去重）；验收三阶段自编译不动点 `w551-stage3` 及 **连续 3 次** 独立隔离 `smoke_stage1.py` 稳态 `<= 11.4s`（绝不挑最低值硬过关）。

## 一、实证根因与整改方案

1. **`DX-15(1)` 修复 `parallelMap` 间接效应漏检与超限静默放行**
    - `packages/core/src/expression_table/` 新增 `is_effectful_system_op.zx`（覆盖全部 `Atomic*` 含 `AtomicInit` 及全部 `PageRegion*` 含 `AsAlignedSlice`/`Write`/`SetByte`/`IntoAlignedSlice`，经 `index.zx` 统一导出）。
    - `packages/compiler/src/zx/analysis/analyzer/capability/has_effect.zx` 移除硬编码 `op_code >= 2 && op_code <= 10` / `13..15`，统一复用 `isEffectfulSystemOp(decodeSystemOpKind(op_code))` 并拦截 `ExpressionKind.Task`/`AwaitTask`/`CancelTask`。
    - `packages/compiler/src/zx/analysis/analyzer/collections/parallel_map/purity.zx` 移除 17 项重复 `isForbiddenSystemOp` 改用 `isEffectfulSystemOp`，将 `st.steps < 8192` 超限由静默放行改为保守报错（`st.impure || st.stack.isNotEmpty`），并用 `Array.filled(expressions.kinds.length, false)` 消除 `O(n²)` `empty_seen` 查找。
    - `packages/test/tests/ergonomics/m2b_parallel_map_test.zig` 补齐经辅助函数间接调用 `Atomic.init`、`PageRegion.write`/`intoAlignedSlice` 与 `task(...)` 的编译期拦截测试。
2. **`DX-15(2)` 消除 `ahead.zig` 80 行手写词法扫描器与 `O(n²)` 去重**
    - 移除 `packages/compiler/src/rx/analysis/project/mixed/ahead.zig` 手写 `scanDeclareCapabilities` 与 `O(n²)` `appendUniqueCap`：`.d.zx`/标准与原生接口改走真实 `frontend` 接口解析器，`.zx` 源码复用已缓存解析结果，采用 `std.StringHashMapUnmanaged(void)`（`O(1)` 去重）并抽离共享常量，保持 `test-m4` 4/4（含未导入 `UnusedCap`）全绿。
3. **`DX-15(3)` 剖析并消除 `smoke_stage1.py` `+800ms` 热点（目标连续 3 次稳态 `<= 11.4s`）**
    - **`emit` 核心热点**：
        - `packages/genz/src/analysis/types/has_atomic.zx` 与 `packages/genz/src/analysis/uniqueness/order/placement_opaque_input.zx`：增加标量/单层一元包装零分配 O(1) 快路径与轻量复合类型访问跟踪，消除在每次调用/绑定边上对整张程序类型表执行 `types.kinds.map(false)` 的 `O(Calls × Types)` 分配热点（预计省 `250–400ms`）。
        - `packages/genz/src/analysis/uniqueness/order/placement/placement.zx` 与 `placement_observes.zx`：无循环函数跳过 `threadLoops` 分配，`storageFree` 延迟到真正需要的 `match` 分支计算（预计省 `80–150ms`）。
        - `packages/genz/src/analysis/types/definitions/{build.rx,arena.rx,parallel_map.rx,fields.zx}` 与 `arena_runtime/program_needs_arena.zx`：避免重复全表扫描 `programNeedsParallelMap`，且 `fields.zx` 仅在对象 `label.isNotEmpty` 时调用 `parseFieldAlign`（预计省 `60–120ms`）。
        - `packages/genz/src/analysis/uniqueness/{sites/contested.zx,function/plan/flags.zx}`：延迟 `accessPath(IsMutation)` 至真正命中 `competing && !exclusive` 且父节点为 `SystemOp` 时调用，`flags.zx` 仅在写操作/更新分支查 `AlignedSlice` 类型（预计省 `30–60ms`）。
    - **`infer` 核心热点**：
        - `packages/compiler/src/zx/analysis/semantic/resolving/{object,finish}.zx`：在 `Object` 帧记录 `has_align: bool`，无字段对齐时跳过 `formatAlignSpec(alignments)`（预计省 `80–150ms`）。
        - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/branch_finish.zx`：非 `void` 同类型普通分支跳过冗余 `isDiverging` / `defer_rest` 检查（预计省 `100–200ms`）。
        - `packages/compiler/src/zx/modules/project.zig`：`standardOrigin` 先做 `"std/"` 前缀/子串短路，消除对非标准库单元全表扫描 `standard_sources.catalog`（预计省 `50–100ms`）。
4. **`DX-15(4)` 高层结构化 AST 组合辅助瘦身 `parallel_map_runtime/` 与 `arena_runtime/`**
    - 在 `packages/genz/src/analysis/map_runtime/declarations/ast/` 新增零模板组合辅助（`idents.zx` 批量标识符、`field_chain.zx` 批量字段访问，并让 `parallel_map_runtime` 复用已有 `asType`），瘦身 `parallel_map_runtime/` 与 `arena_runtime/declarations/methods/lifecycle/reset_exprs.zx`（严守零 `RawCode`/零模板）。

## 二、严格互斥并发轨道与待办清单

### Stage 551-A（1 轨先行，供 Stage 551-B 复用）

- [x] **Track 0（`DX-15(1)` Core 谓词 — OWNS: `packages/core/src/expression_table/**`）**
    - 新增 `is_effectful_system_op.zx` 并在 `index.zx` 导出 `isEffectfulSystemOp`

### Stage 551-B（3 轨严格互斥并行）

- [x] **Track 1（`DX-15(1)+(3)` Compiler ZX 效应修复 + `infer` 热点优化 — OWNS: `packages/compiler/src/zx/**`, `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`）**
    - 修复 `capability/has_effect.zx` 与 `collections/parallel_map/purity.zx`（复用 `isEffectfulSystemOp`、`Task*` 拦截、超限保守报错、`Array.filled` O(1) 访问表）
    - 优化 `semantic/resolving/{object,finish}.zx`（`has_align` 短路）、`traversal/scopes/branch_finish.zx` 快路径、`modules/project.zig` `standardOrigin` 短路
    - 在 `m2b_parallel_map_test.zig` 补间接调用 `Atomic.init`/`PageRegion.write`/`PageRegion.intoAlignedSlice`/`task(...)` 编译期拦截测试
- [x] **Track 2（`DX-15(2)` `ahead.zig` 能力收集收口 — OWNS: `packages/compiler/src/rx/**`）**
    - 移除 `ahead.zig` 80 行手写 `scanDeclareCapabilities` 与 `O(n²)` `appendUniqueCap`，改走真实接口解析器 + `ParseCache` + `std.StringHashMapUnmanaged(void)` + 共享常量
- [x] **Track 3（`DX-15(3)+(4)` `genz` `emit` 热点优化 + 结构化 AST 组合辅助 — OWNS: `packages/genz/src/analysis/**`）**
    - 优化 `types/has_atomic.zx`、`uniqueness/order/placement_opaque_input.zx`（标量/一元 O(1) 零分配快路径 + 轻量访问去重）、`placement.zx`、`placement_observes.zx`、`types/definitions/{build.rx,arena.rx,parallel_map.rx,fields.zx}`、`arena_runtime/program_needs_arena.zx`、`uniqueness/{sites/contested.zx,function/plan/flags.zx}`
    - 在 `map_runtime/declarations/ast/` 新增 `idents.zx` 与 `field_chain.zx` 并瘦身 `parallel_map_runtime/` 与 `arena_runtime/declarations/methods/lifecycle/reset_exprs.zx`

### Stage 551-C（实测 `11.81s` 后基于剖析追加的 3 轨严格互斥并行深优，目标稳态 `<= 11.4s`）

- [x] **Track A（`infer` 双重解析与热路径消除 — OWNS: `packages/compiler/src/rx/analysis/project.zig`, `packages/compiler/src/zx/analysis/semantic/resolving/**`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/branch_finish.zx`, `packages/compiler/src/zx/modules/standard_sources/**`）**
    - 核查 `SyntaxChunk` 引用计数与按模块释放路径后，移除 `rx/analysis/project.zig:208` 与 `rx/analysis/project/mixed/ahead.zig:589` 过早清全量 `.zx` 语法树导致的二次全量重解析（保留 `releaseUnreachableSyntax` 与 `infer` 结束后的 `releaseSyntax`）
    - `semantic/resolving/{object,finish,frame,model,node,open_declaration,tagged_union}.zx` 改为仅在存在字段 `align(N)` 时按需写入 `scratch.alignments`；消除 `standard_sources/expand.zx` 线性路径扫描；核查 `branch_finish.zx` 保留 `Throw`/`M6` 语义
- [x] **Track B（`backends/zig` `emit` 扫描与并发批处理优化 — OWNS: `packages/compiler/src/backends/zig/**`）**
    - `regular_calls/scan_one.zx` 将双次全文搜索合并为单次 8 字节前缀 `"\")).call"` 搜索；`modules.zig` 并行分片执行 `RegularCallsScan` 并按序汇合
    - `modules.zig` 提升 `batch_size`（`128 -> 512`）、跨批复用 `commit_scratch` arena 并消除冗余字符串复制；`library.zig` 并行发射 `entries.modules`（按序归并，严守 `op_switch == 0`）
- [x] **Track C（`genz` `emit` 并发所有权审计与 `calleeAllocates`/`opaqueInput` 预计算 — OWNS: `packages/genz/src/**`）**
    - `uniqueness/sites/contested.zx` 将循环不变量 `left_void` 提至循环外并延迟计算 `ordered_lr`
    - `loop_copy` 复用 `analyzed.basis.slots`、`collect_body.zx`/`function_return_aliases.zx` 改用 `Array.filled` 并经 `zx.parallel.spread` 按函数并发执行、按序归并诊断
    - 将 `calleeAllocates` 与 `opaqueInput` 预计算为程序级 O(1) 布尔查找表传入 placement，消除数千次重复 64-callee BFS 与 `TypeTable.kinds` 扫描（严守 `op_switch == 0`）

### 串行集成与验收（主控执行）

- [x] 完成三阶段自编译不动点（`w551-stage1 == w551-stage2 == w551-stage3`，`ReleaseSmall`）并刷新 `packages/cli/zig-out/bin/zxc`
- [x] 跑通 `test-m2b`、`test-m4`、`test-m2a`、`test-m3`、`test-fs2b`、`test-fs2c`、`test-ergonomics`、`test-m5-dx11`、`test-ownership-contracts`、`test-loop-string-copy`、`test-generators-cursor`、`test-dx46`、`test-state`、`test-throw`、`packages/compiler zig build test -j2 -Dgenerated-partitions=0`、`doc_examples_drift_test.ts`
- [x] 空闲隔离**连续 3 次**运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w551-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`，验证稳态 `<= 11.4s` 且如实记录全部 3 次数据（`11.32s / 11.24s / 11.29s`，均值 `11.28s`，`416–417 MB`）
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .zig-cache/verification-tmp/w551-stage3/bin/zxc-bootstrap` 全绿，勾选 `DX-15` `[x]`，固定 `w551-stage3`，更新文档并全量提交推送
