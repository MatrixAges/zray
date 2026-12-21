# Plan 548: `M2-a` 独占可写 `AlignedSlice`/`PageRegion` + 栈定长数组 `FixedArray<T, N>` + 结构体字段 `align(N)`

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `M2`（上半段 `M2-a`，纯语言/编译器能力波，`--diagnosis-gate`；完成后晋升 `w548-stage3`，`M2` 总勾选留待下一波 `M2-b` 完成 `items.parallelMap` 后统一勾选）。
> 原则：结构化 AST/IR 零模板、`Zero copy` 独占原地写（非唯一时编译期报 `ownership-conflict`，绝不静默拷贝）、`FixedArray<T, N>` 零堆分配栈数组、`align(N)` 复用 `TypeTable.labels` 零表结构变更、严格互斥 `--owns` 并行执行。

## 一、设计规格与核心边界

1. **`core` IR 契约（Stage 548-A）**
    - `TypeTable` 新增 `Kind.FixedArray = 16`（`kind_fixed_array = 16`，`first = elem_type_id`，`second = N`，`1 <= N <= 1048576`）与字段对齐标签前缀 `align_label_prefix = "align:"`（支持独立 `"align:0=64,2=64"` 及与 `extern:c:` 组合 `"extern:c:Name|align:0=64"`）。
    - `SystemOpKind` 追加 8 项（17..24）：
        - `AlignedSliceWrite` (`slice.write(index: u64, value: T) !void`, `IndexOutOfBounds`, 需唯一)
        - `AlignedSliceCopyFrom` (`slice.copyFrom(offset: u64, src: T[]) !void`, `IndexOutOfBounds`, 需唯一)
        - `AlignedSliceFill` (`slice.fill(value: T) void`, 需唯一)
        - `PageRegionWrite` (`region.write(offset: u64, src: u8[]) !void`, `IndexOutOfBounds`)
        - `PageRegionSetByte` (`region.setByte(offset: u64, value: u8) !void`, `IndexOutOfBounds`)
        - `PageRegionIntoAlignedSlice` (`region.intoAlignedSlice() AlignedSlice<u8, 4096>`, 仿射移动，返回唯一所有权 `AlignedSlice`)
        - `FixedArrayFilled` (`FixedArray.filled(value: T) FixedArray<T, N>`, 零堆分配)
        - `FixedArrayToArray` (`arr.toArray() !T[]`, `OutOfMemory`, 堆拷贝安全返回)
    - `packages/core/src/ast.zig`：`TypeField` 新增 `alignment: u32 = 0`；`packages/core/src/root.zig` 递增 `ir_version: 44 -> 45`。

2. **语法与类型语义**
    - 字段对齐：`align(N) field: T` 与 `align(N) field?: T`（零词法改动，`{ align: u64 }` 继续合法；`N` 为 `1..536870912` 的 2 的幂）。
    - `FixedArray<T, N>`：支持期望类型数组字面量 `[e0, ...]`（编译期校验元素个数 `== N`）、`FixedArray.filled(v)`、`.length`（编译期常量 `N`）、`arr[i]`（越界 `IndexOutOfBounds`）、`loop` 内 `arr[i] = v`（栈原地/值拷贝，零堆分配）与 `.toArray()`。
    - 独占可写 `AlignedSlice<T, A>`：`AlignedSlice.alloc(n)` 与 `PageRegion.intoAlignedSlice()` 产出唯一所有权；`PageRegion.asAlignedSlice()` 保持只读共享视图；对非唯一/借用/别名 `AlignedSlice` 执行 `.write`/`.copyFrom`/`.fill`/`slice[i] = v` 须在编译期拒绝（`ownership-conflict`），不静默拷贝。
    - `PageRegion`：`write(offset, src)`、`setByte(offset, val)` 保持非消耗借用，`intoAlignedSlice()` 仿射消耗（后续使用报 `use-after-move`）。

## 二、互斥执行轨道与任务清单

### Stage 548-A：Core IR 与 AST 底座（1 轨先行）

- [x] **Track 0（OWNS: `packages/core/**`）**
    - `packages/core/src/type_table/{model.zx,const.zx,code.zx,kind.zx,retained.zx,root.zig}` 新增 `Kind.FixedArray`、`kind_fixed_array`、`align_label_prefix` 与字段对齐标签校验支持
    - `packages/core/interfaces/memory/function_descriptors.d.zx`、`packages/core/src/expression_table/{model.zig,decode/system_op_kind.zx,encode/system_op_kind.zx}`、`packages/core/src/error_effects/expression/{intrinsic.zx,may_allocate_aggregate.zx}` 追加 8 项 `SystemOpKind` 与错误效应/`FixedArray` 分配判定，并更新 `model.zig` `SystemOp` 上界校验
    - `packages/core/src/ast.zig` 为 `TypeField` 追加 `alignment: u32 = 0`；`packages/core/src/root.zig` 将 `ir_version` 由 `44` 升至 `45`

### Stage 548-B：Compiler / Lint / Genz / Tests（3 轨严格互斥并行）

