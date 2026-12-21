# Plan 547：M5 精准零语法自动区域回收 + DX-11 `copy(x)` 快路径 + DX-12 零分配回滚与类型世代统一

> 目标：合并收口 3 项同属零新公开语法、聚焦 `genz` 与 `compiler/mixed` 内存效率及稳健性的里程碑任务（`M5-1..3`、`DX-11`、`DX-12`），走 `--diagnosis-gate` 一次性集中验证并晋升新 `stage0`（`w547-stage3`），严禁放开 `placement_candidate.zx:53-60` 非循环非状态守卫，严禁触碰无关业务 Zig 迁移。

## 并行执行轨道与严格互斥 `--owns` 边界

> 并发调度：主控通过内置 `invoke_subagent(TypeName="self", Model="inherit", Workspace="inherit")` 并发派发 3 轨（严禁 worktree、严禁子代理运行 `zig build` 或无路径 `zxc format --write`；完成即 `manage_subagents(Action="kill")`）。`packages/test/build.zig` 与文档/收口由主控在集成阶段串行统一修改。

### 轨道 1（`M5-1` + `DX-12(1)`）：`zx_abi.zx.Arena` 有上限回卷/小栈快路径 + `placement_call.zx` 误建修复 + `genz/src/zx/` 零分配回滚

- **OWNS**：
    - `packages/genz/src/analysis/arena_runtime/**`
    - `packages/genz/src/analysis/uniqueness/order/placement_call.zx`（及按需新增辅助 `packages/genz/src/analysis/uniqueness/order/callee_allocates.zx`）
    - `packages/genz/src/zx/expression_map.zig`
    - `packages/genz/src/zx/members.zig`（核查所有 `members.remove` 调用点与 `genz/src/zx/` `defer` 路径 `catch unreachable`）
    - 新增测试文件：`packages/test/tests/ownership/m5_arena_test.zig`（仅新建测试文件，不改 `packages/test/build.zig`）
- **待办清单**：
    - [x] **`M5-1a`（`zx_abi.zx.Arena` 带上限 `reset(limit)` + 1 KiB 小栈内联快路径）**：
        - 为 `zx_abi.zx.Arena` 增加 `inline_buf: [1024]u8 align(16) = undefined` 与 `inline_end: usize = 0` 字段（`init` 不保存指向 `inline_buf` 的自引用指针，按值返回零开销）；
        - `alloc` 在当前无 heap chunk 且请求可在 `inline_buf` 中对齐满足时直接从 `inline_buf` 切分（0 堆分配、0 `deinit` 释放）；
        - `resize` / `free` 正确识别落在 `inline_buf` 地址区间内的指针（支持原地缩小/末尾伸缩与空操作释放，绝不越界访问 chunk 头）；
        - 移植 `packages/core/src/memory/arena.zig:77-97` 的有上限回卷算法新增 `pub fn reset(self: *Self, limit: usize) void`（保留总容量 `<= limit` 的前导 chunk、逐个释放超出上限的突发大块，并重置 `inline_end = 0`、`current = first`、`end = 0`）；
        - 保持现有 `pub fn rewindRetainingCapacity(self: *Self) void` 公开签名兼容（现有 5 处 `returns_test.zig` 源码断言零破坏），方法体直接委托 `self.reset(65536)`（64 KiB 保留上限）；`deinit` 同步清零 `inline_end = 0`；
    - [x] **`M5-1b`（修复 `placement_call.zx` 对不分配函数误建 `zx_iteration_arena`）**：
        - 保持 `placement_call.zx` 对外签名 `Input = [Source, u32]`、`Output = bool` 不变；
        - `core/src/error_effects/expression/may_allocate_aggregate.zx` 会对只读聚合循环/对象保守标 `OutOfMemory`，因此在 `placement_call.zx` 中先检查 `source.functions.expressions[row]`（及可静检的直接/传递纯调用）是否真正含可能堆分配的 IR 操作（`ListOperation` 增长类、`Transform` Map/Filter、`List` 非空、`Template` 非纯字面量、`Unary.Copy`、`Call` 到可能分配函数等），确认为零分配函数时返回 `false`，避免为纯标量/只读函数误建 `zx_iteration_arena`；
    - [x] **`DX-12(1)`（`genz/src/zx/` 零分配回滚）**：
        - 修复 `packages/genz/src/zx/expression_map.zig:64-70` 的 `restoreEntry`：被恢复槽位 `raw = @backingInt(key)` 在 `bind` 时已存在（`raw < self.gens.items.len`），直接原地写回 `self.gens.items[raw]` 与 `self.values.items[raw]`，彻底删除 `self.put(allocator, key, value) catch unreachable`；
        - 核查 `packages/genz/src/zx/members.zig` 中 `remove` / `runInfallible`：若无外部调用者则移除死路径 `remove`/`runInfallible`，若有调用者则改为零分配原地实现或基于 `Checkpoint` 快照恢复；同步审计 `packages/genz/src/zx/` 其余 `defer` 路径确认零可失败 `catch unreachable`；
    - [x] 编写 `packages/test/tests/ownership/m5_arena_test.zig`：覆盖（1）小循环 `<= 1 KiB` 零堆块分配计数断言；（2）大突发分配后 `rewindRetainingCapacity` 经 `reset(65536)` 释放突发块回归测试；（3）非分配纯函数循环不生成 `zx_iteration_arena` 断言；（4）`expression_map` 与 `members` 回滚在 `std.testing.checkAllAllocationFailures` 下零崩溃验证。

