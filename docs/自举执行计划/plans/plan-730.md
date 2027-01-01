# Plan 730 — `DX-137` + `DX-138` 前端有界 `loop` 归纳变量区间传播、`chunk_at` 去重与 `store_boxed` 原地 `mut` 收敛

## 目标与范围

聚焦两项零生产 Zig 膨胀（`PROD_ZIG = +0/-0`）的前端静态区间证明能力完善、标准库位图热循环去冗余分支与 `genz` 状态类型可达性原地 `mut` 收敛：

1. **`DX-137`（前端无符号窄化证明器补齐有界 `loop` 归纳变量上界传播 + `prove_unsigned_narrow` / `chunk_at` 重复辅助收敛 + `std:bitset` 热循环去 `integers.narrow*`）**：
    - **收敛 `minU64` / `typeCap` 重复定义**：在 `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_lookup.zx` 导出 `unsigned_type_caps: u64[] = [max_u64, max_u64, max_u8, max_u16, max_u32, max_u64]` 及 `LoopBound = { symbol: u32, field_index: u32, max_value: u64 }`、`NarrowContext`，并在 `lookupConstSymbol` 中剥离 `local.captures.bindings` 闭包/循环捕获链（至多 8 跳还原外层 `const` 或外层 `loop` 符号）；拆出共享非递归 `FixedArray` 上界求值器 `unsigned_narrow_upper_bound.zx`（统一在出栈处做 `t_cap` 截断），彻底删除 `prove_unsigned_narrow.zx` 与 `unsigned_narrow_binary.zx` 中两份重复的 `minU64` 与 `typeCap`。
    - **预算受控的有界 `loop` 归纳变量上界传播（fail-closed）**：
        - 在 `packages/compiler/src/zx/analysis/analyzer/iteration/model.zx` 的 `IterationFrame` 增加 `field_bounds: LoopBound[]`（进入内层 `loop` 时零拷贝继承外层活跃 `field_bounds`，仅在 `Action.IterationStep` 期间附加当前 `loop` 的受证上界，离开 `Action.IterationStep` 进入 `Action.IterationReturn` 时恢复外层切片）。
        - 新增 `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration/loop_bounds.zx`：对 `!frame.postcondition` 的 `loop`，从已分析的 `while:` 条件 IR 顶层 `LogicalAnd` 合取项提取无符号状态字段（或标量状态）的 `< rhs` / `<= rhs`（及对称 `rhs > s.f` / `rhs >= s.f`）只读上界（要求 `rhs` 不引用 `condition_parameter`，上界由 `upperBound` 静态求得，多合取项对同字段取最小值）；同时以有界非递归 AST 扫描校验 `next:` `StateBlock`——要求参数名未整体覆写、目标字段零 `MutBind`/`ExprKind.Mut` 可变借用，且对该字段的所有 `StateUpdate` 均为单调 `+1`（`s.f += 1` 或 `s.f = s.f + 1` / `1 + s.f`），任何未证写法一律 fail-closed 丢弃。
        - 在 `unsigned_narrow_upper_bound.zx` 支持 `ExpressionKind.Field`（含直接命中 `loop_bounds` 的迭代入口符号，以及经 `scope_bindings` 中 SSA `Object`/`Conditional` 状态重绑定溯源未改写字段；一旦同轮已执行 `s.f += 1`，`pending_fields` 或重绑定 `Object` 自动求得 `max_value + 1` 从而拒绝越界窄化），并在 `coerce.zx` 及 `traversal/{coercion,scopes/binding,scopes/branch_finish,imported/finalize_generic,objects/next,objects/resume}.zx`、`objects/{finish,conform,update_nested}.zx` 透传 `loop_bounds`。
    - **清理 `packages/std/src/bitset/` 可证热循环中的 `integers.narrow*`**：移除 `bitmap/to_array.zx`、`to_array.zx`、`bitmap/select.zx`、`bitmap/to_runs.zx`（全部 9 处）、`container/add_range.zx`、`container/intersect_bitmap_run.zx`、`add_range_closed.zx`（全部 2 处）共 7 个文件 16 处热循环中的 `integers.narrow` / `integers.narrowShort` 与死导入。
    - **收敛 `packages/kit/src/` 双份 `chunk_at.zx`**：合并至单一内部共享辅助 `packages/kit/src/internal/chunk_at.zx`，更新 `persistent_map/{delete_mut,find_leaf,set_mut,split_leaf}.zx` 与 `persistent_set/{add_mut,delete_mut,has,split_leaf}.zx` 导入并物理删除两份重复 `chunk_at.zx`。
    - **单测回归**：在 `packages/compiler/tests/language/{positive,negative}_semantics_test.zig` 增补有界 `loop` 归纳变量窄化正例（`< CONST`、`<= bound`、嵌套 `if` 状态重绑定、双合取收紧）与负例（同轮先 `+= 1` 后越界读取、非单调 `+= 2` / 任意赋值、`return:` 分支不继承 `while:` 真分支上界）。
