# Wave 227 归档：P0 Step A 试点 3a —— 非 Store 函数循环迭代级 `zx_iteration_arena` 自动回收（`reset(.retain_capacity)`）与 `.omit([...])` 实测收口

- **基线提交**：`master@124089076`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1 收口 + 机制 3（Step A 试点 3a）** —— 在完全不改动 hand-written Zig 编译器/运行时的前提下，将既有 [placement.rx](../../../packages/genz/src/analysis/functions/body/execute/placement.rx) 与 [scratch_scope.zx](../../../packages/genz/src/analysis/allocator/scratch_scope.zx) 的循环级未逃逸 `zx_iteration_arena`（`reset(.retain_capacity)`）开放至纯值/非 Store（`store_count == 0`、`!tasks`）函数，覆盖 `loop`/`<Loop>` 内未逃逸且含堆分配的 `Call` 与既有 IR `Transform(Map)`（同时以独立分配计数 & 声音性实测闭环 `last-use` `.omit([...])` 零弱化，正式勾选完成机制 1）。

## 1. 改动摘要

1. **非 Store 循环未逃逸 `Call` 放入 `zx_iteration_arena`（[placement.rx](../../../packages/genz/src/analysis/functions/body/execute/placement.rx)、[placement_prefilter.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx)、[placement_model.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_model.zx)、[ordered_placement.zx](../../../packages/genz/src/analysis/functions/body/execute/ordered_placement.zx)、[placement_candidate.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_candidate.zx)、[placement.zx](../../../packages/genz/src/analysis/uniqueness/order/placement.zx)）**：
    - 在 [placement.rx](../../../packages/genz/src/analysis/functions/body/execute/placement.rx) 解除 `$in.store_count != 0` 硬门控（保留 `!$in.tasks`），并将 `store_count` 传至 [placement_prefilter.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx) 与 [placement.zx](../../../packages/genz/src/analysis/uniqueness/order/placement.zx)。
    - 在 `store_count == 0` 时，[placement_prefilter.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx) 仅当函数体同时包含 `ExpressionKind.Iteration` 与 `ExpressionKind.Call` / `Transform(Map)` 时才触发放置分析；[placement_candidate.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_candidate.zx) 仅允许 `repeated[row] != max_u32`（循环内）、`!in.escapes`（未逃逸出循环）且 `!storageFree(types, type_id)`（含真实堆存储）的结果路由至 `zx_iteration_allocator`，禁止发射函数级 `zx_scratch_arena`；[placement.zx](../../../packages/genz/src/analysis/uniqueness/order/placement.zx) 在 `store_count == 0` 时跳过 `storeBacked` / `ephemeral_getters`。
2. **无 Store 前序直连 `allocator`（[safety.zx](../../../packages/genz/src/analysis/functions/prelude/safety.zx)、[scratch_scope.zx](../../../packages/genz/src/analysis/allocator/scratch_scope.zx)、[scratch.zx](../../../packages/genz/src/analysis/functions/prelude/scratch.zx)）**：
    - [safety.zx](../../../packages/genz/src/analysis/functions/prelude/safety.zx) 仅在 `request.store_count > 0` 时因 `scratch` 激活设置 `uses_context = true`，非 Store 函数绝不引入 `zxc_context`。
    - [scratch_scope.zx](../../../packages/genz/src/analysis/allocator/scratch_scope.zx) 增加 `has_store: bool`：`has_store == false` 时直接生成 `var zx_iteration_arena = std.heap.ArenaAllocator.init(allocator); defer zx_iteration_arena.deinit(); const zx_iteration_allocator = zx_iteration_arena.allocator();`，不依赖 `zxc_context.scratchAllocator()`。