### 轨道 2（`M5-2` + `DX-12(2)`）：只读 IO/外部调用逃逸精准判定 + RX `<Loop>` `callThread` scratch 下传 + `mixed/` 统一类型世代入口

- **OWNS**：
    - `packages/genz/src/analysis/uniqueness/order/{placement_observes.zx,placement_model.zx,placement_prefilter.zx,placement_candidate.zx}`（及按需新增辅助 `placement_opaque_input.zx` / `placement_thread_loops.zx`，严禁修改 `placement_call.zx`）
    - `packages/genz/src/analysis/uniqueness/order/placement/placement.zx`
    - `packages/genz/src/analysis/functions/signature/{model.zx,parameters.zx,const.zx}`
    - `packages/genz/src/analysis/functions/body/execute/{placement_request.zx,ordered_placement.zx,signature_request.zx,prelude_request.zx,phase.zx,model.zx}`
    - `packages/genz/src/analysis/functions/prelude/{model.zx,scratch.zx,unused.zx,safety.zx}`
    - `packages/genz/src/analysis/iteration/workflow/execute/{thread_emit.zx,assignment.rx,emission_model.zx,emit_assembly.rx}`
    - `packages/genz/src/zx/functions/body.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/{state.zig,zx.zig,ahead.zig,local_states.zig,state_hooks.zig}`（及 `mixed/` 下任何其余直接写 `state.types` 或复用预分析缓存的文件）
    - 新增测试文件：`packages/test/tests/ownership/m5_rx_loop_scratch_test.zig`（不改 `packages/test/build.zig`）
- **待办清单**：
    - [x] **`M5-2a`（修复 `placement_observes.zx:60-71` 只读外部/IO 参数误标 `Use.Escape`）**：
        - 新增严格安全辅助判断：基于 `source.types` 与 `source.functions.input_types[callee]` 检查入参类型是否包含任何句柄/可变资源类型（`Kind.NativeReference` / `Kind.Atomic` / `Kind.AlignedSlice` / `Kind.PageRegion` / `Kind.Task`；确保像 `publishAstRows(writer, ...)` 这类含 `AstWriter` 句柄的外部调用继续保持 `Use.Escape` 绝不误放行）；
        - 同时检查 `source.functions.store_modes[callee]`（若写入 State 则保持 `Use.Escape`）；
        - 对无句柄入参且不写 State 的外部/IO 调用：当返回类型为 `storage_free`（标量/void/ErrorSet，无法携带入参切片别名）时返回 `Use.Read` 而非 `Use.Escape`；当返回类型非 `storage_free` 时返回 `Use.Borrow`（若返回值本身不逃逸则入参亦不逃逸，否则仍安全逃逸）；
    - [x] **`M5-2b`（修复 RX `<Loop>` `callThread` 0% scratch 命中）**：
        - 严守红线：**绝不放开 `placement_candidate.zx:53-60` 对普通非循环非状态函数启用 `zx_scratch_arena`**，且不影响 FMV SIMD（`callThread` 已被 `fmv/recognize.zx:17` 排除）；
        - 在 `placement_model.zx` 的 `Request` 与 `Input`（不修改 `Source`，与轨道 1 零耦合）增加 `thread: bool`；仅当降低 `callThread` 变体（`source.thread == true`）时置 `true`；
        - `callThread` 统一签名新增第 3 参数 `zx_scratch_allocator: std.mem.Allocator`（定义与跨模块原型均经 `functions/signature/parameters.zx` 统一生成，天然跨分片一致）；
        - 在 `callThread` 函数体内：非逃逸顶层临时分配（含 `Call`/`Transform`/`ListOperation`/`Template`/`List`/`Unary.Copy`）分配至入参 `zx_scratch_allocator`（不嵌套新建本地 `zx_scratch_arena`）；未用到 `zx_scratch_allocator` 时由 `prelude/unused.zx` 自动 `_ = zx_scratch_allocator;`；
        - 在调用方（含 RX `<Loop>` 的 `ExpressionKind.Iteration`）：当循环体直调 `callThread` 且该 callee 经 `placement_call` 判定可能分配（且外层未处于 `tasks` / 嵌套循环禁止区）时，将该 `Iteration` 纳入 `placement.iterations` 以建立 `zx_iteration_arena` + 每轮 `defer zx_iteration_arena.rewindRetainingCapacity()`，并在 `thread_emit.zx` 中按 `scratch` 标志向 `callThread` 传入 `zx_iteration_arena.allocator()`（否则安全回退传入 `allocator`）；
        - 确保安全边界：若 `ListOperation` 对借自入参 `in.*` 的持久列表做潜在原地扩容，绝不把跨迭代持久列表误用 `zx_scratch_allocator` 扩容（验证 `placement_retained.zx` 对入参引用与逃逸流传播完备）；
    - [x] **`DX-12(2)`（统一 `mixed/` 类型表失效与 `type_epoch` 世代管理）**：
        - 在 `packages/compiler/src/rx/analysis/project/mixed/state.zig` 中集中提供 `noteTypesAppended()` 与 `noteTypesRemapped()`（或封装类型表变更辅助）统一执行 `self.types.base_index.invalidate()` 并按需递增 `self.type_epoch`；
        - 将 `zx.zig`、`ahead.zig`、`local_states.zig`、`state_hooks.zig`（及 `mixed/` 其余所有点）的散落 `state.types.base_index.invalidate()` 全部收口到统一辅助，并审计 `ahead.zig` / `reuse.zig` / `zx.zig` 全部预分析与复用接受点确认统一核对 `type_epoch`；
    - [x] 编写 `packages/test/tests/ownership/m5_rx_loop_scratch_test.zig`：覆盖（1）RX `<Loop>` 单步含非逃逸临时列表/字符串/辅助调用时，生成 `zx_iteration_arena`、`callThread(..., zx_iteration_arena.allocator())` 与 `rewindRetainingCapacity()`，且 1,000 次迭代 `CountingAllocator` 堆分配保持常数级（不随迭代次数线性泄漏）且返回状态数据完整无悬垂；（2）ZX `loop` 内对临时字符串/字节切片调用只读外部/IO（如无句柄 `storage_free` 函数）可正确复用 `zx_iteration_allocator`；（3）含 `mutable_opaque` 句柄参数的外部调用仍保守标 `Use.Escape`。