2. **`DX-138`（收敛 `packages/genz/src/analysis/state/store_boxed.zx` 为零拼接原地 `mut` BFS）**：
    - 以无分配只读检查 `stores.types.is_not_empty || functions.stores.some(...)` 替代循环内 `state.roots.concat(fn_types)` 的 `O(S²)` 整片复制，直接将根类型在线去重推入局部 `mut visited: bool[]` 与 `mut queue: u32[]`。
    - 按顺序对 `program.expressions`、`program.contracts.expressions`、`program.functions.expressions` 直接执行 `scanTable`，消除三表切片 `.concat` 临时数组分配。
    - 在单层 BFS 循环中直接对 `mut boxed`、`mut visited`、`mut queue` 原地更新，对一元类型/`Map` 直接入队 `types.first`/`types.second`、对聚合类型零拷贝复用 `core/type_table/child_slice`（消除每节点 `children({ types, id, deep: true })` 临时切片堆分配与双层 `pick("visited", "queue")` 按值回传）。

## 共享辅助函数唯一归属（`AR-31`）

- `unsigned_narrow_lookup.zx`、`unsigned_narrow_upper_bound.zx`、`traversal/iteration/loop_bounds.zx`、`packages/kit/src/internal/chunk_at.zx`：唯一归属 **轨 A**。
- `packages/genz/src/analysis/state/store_boxed.zx`：唯一归属 **轨 B**。

## 严格互斥并发轨道（`--owns`）

- [x] **轨 A1（`DX-137` 前端有界 `loop` 归纳变量证明器与单测）** — `--owns`:
    - `packages/compiler/src/zx/analysis/analyzer/local.zx`
    - `packages/compiler/src/zx/analysis/analyzer/iteration/`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/`
    - `packages/compiler/tests/language/`
- [x] **轨 A2（`DX-137` `std:bitset` 热循环去 `integers.narrow*` 与 `kit` `chunk_at` 去重）** — `--owns`:
    - `packages/std/src/bitset/`
    - `packages/kit/src/internal/`
    - `packages/kit/src/persistent_map/`
    - `packages/kit/src/persistent_set/`
- [x] **轨 B（`DX-138` `genz/src/analysis/state/store_boxed.zx` 原地 `mut` 零临时分配收敛）** — `--owns`:
    - `packages/genz/src/analysis/state/store_boxed.zx`

## 串行集成与验收步骤（主控执行）

- [x] 冷编三阶段自编译 `w729-stage3 -> w730-stage1 -> w730-stage2 -> w730-stage3`，确认 `w730-stage2 == w730-stage3` 逐字节一致并晋升 `w730-stage3`。
- [x] 使用晋升后的引导器串行验证根构建 `zig build`、`packages/compiler` 单测、`test-standard-bitset`（并核查生成 Zig 热循环无多余 `narrow` 溢出分支）、`test-kit-persistent`、`test-state` 与 `test-state-runtime` 全绿。
- [x] 空载隔离运行 `smoke_stage1.py`、7 清单 `unref == 0`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`。
