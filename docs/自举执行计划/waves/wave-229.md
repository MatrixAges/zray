# Wave 229 归档：P0 Step A 试点 3c —— 循环内非逃逸 `Template` 与动态 `List` 字面量路由至 `ZxArena`（`zx_iteration_allocator`）

- **基线提交**：`master@5bdf20f6a`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 3（Step A 试点 3c）** —— 在完全沿用 Wave 228 零原子单线程 `ZxArena`（`rewindRetainingCapacity`）的基础上，将非逃逸且处于 `loop` / `<Loop>` 迭代内的动态模板字符串（`ExpressionKind.Template`，排除纯静态字面量）与动态列表字面量（`ExpressionKind.List`，排除 `staticCandidate`）接通 `zx_iteration_allocator`，并以 `owned: $in.source.scratch == null`（`.cap = 0`）守卫确保可变下游调用绝不将持久 `allocator.free()` 误作用于 `ZxArena` 指针。

## 1. 改动摘要

1. **放置预筛选、候选判定与降级分发接入（[placement_prefilter.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx)、[placement_candidate.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_candidate.zx)、[evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)）**：
    - 在 [placement_prefilter.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_prefilter.zx) 为 `store_count != 0` 与 `store_count == 0` 路径纳入非空 `ExpressionKind.Template` 与 `ExpressionKind.List`（`expressions.rhs[row] != 0`）。
    - 在 [placement_candidate.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_candidate.zx) 仅针对循环内（`repetition != max_u32`）且未逃逸的非字面量 `Template`（多项或单项非常量 `String`）与非静态 `List`（`!staticCandidate(...)`）开放候选；逃逸分支（含 loop state 赋值、返回值、`Setter`、`string_append` 等）按既有 `escapes` / `placement_retained` 规则自动留在持久 `allocator`。
    - 在 [evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig#L576) 将 `plain_eval && !mode.object_layout && !mode.union_layout && mode.collection_layout == null` 下的 `row.value == .template` 与 `row.value == .list` 一并传入 `self.scratchFor(id)`。
2. **`scratch?: bool` 穿透 `Template` 与动态 `List` 代码生成（[run.rx](../../../packages/genz/src/analysis/tasks/parallel/execute/run.rx)、[sequence_source.zx](../../../packages/genz/src/analysis/expressions/aggregate/execute/sequence_source.zx)、[sequence_template_input.zx](../../../packages/genz/src/analysis/expressions/aggregate/execute/sequence_template_input.zx)、[templates/{model,concat,float,format}.zx](../../../packages/genz/src/analysis/templates/concat.zx)、[aggregate/list/{model,build.rx,duplicate}](../../../packages/genz/src/analysis/aggregate/list/duplicate.zx)、[sequence_list.rx](../../../packages/genz/src/analysis/expressions/aggregate/execute/sequence_list.rx)）**：
    - `Template`：`concat.zx` 与 `float.zx` 通过 `resultOwner(...)` 将非逃逸循环内的 `std.mem.concat` 与 `std.fmt.allocPrint` 切换为 `zx_iteration_allocator`，保持 `uses_allocator: true` 供给 `ZxArena.init(allocator)`，而 `decimal.zx` 保持零堆 `[64]u8` 栈缓冲、`literal.zx` 零分配、`string_append`（`emit_piece.zx`）不受影响。
    - `List`：`aggregate/list/duplicate.zx` 通过 `resultOwner(in.scratch)` 将非静态动态数组初始化的 `allocator.dupe(...)` 切换为 `zx_iteration_allocator.dupe(...)`，同时 [sequence_list.rx](../../../packages/genz/src/analysis/expressions/aggregate/execute/sequence_list.rx#L53) 将 `state/list/wrap` 的 `owned` 设为 **`$in.source.scratch == null`**（即循环 `scratch` 列表显式发射 `.cap = 0`，防止传入可变函数在 `zxReserveExclusive` 中误用持久 `allocator.free()` 释放循环 arena 缓冲）。
    - 全数改动模块通过 `zxc fmt --write` 与 `zxc lint`（0 错误、0 警告、`<= 240` 行）。
3. **新增 4 项全真编译与 `CountingAllocator` 合约回归单测（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - `non-store loop scratch arena reuses O(1) memory for non-escaping template strings`（200 轮 `` `item-${s.i}-${f}` ``，断言 `(std.mem).concat(zx_iteration_allocator,` 与 `allocPrint(zx_iteration_allocator,`，返回值 `2290`，`CountingAllocator` `peak <= 16 KiB`、`total <= 16 KiB`）；
    - `non-store loop scratch arena reuses O(1) memory for non-escaping dynamic list literals`（1000 轮 8 元动态列表，`CountingAllocator` `peak <= 16 KiB`、`total <= 16 KiB`，返回值 `1006000`）；
    - `scratch dynamic list literal passed to mutating callee does not free scratch memory on durable allocator`（200 轮将循环列表传给 `.push(99)` 下游函数，断言 `.cap = 0` 不触发持久 `free`，返回值 `60400`）；
    - `loop scratch arena keeps escaping template and list literal in durable allocator`（50 轮内同体并存逃逸 `s.saved_text`/`s.saved_list` 与非逃逸 `tmp_text`/`tmp_list`，实证逃逸者留驻持久 `allocator` 且非逃逸者入 `zx_iteration_allocator`，返回值 `3349`）。

## 2. 量化结果与验证证据（对照 `w228-stage2`）

- **自举产物与三阶段不动点**：
    - `w229-stage2`：**`11,437,168 B`（`10.91 MB`）**、`Segment __TEXT = 11,236,602 B`；`sha256(w229-stage2) == sha256(w229-stage3) == d5086a88bf0a001dec095ec548b99e1fbcff90a37bcfebe198b3fafc6d56b202`（`w229-stage1` `smoke_stage1.py` `6.81s / 253 MB`），已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **性能、生成覆盖与端到端实测**：
    - `smoke_stage1.py`（`main.json`）：**`wall=6.41s / max_rss=245 MB / bin=10.91 MB`**（`infer 1885ms, emit 3751ms, write 225ms`，`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.56s real / 296.6 MiB`**（`infer 1861ms, emit 3899ms, write 543ms`；`117` 模块 [+1 vs W228]、`238` `.rewindRetainingCapacity()` [+2 vs W228]）；
        - `execution.json`：**`7.77s real / 334.45 MiB`**（`infer 2463ms, emit 4498ms, write 552ms`；`94` 模块、`194` rewinds）。
    - `calc.zx`（`--mode app --optimize small`，`w229-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，2 文件 `calc.zx` + `helper.zx`，`166,296 B`，输出 `'42'`）：
        - 空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`4.61s real / 309.5 MiB`**（`peak 72.5 MiB`）；
        - `B1`（`--no-cache`，暖工具链 + 空 `ZIG_GLOBAL_CACHE_DIR`）：**`1.50s real / 310.6 MiB`**；
        - 暖填充：**`0.67s real / 237.0 MiB`**；热无改复用：**`0.00s real / 9.9 MiB`**（`peak 3.6 MiB`）。
- **回归矩阵与门禁**：
    - **`test-ownership-contracts`**（`ReleaseSafe`）：**`All 105 tests passed.`**（`105/105` 全绿，含 4 项新增模板/列表零泄漏与安全边界测试）；
    - **`test-loan-lifetime-prototype`**（`ReleaseSafe`）：Zig 与 Node **`6/6`**（`Concrete observation comparisons: 416710`）全绿；
    - **`packages/compiler`**：`test-rx` 与 `test`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）全绿；
    - **`check_repo_rules.py`**：**`REPO_RULES=PASS`**；
    - **`audit_wave.py`**：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG: +1 -1 NET=+0`，`EFF_RX_ZX: +40`，`SEED_NET=+0`，`unref=0`，`micro_wrap=0`，`bad_mem=0`，`zig_imp=0`，`std_opaque=0`）。

## 3. 下步推进

- **P0 Step A Pilot 3d（`ListOperation.Push` / 降级 `.map`/`.filter` 内循环或内联对象构造循环 `scratch`）或评估并切入 Step B（显式 `copy(expr)` 与禁止隐式 COW 中间态）**。