### 轨道 3（`DX-11`）：`copy(x)` 纯标量聚合 `dupe` + 外层骨架浅拷贝快路径 + 20 处绕写迁移 + `cli/build/source.zig` 目录化

- **OWNS**：
    - `packages/genz/src/analysis/growth/**`
    - `packages/genz/src/analysis/expressions/evaluate/{copy_result.zx,operator.zx,unary_result.zx,unary.rx,copy_shallow_check.zx}`（按需新增纯 ZX 判断辅助）
    - `packages/genz/src/zx/expressions/evaluate.zig`（按需向 `unary` 传递浅拷贝判定所需表达式表上下文或标志）
    - 10 份含剩余 20 处 `empty_*.concat(...)` 的源码文件：
        - `packages/compiler/src/zx/analysis/semantic/types/nominal/append_origins.zx`
        - `packages/compiler/src/zx/modules/link/artifact/extend_native_base.zx`
        - `packages/compiler/src/rx/analysis/project/prepare/flow/append.zx`
        - `packages/compiler/src/rx/analysis/project/flow/traversal/descend.zx`
        - `packages/compiler/src/rx/analysis/project/flow/traversal/cases/save_coverage.zx`
        - `packages/compiler/src/rx/analysis/project/flow/traversal/move.zx`
        - `packages/genz/src/analysis/tasks/parallel/execute/record_branch.zx`
        - `packages/genz/src/analysis/aggregate/operands/next_operand.zx`
        - `packages/genz/src/analysis/scope/bindings/iteration_complete.zx`
        - `packages/genz/src/analysis/expressions/tagged_union/resume.zx`
    - `packages/cli/build/source.zig`
    - 新增测试文件：`packages/test/tests/ownership/dx11_copy_fastpath_test.zig`（不改 `packages/test/build.zig`）
