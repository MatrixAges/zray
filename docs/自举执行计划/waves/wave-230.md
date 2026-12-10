# Wave 230 归档：P0 Step B 试点 1 —— 显式 `copy(expr)` 语法、结构化 `zxCopy` 运行时与循环 `ZxArena` 路由

- **基线提交**：`master@3d80f2f3b`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **Step B（机制 2 + 机制 3 扩展）** —— 引入上下文敏感显式深复制语法 `copy(expr)`（标量继续按值零分配传递，聚合值显式申请独立深副本），通过 `genz` AST 原语生成 `zxCopy` 家族（含 `@unionInit` 内建节点、结构体/元组/`ZxSlice`/`ZxMap`/`ZxSet`/带标签联合/可选值/单指针递归复制），并在 `loop` / `<Loop>` 内未逃逸时自动路由至零原子单线程 `ZxArena`（`zx_iteration_allocator`, `writable = false`），保持 `expectNoWeakenInEntry`（零 `zx_weaken` 发射）且现有 `copy` 标识符/成员名零冲突。

## 1. 改动摘要

1. **核心 IR、表达表编码与错误效果（[function_descriptors.d.zx](../../../packages/core/interfaces/memory/function_descriptors.d.zx)、[ir.zig](../../../packages/core/src/ir.zig)、[expression_table/model.zig](../../../packages/core/src/expression_table/model.zig)、[unary_operator.zx](../../../packages/core/src/expression_table/decode/unary_operator.zx)、[intrinsic.zx](../../../packages/core/src/error_effects/expression/intrinsic.zx)）**：
    - `UnaryOperator` 新增 `Copy` 变体（编解码 `2`，`Validation.structure` 上界放行至 `UnaryOperator.Copy`），[intrinsic.zx](../../../packages/core/src/error_effects/expression/intrinsic.zx) 为 `UnaryOperator.Copy` 标记 `bit_out_of_memory` 效果。
2. **编译器前端、规范验证与解释/硬件后端（[calls/identifier.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/calls/identifier.zx)、[copy_enter.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/copy_enter.zx)、[calls/enter.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/enter.zx)、[operators/unary.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/operators/unary.zx)、[projection.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/projection.zx)、[payloads.zx](../../../packages/compiler/src/zx/ir/canonical/expressions/validation/payloads.zx)、[rules/operators.zx](../../../packages/compiler/src/zx/ir/canonical/expressions/rules/operators.zx)、[scalar/unary.zx](../../../packages/compiler/src/zx/analysis/constants/scalar/unary.zx)、[ops/unary.zx](../../../packages/compiler/src/verification/execution/engine/ops/unary.zx)、[expression/unary.zx](../../../packages/compiler/src/verification/execution/expression/unary.zx)、[lower/unary.zx](../../../packages/compiler/src/backends/hardware/construction/lower/unary.zx)）**：
    - `calls/identifier.zx` 在完成常量、局部/捕获符号与已导入函数遮蔽解析后才识别裸调用 `copy(...) -> Route.Copy`（保持 `copy` 非保留关键字，`strings.copy` / 局部 `copy` 变量 / 字段名 `{ copy }` 完全向后兼容）；[copy_enter.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/copy_enter.zx) 校验实参数 `node.count == 1`（否则报 `type_mismatch`: `"copy expects exactly one argument"`）并透传 `in.expected`；`operators.zx` 放行任意合法类型通过 `UnaryOperator.Copy`。
3. **AST `@unionInit` 内建、`zxCopy` 结构化代码生成、唯一性与循环 `ZxArena` 路由（[node.zig](../../../packages/genz/src/node.zig)、[growth/declarations/build.rx](../../../packages/genz/src/analysis/growth/declarations/build.rx)、[copy_value.zx](../../../packages/genz/src/analysis/growth/declarations/copy_value.zx)、[copy_slice.zx](../../../packages/genz/src/analysis/growth/declarations/copy_slice.zx)、[copy_fields.zx](../../../packages/genz/src/analysis/growth/declarations/copy_fields.zx)、[copy_union.zx](../../../packages/genz/src/analysis/growth/declarations/copy_union.zx)、[copy_map.zx](../../../packages/genz/src/analysis/growth/declarations/copy_map.zx)、[program_needs_growth.zx](../../../packages/genz/src/analysis/string_append/program_needs_growth.zx)、[root_scope.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx)、[copy_result.zx](../../../packages/genz/src/analysis/expressions/evaluate/copy_result.zx)、[unary_result.zx](../../../packages/genz/src/analysis/expressions/evaluate/unary_result.zx)、[evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)、[resolve.zx](../../../packages/genz/src/analysis/uniqueness/function/levels/visit/resolve.zx)、[placement_observes.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_observes.zx)、[placement_prefilter.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx)、[placement_candidate.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_candidate.zx)）**：
    - `genz/ast` 新增 `ExpressionsBuiltinName.UnionInit`（输出 `@unionInit(...)`）。
    - 在 `growth/declarations/` 结构化发射 `zxCopySlice`、`zxCopyFields`、`zxCopyUnion`、`zxCopyMap`、`zxCopy`；按模块分拆子文件并全部通过 `zxc fmt --write` 与 `zxc lint`（`<= 240` 行、单默认导出、0 错误）；`program_needs_growth.zx` 确保即使无 `List` 仅用 `copy(...)` 的程序也会发出 `zxCopy`，`root_scope.zx` 将 `"zxCopy"` 纳入种子闭包。
    - [resolve.zx](../../../packages/genz/src/analysis/uniqueness/function/levels/visit/resolve.zx) 将 `UnaryOperator.Copy` 标记为 `Knowledge.Unique`，[placement_observes.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_observes.zx) 将其观测角色定为 `Use.Read`；未逃逸出 `loop` / `<Loop>` 时自动传入 `zx_iteration_allocator` 且 `writable = false`（`ZxSlice.cap = 0` / `ZxMap.cap = 0`，防止下游可变操作在持久 `allocator` 上误 `free()`），逃逸时走持久 `allocator` 且 `writable = true`。
