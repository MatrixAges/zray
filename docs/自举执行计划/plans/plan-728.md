# Plan 728 — `DX-135` + `DX-136` + `DX-96` + `DX-103`

## 目标与范围

合并四项正交纯 RX/ZX 编译器、代码生成与 Lint 整改任务（走 `--diagnosis-gate`，零改动生产 `.zig`，`PROD_ZIG = +0/-0`，零新增越界，零 `worktree`）：

1. **`DX-135`（`genz` 不逃逸只读 `FixedArray.toArray().slice(...)` / `.includes(...)` 零分配栈借用融合）**：在 `packages/genz/src/analysis/collections/filter_fusion/` 新增并导出 `isBorrowedFixedArrayToArray`（识别底层 `arg0` 为当前作用域可寻址左值链 `Reference`/`Capture` + `Field`/`TupleField`，且经 `0..4` 层单消费 `CollectionKind.Slice` 后仅被纯只读标量/可选标量消费者如 `.includes`/`.indexOf` 搜索 `Scope`、无可变副作用的 `.some`/`.every`/`.findIndex`/融合 `.filter` `Transform` 或 `ExpressionKind.Length` 单次消费的 `SystemOpKind.FixedArrayToArray`）；在 `system_op/{model,emit,fixed_array}.zx` 对该快路径直接生成栈切片借用（`list_layout` 存在时调 `construct(..., value: arg0[0..], owned: false, capacity: null)` 即 `Layout.fromSlice(arg0[0..], 0)`，否则生成 `@as([]const T, arg0[0..])`，`uses_allocator: false`，零 `allocator.dupe`），同步更新 `uniqueness/order/expression_allocates.zx` 与 `arena_runtime/program_needs_arena.zx`，递增 `fingerprint/const.zx`（`v144 -> v145`），并在 `cz1_compact_codegen_test.zig` 补齐零 `allocator.dupe` 与逃逸仍保留 `allocator.dupe` 的正反例断言。
2. **`DX-136`（清零全仓剩余 4 份 `bufContains` 与 3 处遗漏的 `isUnary`/`childSlice` 类型图遍历）**：删除 `check_ref_call_safety.zx`、`count_params.zx`、`has_type_param.zx` 与 `is_discardable_statement.zx` 中的 4 份 `function bufContains(...)`，统一改写为 `buf.toArray().slice(0, len).includes(item)`（直接走轨 A 零分配栈借用快路径）；同时将 `check_ref_call_safety.zx`、`count_params.zx` 与 `is_discardable_statement.zx` 中手写的 `unary` 判定及 `Tuple`/`Object`/`TaggedUnion` 子切片提取统一迁移至 `core/type_table` 的 `Kind`、`isUnary` 与 `childSlice`。
3. **`DX-96`（补齐 RX 类型推断统一报错中的冲突具体类型与缺失字段名上下文）**：在 `packages/compiler/src/rx/analysis/inference/unify/` 的 `View` 透传 `tables: Tables`，扩展 `diagnose.zx`（接收 `view` + `frame`）与 `reject_child.zx`（接收 `cursor` + `scan`），复用 `@zx_analysis/analyzer/expressions/describe_type` 与推断节点形状摘要在 `ConcreteMismatch`、`ConcreteObjectMismatch`、`ConcreteContainerMismatch`、`ConcreteTupleMismatch`、`SequenceMismatch`、`ShapeMismatch`、`TupleMismatch` 及 `Step.MissingField` 报错文案中保持既有前缀同时输出双方具体类型与缺失字段名，并在 `packages/test/tests/rx/inference/` 补齐断言单测。
4. **`DX-103`（收口 `zxc lint` `call-site-type-args` 对内建 State/Hooks 显式类型参数的导入来源与遮蔽判定）**：移除 `packages/lint/src/syntax/style/expression_policy.zx` 中纯按标识符文本放行的词法白名单，在 `walk.zx` 从模块头 `header.imports`（`ImportKind.Enumeration` 且路径为 `"std:state"`）提取合法导入的显式类型参数 API 本地绑定名（支持 `as` 别名），剔除被顶层 `private_functions`/`constants`、当前函数形参或作用域内局部绑定遮蔽的同名标识符后透传至 `expression.zx` → `expression_policy.zx`，并在 `lg1_generics_lint_test.ts` 补齐未导入/本地遮蔽同名 `useState<u64>(...)` 拒收负例及 `"std:state"` 正常/别名导入正例。

## 共享辅助函数与互斥 `--owns` 并发轨道（3 轨并行，`Model="Gemini Hydrogen (High)"`，`Workspace="inherit"`）

唯一新增跨模块辅助 `isBorrowedFixedArrayToArray` 归属轨 A（轨 B/C 不引用该符号）；三轨文件与目录边界严格互斥：

- [x] **轨 A（`DX-135`）** — `--owns`: `packages/genz/src/analysis/collections/filter_fusion/`, `packages/genz/src/analysis/expressions/system_op/`, `packages/genz/src/analysis/uniqueness/order/expression_allocates.zx`, `packages/genz/src/analysis/arena_runtime/program_needs_arena.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`, `packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] **轨 B（`DX-136`）** — `--owns`: `packages/compiler/src/rx/analysis/context/check_ref_call_safety.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/generics/count_params.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/generics/has_type_param.zx`, `packages/compiler/src/zx/ir/canonical/expressions/is_discardable_statement.zx`
- [x] **轨 C（`DX-96` + `DX-103`）** — `--owns`: `packages/compiler/src/rx/analysis/inference/unify/`, `packages/compiler/src/zx/analysis/analyzer/expressions/index.zx`, `packages/test/tests/rx/inference/`, `packages/lint/src/syntax/style/`, `packages/test/tests/semantic_lint/lg1_generics_lint_test.ts`

## 串行验证与收口清单（仅主控执行）

- [x] 根 `zig build`、`packages/compiler` `zig build test`、`packages/cli` `zig build test -j2`
- [x] `packages/test` 目标单测：`test-cz1`、`test-state`、`test-lg2`、`test-rx-inference` 与 `node packages/test/tests/semantic_lint/lg1_generics_lint_test.ts`
- [x] 构建单分区 `ReleaseSmall` `w728-stage1..3`（双独立缓存目录 `w728-stage2 == w728-stage3` 逐字节一致晋升 `stage0`）并空闲隔离运行 `scripts/smoke_stage1.py`，确认 `contains_owned_ref.zx`/`owned_ref/contains.zx` 及新增 4 处 `.toArray().slice().includes()` 生成 Zig 零 `allocator.dupe` 且峰值 RSS 由 `296 MB` 回落至 `291 MB`（`-5 MB`）
- [x] 全仓 7 清单 `--report-unreferenced`（`unref == 0`）、`git grep "function bufContains"` 清零核查、`check_repo_rules.py --base HEAD --check-serve`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`
- [x] 更新 `docs/todos_self_hosted.md`（勾选 `[x] DX-135`、`[x] DX-136`、`[x] DX-96`、`[x] DX-103`）、`docs/自举执行计划/waves/wave-728.md` 与 `docs/自举执行计划/HANDOFF.md`，全量提交并推送 `origin/master`