- **待办清单**：
    - [x] **`DX-11(1a)`（`copy_slice_preds.zx` 纯标量聚合递归判定 `isPlainData(T)`）**：
        - 在 `packages/genz/src/analysis/growth/declarations/` 新增结构化 comptime 递归辅助 `isPlainData(comptime T: type) bool`（识别 `.int`/`.float`/`.bool`/`.@"enum"`/`.void`/`.vector`，并递归检查 `.array`、`.optional`、`.@"struct"` 全字段、`.@"union"` 全字段，任何 `.pointer`/`.@"opaque"`/slice/Map/Set 返回 `false`）；
        - `copy_slice.zx` 对 `comptime isPlainData(Elem)` 统一直走单次 `try allocator.dupe(Elem, src)`（兼容 `[]const Elem`、`zx.Slice(Elem)`、`zx.List(Elem)`），且保持 `.copy(T, allocator, val, writable)` 生成调用名与现有 `returns_test.zig:2853-2868` 断言 100% 兼容；
    - [x] **`DX-11(1b)`（外层骨架浅拷贝 `copyShallow` 快路径）**：
        - 在 `growth/declarations/` 增加 `copyShallow`（对非 plain-data `List` 仅执行单次外层 `allocator.dupe(Elem, src)` + `owned = writable`，保留内部元素零拷贝共享）；
        - 严格健全判定 `copy(x)` 仅改写外层容器骨架的两种安全场景：（i）`copy(x)` 直接作为外层列表操作（`Push`/`Concat`/`Append`/`With`/`Reverse`/`Sort`/`Splice`）的接收者；（ii）`copy(x)` 作为 `Iteration`（`loop`）初始值或其对象字面量字段，且循环体内对该状态/字段仅存在外层列表操作更新、零深层嵌套元素原地写入且不把该字段单独传入深层可变位置；
        - 严禁对返回顶层 `copy(bundle)` 或存在深层嵌套修改的路径误降级（保障 `returns_test.zig:2895` 深度拷贝语义 100% 不变）；
    - [x] **`DX-11(1c)`（迁移 20 处 `empty_*.concat(x).value` 回 `copy(x)`）**：
        - 逐一核查上述 10 个文件共 20 处绕写的元素类型（确认不包含无法被 `stage0` `w546-stage3` `zx.copy` 编译的 `ReadColumn`/句柄；若存在则说明并安全处理），全部迁回自然可读的 `copy(x)` 并删除无用 `empty_*` 局部常量；
    - [x] **`DX-11(2)`（`packages/cli/build/source.zig` 硬编码文件列表目录化）**：
        - 将 `packages/cli/build/source.zig:98-120` 中 `compiler/src/zx/modules/{compiled/identity,project/target,specifier}` 3 个纯 ZX 子目录的 17 项 `addCopyFile` 评估并替换为 `addCopyDirectory`（确认子目录内无 `.zig` 或冗余未引用文件导致 `unref` 回退）；
    - [x] 编写 `packages/test/tests/ownership/dx11_copy_fastpath_test.zig`：覆盖（1）纯标量结构体/元组切片 `copy(xs)` 仅发生 1 次堆分配（`CountingAllocator`）；（2）嵌套 `string[]` / `u32[][]` 外层 `copy(xs).push(...)` 与 `loop` 外层 `.push` 仅发生 1 次外层分配、子切片指针共享（零深拷贝）；（3）深层嵌套修改场景仍走深度 `copy` 互不污染。

### 里程碑边界确认（`M5-3`）

- [x] 核实并维持 `M5-3` 架构结论：5 个跨请求/驻留缓存文件（`parse_cache.zig`、`resident/{files,state}.zig`、`generate_parser.zig`、`backends/zig/cache.zig`）继续按规划留待 `SH-Phase 3/4` 迁入既有 `State`（`SliceArena`）或 `M2-b` worker 池，不新增函数级局部 scratch。

## 主控串行集成与验收步骤

- [x] 收拢 3 轨交付并立即 `kill` 全部子代理，注册新增 3 份测试文件至 `packages/test/build.zig`；
- [x] 以固定 `stage0`（`.zig-cache/verification-tmp/w546-stage3/bin/zxc-bootstrap`）执行 3 阶段自编译（`w547-stage1 -> w547-stage2 -> w547-stage3`），验证 `stage2 == stage3` 逐字节一致并刷新 `packages/cli`；
- [x] 跑通定向与核心回归测试：`m5_arena_test`、`m5_rx_loop_scratch_test`、`dx11_copy_fastpath_test`、`returns_test` / `test-ownership-contracts`、`test-loop-string-copy`、`test-generators-cursor`、`test-dx46`、`test-state`、`test-throw`、`test-ergonomics`、`packages/compiler zig build test -Dgenerated-partitions=0`（含 `checkAllAllocationFailures`）、`doc_examples_drift_test.ts`；
- [x] 空闲环境单独运行 `smoke_stage1.py --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`；
- [x] 运行 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin packages/cli/zig-out/bin/zxc` 全部 `PASS`；
- [x] 勾选 `docs/todos_self_hosted.md` 中 `M5`、`DX-11`、`DX-12`（零 `Wave *`），写精简 `wave-547.md`、更新 `HANDOFF.md`、固定 `w547-stage3` 并清理旧缓存，单笔 `feat(...)` 提交并推送至 `origin/master`。