4. **新增 5 项端到端与 `CountingAllocator` 合约测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - `explicit copy(list) yields independent snapshot without zx_weaken`（断言零 `zx_weaken`，原值与副本独立变更并实测结果 `4430`）；
    - `explicit copy(expr) deep-copies nested struct, tuple, map, set, union, optional, string, and scalar`（覆盖嵌套结构体、元组、`Map`、`Set`、带标签联合、`optional`、`string`、标量深复制与原值隔离变更，实测结果 `171993`）；
    - `non-escaping copy(list) in loop routes to ZxArena with O(1) memory reuse`（2000 轮循环 `copy(xs)`，断言 `zx_iteration_allocator` 与 `rewindRetainingCapacity`，`CountingAllocator` 峰值与累计总分配均 `<= 16 KiB`，实测结果 `18000`）；
    - `escaping copy(list) uses durable allocator with writable=true while non-escaping copy uses scratch with writable=false`（逃逸赋值走 `allocator, ..., true`，非逃逸 `growSum(tmp)` 走 `zx_iteration_allocator, ..., false` 防误释放，实测结果 `99927`）；
    - `copy identifier can be shadowed by variables and fields and checks arity`（验证变量/字段名 `copy` 遮蔽生效且 `copy()` / `copy(a, b)` 均精确触发 `"copy expects exactly one argument"`）。

## 2. 量化结果与验证证据（对照 `w229-stage2`）

- **自举产物与三阶段不动点**：
    - `w230-stage2`：**`11,486,384 B`（`10.95 MB`）**、`Segment __TEXT = 11,281,562 B`；`sha256(w230-stage2) == sha256(w230-stage3) == f10f5f2225be0988ad03fdd9e2adc9ee2834d7a8ce88a9e4f43a8defa940ae56`（`w230-stage1` `smoke_stage1.py` `7.61s / 247 MB`），已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **性能与端到端实测**：
    - `smoke_stage1.py`（`main.json`）：**`wall=6.56s / max_rss=264 MB / bin=10.95 MB`**（`infer 1874ms, emit 3822ms, write 304ms`，`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.57s real / 297.3 MiB`**（`311,738,368 B`, `peak 288.5 MiB`；`infer 1868ms, emit 3911ms, write 544ms`）；
        - `execution.json`：**`7.72s real / 334.4 MiB`**（`350,617,600 B`, `peak 329.9 MiB`；`infer 2441ms, emit 4497ms, write 531ms`）。
    - `calc.zx`（`--mode app --optimize small`，`w230-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，2 文件 `calc.zx` + `helper.zx`，`166,248 B`，输出 `'42'`）：
        - 空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`4.16s real / 310.1 MiB`**（`peak 72.5 MiB`）；
        - `B1`（`--no-cache`，暖工具链 + 空 `ZIG_GLOBAL_CACHE_DIR`）：**`1.32s real / 309.5 MiB`**；
        - 暖填充：**`0.60s real / 163.4 MiB`**；暖增量：**`0.59s real / 163.0 MiB`**。
- **回归矩阵与门禁**：
    - **`test-ownership-contracts`**（`ReleaseSafe`）：**`110/110` 全绿**（含 5 项新增 `copy(expr)` 合约与 `CountingAllocator <= 16 KiB` 测试）；
    - **`test-loan-lifetime-prototype`**（`ReleaseSafe`）：Node **`6/6`**（`Concrete observation comparisons: 416710`）与 Zig 全绿；
    - **`packages/compiler`**：`test-rx` 与 `test`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）全绿；
    - **`check_repo_rules.py`**：**`REPO_RULES=PASS`**；
    - **`audit_wave.py`**：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG: +5 -4 NET=+1`，`EFF_RX_ZX: +2413`，`SEED_NET=+0`，`unref=0`，`micro_wrap=0`，`bad_mem=0`，`zig_imp=0`，`std_opaque=0`）。

## 3. 下步推进

- **P0 Step B 试点 2（清查并显式迁移全仓真实隐式快照点为 `copy(...)`，随后启用隐式 COW 共享中间态编译期硬报错并退役 `zx_weaken`）**。