3. **新增 5 项全真编译、分配计数与声音性回归测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 为内嵌 `runner` 增加直传 `CountingAllocator` 的 `entry.callRawValue`；
    - 新增 `last-use omit projection detaches non-omitted fields without weaken`（返回值 `203`，`expectNoWeakenInModulesAndEntry` 通过）；
    - 新增 `non-store loop scratch arena reuses O(1) memory across 200 non-escaping calls` 与 `non-store loop scratch arena reuses O(1) memory across 200 non-escaping mapped-helper calls`（200 轮迭代均断言生成 `zx_iteration_arena` / `reset(.retain_capacity)`、零 `zxc_context`，`CountingAllocator` 实测峰值活跃与总分配字节 `<= 32 KiB`、零泄漏，返回 `45500` 与 `90800`）；
    - 新增 `loop scratch arena keeps escaping call result in durable allocator`（返回值 `3342`，逃逸分支保持走持久 `allocator`，非逃逸分支走 `zx_iteration_allocator`）与 `nested loops suspend outer scratch arena so outer temporaries survive inner resets`（返回值 `12170`，`placement_scopes.zx` 正确挂起外层以保护跨内层 `reset` 的外层临时切片）。

## 2. 量化结果与下步关键定位

- **自举产物与不动点**：`w227-stage2` **`11,420,752 B`（`10.89 MB`）**、`__TEXT = 11,208,401 B`；`sha256(w227-stage2) == sha256(w227-stage3) == 574597d7c5f41392db8f778436b04f6a1441e40888d73da2980f67f3ef090442`，已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **编译器生成实证**：`main.json` **`116` 模块**启用 `zx_iteration_arena`（`236` 处 `.reset(.retain_capacity)`，`bad_ctx = 0`）；`execution.json` **`94` 模块**启用 `zx_iteration_arena`（`194` 处 `.reset(.retain_capacity)`，`bad_ctx = 0`）；合计 **`210` 模块 / `430` 处循环级内存回收**。
- **性能与 RSS（对照 `w226-stage2` 同口径）**：
    - `smoke_stage1.py`：`w227-stage1` `7.47s / 240 MB / 10.78 MB`；`w227-stage2` **`6.52s / 249 MB / 10.89 MB`**（`verify_tier1` `[2/12]` `6.96s / 249 MB`，`STAGE1_SMOKE=PASS`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` 冷 **`1.30s / 309.7 MiB / 166,248 B`**（输出 `'42'`，较 `w226` **`-0.07s / -1.5 MiB`**）、暖填充 **`0.64s / 163.4 MiB`**。
    - `/usr/bin/time -l` 冷运行：`execution.json` **`7.60s / 335.9 MiB`**（`peak 331.5 MiB`，vs `w226` `7.42s / 333.9 MiB`）；`main.json` **`6.23s–6.26s / 252.5–260.9 MiB`**（`peak 246.2–254.7 MiB`，vs `w226` `6.11s / 243.1 MiB`）。
    - **根因实证（Wave 228 Pilot 3b 主攻点）**：
        1. `std.heap.ArenaAllocator.reset(.retain_capacity)`（`Zig 0.17.1`）在循环内分配多块时会对合并大小调用 `child_allocator.rawAlloc` + `rawFree`；当上层调用方传入 bump `ArenaAllocator`（`rawFree` 为空操作）时反而泄露旧 chunk 并叠加小循环节点头部开销——这正是机制 3 明确要求使用单线程零原子 **`packages/core/src/memory/arena.zig` (`rewindRetainingCapacity`)** 而非 `std.heap.ArenaAllocator` 的原因。
        2. 实证发现 ZX 源级 `.map`/`.filter` 通过 `compiler/src/zx/analysis/analyzer/collections/lower.rx` 统一降级为内联 `Iteration` + `ListOperation.Push`（`zxReserveExclusive`），将在 Pilot 3b 与字符串拼接/`Template` 一并接入循环 `scratch` 路由。
- **回归矩阵与门禁**：
    - **`test-ownership-contracts`**：**`100/100` 通过**（`All 100 tests passed.`）；`test-loan-lifetime-prototype` **`10/10` Zig + `6/6` Node 全绿**。
    - `verify_tier1.py` `[1/12]`–`[8/12]` 全绿 + Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）；Batch B（`test-reduce-floating` 362+381、`test-filter-traces`、`test-map-traces`）与 CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