- [x] **Track 1（OWNS: `packages/compiler/src/zx/**`, `packages/lint/src/**`）**
    - 前端解析与保留：`parser/types/{model,field,step,add_field,copy_frame,initial,open,object_separator}.zx`、`parser/syntax/native/types.zx`、`parser/syntax/retention/copy/types.zx` 解析上下文前缀 `align(N)`（不改词法器），同步核查 `packages/lint/src/layout/` 格式化兼容
    - 语义类型解析与校验：`semantic/resolving/{node,system_node,wrap,object,finish,model,frame,source/{model,field}}.zx` 与 `semantic/types/validation/{shape,row,children,hashable_key}.zx` 及 `modules/artifact/type_builder/emit_types.zx` 支持 `FixedArray<T, N>` 与 `align:` 标签编码/保留
    - 表达式分析、规范 IR 与所有权：`analyzer/expressions/**`、`analyzer/iteration/update/path.zx`、`ir/canonical/**`、`ir/validate.zig`、`ownership/**` 补齐 8 项 `SystemOpKind`、`FixedArray` 字面量/索引/长度/更新、`AlignedSlice` `slice[i] = v`、`PageRegion.intoAlignedSlice()` 仿射移动及全量 `Kind.FixedArray` 分支
- [x] **Track 2（OWNS: `packages/compiler/src/rx/**`, `packages/genz/src/node.zig`, `packages/genz/src/node/**`, `packages/genz/src/printer/**`, `packages/genz/src/zx/{c_abi_exports,types}.zig`, `packages/genz/src/analysis/{types,page_region_runtime,state,names,host}/`）**
    - `genz/node` + `genz/printer`：`Field.alignment: u32 = 0`（`import_payloads.Plain.bindFields` 按 `@hasField` 兼容缺省 0，零扰动 40+ 既有调用方），`printer/member.zx` 输出 `name: Type align(N),`
    - `genz/analysis/types/**` + `names/fields.zx`：解析 `align:` 标签写入字段对齐、区分对齐结构体哈希摘要，补齐 `Kind.FixedArray` 的 `[N]T` ABI/定义构造（复用 `ExpressionsKind.FixedArrayType`）与全部穷尽分支（含 `state/`、`host/node/napi/`、`compiler/src/rx/`）
    - `genz/analysis/page_region_runtime/**`：在 `PageRegion` 运行时结构中生成结构化 `write`、`setByte`、`intoAlignedSlice` 方法
- [x] **Track 3（OWNS: `packages/genz/src/analysis/{expressions,collections,iteration,uniqueness,loop_copy,growth}/`, `packages/genz/src/zx/expressions/system_op.zig`, `packages/test/tests/ergonomics/m2a_system_memory_test.zig`）**
    - `genz/src/zx/expressions/system_op.zig` + `analysis/{expressions,collections,iteration,growth}/`：降级 8 项 `SystemOpKind`、`FixedArray` 字面量/`filled`/`.length`/`arr[i]`/`arr[i] = v`/`toArray()`（栈上零堆分配）与 `AlignedSlice` `write`/`copyFrom`/`fill`/`slice[i] = v`（`@constCast` 零拷贝原地写）
    - `genz/src/analysis/{uniqueness,loop_copy}/`：将 `AlignedSliceWrite`/`CopyFrom`/`Fill` 与 `AlignedSlice` `ListUpdate` 纳入独占所有权与唯一性检查（`AlignedSliceAlloc` 与 `PageRegionIntoAlignedSlice` 标记为新分配唯一；`PageRegionAsAlignedSlice`、函数入参与别名绑定均在编译期报 `ownership-conflict`，绝不静默拷贝），补齐 `Kind.FixedArray` 在 `is_plain_data`/`copy_value`/`copy_shallow`/`uniqueness` 全分支
    - 新增端到端测试 `packages/test/tests/ergonomics/m2a_system_memory_test.zig`（正例 + 反例：`@alignOf`/`@offsetOf` 缓存行对齐、`CountingAllocator` 验证 `FixedArray` 零堆分配、独占可写 `AlignedSlice`/`PageRegion`、编译期拒绝共享/借用/别名 `AlignedSlice` 写入与 `PageRegion.intoAlignedSlice()` 后使用）

### 串行集成与验收（主控执行）

- [x] 将 `m2a_system_memory_test.zig` 接入 `packages/test/build.zig` 并完成三阶段自编译不动点（`w548-stage1..3`，`ReleaseSmall`，`stage2 == stage3` SHA-256 一致）
- [x] 刷新 `packages/cli/zig-out/bin/zxc` 并跑通 `test-m2a`、`test-ergonomics`、`test-m5-dx11`、`test-ownership-contracts`、`test-generators-cursor`、`test-state`、`test-throw`、`packages/compiler zig build test -j2 -Dgenerated-partitions=0`、`doc_examples_drift_test.ts`
- [x] 独立隔离运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w548-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .zig-cache/verification-tmp/w548-stage3/bin/zxc-bootstrap` 全绿，固定 `w548-stage3`，更新文档并全量提交推送
