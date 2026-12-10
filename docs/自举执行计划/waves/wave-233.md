# Wave 233 归档：`zx` 命名空间收束 Phase 1（Wave A：Tier 1 顶层运行时原语收束至 `pub const zx = struct { ... };`）

- **基线提交**：`master@4b5c2a7cc`
- **轨道定位**：按用户优先指令执行 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 1（Wave A：独立纯重构波，零 P0 `copy(...)`/`zx_weaken` 混杂）** —— 将 `ZxSlice`/`ZxMap`/`ZxSet`/`ZxArena`/`zxAllocate`/`zxReserve`/`zxReserveExclusive`/`zxRenew`/`zxConvert*`/`zxCopy*` 全量收束进 `pub const zx = struct { ... };`（单模块下 `const zx = struct { ... };`），把内部辅助 `convertFields`/`convertValue`/`copySlice`/`copyFields`/`copyUnion`/`copyMap` 降级为私有 `fn`，并结构化消除 `"zxConvert"` 字符串硬编码。

## 1. 改动摘要

1. **结构化 AST `no_inline` / `function_no_inline` 列消除 `"zxConvert"` 硬编码（[node.zig](../../../packages/genz/src/node.zig)、[function.zx](../../../packages/genz/src/printer/declaration/function.zx)、[declarations.zx](../../../packages/genz/src/printer/model/declarations.zx)、[declarations.d.zx](../../../packages/genz/src/ast/rows/declarations.d.zx)、[ast/declarations/function.zx](../../../packages/genz/src/ast/declarations/function.zx)、[complete.zx](../../../packages/genz/src/analysis/growth/declarations/complete.zx) 等）**：
    - `node.Function` 新增 `no_inline: bool = false`，AST 声明表全链路新增 `function_no_inline: bool[]`（含 `append_function.zx`、`empty_functions.zx`、`table/{model,create,function}.zx`、`snapshot/empty_declarations.zx`、`sorting/functions/initialize.zx`、`store/lifecycle/publish.zx`）。
    - [printer/declaration/function.zx](../../../packages/genz/src/printer/declaration/function.zx) 改以 `tree.function_no_inline[row]` 判定 `noinline` 前缀；[complete.zx](../../../packages/genz/src/analysis/growth/declarations/complete.zx) 仅为 `Method.Convert` 置 `no_inline: true`，并将 `convertFields`/`convertValue`/`copySlice`/`copyFields`/`copyUnion`/`copyMap` 设为非 `pub`（`exported: false`），将 7 个公开成长/切片成员设为无条件 `pub`（`exported: true`）。
2. **统一 `runtime/{const,ref}.zx` 与 Tier 1 常量去前缀（[runtime/const.zx](../../../packages/genz/src/analysis/runtime/const.zx)、[runtime/ref.zx](../../../packages/genz/src/analysis/runtime/ref.zx)、[growth/const.zx](../../../packages/genz/src/analysis/growth/const.zx)、[types/state/const.zx](../../../packages/genz/src/analysis/types/state/const.zx)、[types/abi/const.zx](../../../packages/genz/src/analysis/types/abi/const.zx)、[arena_runtime/const.zx](../../../packages/genz/src/analysis/arena_runtime/const.zx)）**：
    - 新建 `runtime/ref.zx` 统一生成 `(zx).<member>` / `((zx_abi).zx).<member>` 并 `git rm` 旧 [named_ref.zx](../../../packages/genz/src/analysis/string_append/named_ref.zx)；
    - 统一替换 [arena_type.zx](../../../packages/genz/src/analysis/allocator/arena_type.zx)、[copy_result.zx](../../../packages/genz/src/analysis/expressions/evaluate/copy_result.zx)、[target.zx](../../../packages/genz/src/analysis/growth/target.zx)、[helper_call.zx](../../../packages/genz/src/analysis/state/conversion/emit/helper_call.zx)、[emit_copy.zx](../../../packages/genz/src/analysis/string_append/emit_copy.zx)、[emit_init.zx](../../../packages/genz/src/analysis/string_append/emit_init.zx)、[wrap_buffers.zx](../../../packages/genz/src/analysis/string_append/wrap_buffers.zx)、[opt_to_state.zx](../../../packages/genz/src/analysis/map_runtime/opt_to_state.zx) 中的手写 `abi_binding` 与 `"ZxSlice"` 硬编码；
    - 更新 [map_runtime/declarations/publish.zx](../../../packages/genz/src/analysis/map_runtime/declarations/publish.zx)（`Map`/`Set` 无条件 `pub`）、[set_container.zx](../../../packages/genz/src/analysis/map_runtime/declarations/containers/set_container.zx)（裸调 `Map`）、[hash/into.zx](../../../packages/genz/src/analysis/map_runtime/declarations/hash/into.zx)（`"zx.Map unsupported key type"`）及 [arena_runtime/declarations/publish.zx](../../../packages/genz/src/analysis/arena_runtime/declarations/publish.zx)（`Arena` 无条件 `pub`）。
3. **三处预计算 AST `+1` 偏移、`pub const zx = struct { ... };` 包装、`type_shards` 与缓存版本（[list.zx](../../../packages/genz/src/analysis/types/state/construct/list.zx)、[construct.zx](../../../packages/genz/src/analysis/types/definitions/construct.zx)、[map_set.zx](../../../packages/genz/src/analysis/types/definitions/construct/map_set.zx)、[span.zx](../../../packages/genz/src/analysis/types/abi/span.zx)、[emit/map_set.zx](../../../packages/genz/src/analysis/types/abi/emit/map_set.zx)、[types.zig](../../../packages/genz/src/zx/types.zig)、[root_scope.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx)、[fingerprint/const.zx](../../../packages/compiler/src/backends/zig/fingerprint/const.zx)）**：
    - `list_nodes: 4 -> 5`（扩展 `types/state/{model,construct/{initial,finish,list}}.zx` 承载 `Field`）、`definitions/construct` `map_or_set` 节点数 `wrapped_nodes -> pointer_nodes`（`value = start + 2`）、`abi/span` 新增 `map_set_nodes = 4`；
    - [types.zig](../../../packages/genz/src/zx/types.zig) 通过 `DeclarationSpans` 将 `growth`/`maps`/`arena` 的外层声明区连续收拢到 `NamespaceType` 表达式与 `pub const zx` 声明（`exported` 控制外层可见性），保持底层方法位置零重定位；
    - `root_scope.zx` 合并 6 条旧种子为单条 `"zx"`，[fingerprint/const.zx](../../../packages/compiler/src/backends/zig/fingerprint/const.zx) 递增至 `"zxc.zig.input.v95"`。
4. **测试断言同步与局部 `const zx` 防遮蔽测试（8 处测试文件 + [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 同步 [shape.zig](../../../packages/test/tests/collections/iterate_buffer/ownership/shape.zig)、[s4a2b_loop_string_copy_test.zig](../../../packages/test/tests/collections/s4a2b_loop_string_copy_test.zig)、[s4b1_map_set_test.zig](../../../packages/test/tests/collections/s4b1_map_set_test.zig)、[shape_test.zig](../../../packages/test/tests/collections/state_threading/shape_test.zig)、[compile.zig](../../../packages/test/tests/core/bytes_index/compile.zig)、[root.zig](../../../packages/test/tests/core/bytes_index/root.zig)、[codegen_test.zig](../../../packages/test/tests/language/types/tagged_union/codegen_test.zig) 与 [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)；
    - 新增 `single-module local const zx and field zx coexist with zx runtime namespace` 测试，验证单模块 `const zx = struct {` 与 `zxc_abi` `pub const zx = struct {` 属性、`noinline convert`、`inline reserve`、私有 `copySlice`/`convertFields` 及零旧符号。

## 2. 量化结果与验证证据

- **命名空间 DoD 全检**：
    - `DOD_GREP=PASS`、`FMT_AND_LINT=PASS`、`ZERO_LEGACY_IN_MAIN=PASS`（`w233-stage1` 发射之 `main.json` 全 `4,037` 个 `.zig` 文件中旧平铺符号命中数 `0`）；
    - `types/abi_00_ffe4a2a5d0cc45.zig` 存在 `pub const zx = struct {`、`pub noinline fn convert(`、`pub inline fn reserve(`、私有 `fn copySlice(`/`fn convertFields(`、`pub fn Slice/Map/Set/copy`、`pub const Arena =`，且 `part_{0..3}_abi.zig` / `abi_{01..05}` 分片转发完整保留。
- **三阶段按位不动点与晋升**：
    - `w233-stage2`：**`11,519,216 B`（`10.99 MB`）**、`Segment __TEXT = 11,319,737 B`；`sha256(w233-stage2) == sha256(w233-stage3) == 69d555e04e5b48e9aed98526aabc718bb522507bcc4ff2ca36add9292277b312`（`w233-stage1` `smoke_stage1.py` `7.73s / 250 MB / 10.99 MB`），已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **性能与端到端实测（`w233-stage2`）**：
    - `smoke_stage1.py`（`main.json`）：**`wall=6.53s / max_rss=254 MB / bin=10.99 MB`**（`infer 1903ms, emit 3861ms, write 215ms`，`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.68s real / 298.7 MiB`**（`313,212,928 B`, `peak 289.9 MiB`；`infer 1908ms, emit 3997ms, write 515ms`）；
        - `execution.json`：**`7.84s real / 336.6 MiB`**（`352,993,280 B`, `peak 332.2 MiB`；`infer 2468ms, emit 4558ms, write 550ms`）。
    - `calc.zx`（`--mode app --optimize small`，`w233-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，`166,248 B`，输出 `'42'`）：
        - 空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`4.17s real / 308.8 MiB`**（`peak 72.4 MiB`）；
        - `B1`（`--no-cache`）：**`1.33s real / 310.5 MiB`**；
        - 暖填充：**`4.11s real / 310.3 MiB`**；暖复用：**`0.00s real / 10.1 MiB`**。
- **回归矩阵**：
    - **`test-ownership-contracts`**：**`118/118` 全绿**；
    - **`test-map-set`**：**`10/10`**；**`test-loop-string-copy`**：**`4/4`**；
    - **`test-type-validation`**、**`test-rx-inference`**、**`test-module-generation`**、**`test-iterate-buffer`**、**`test-loop-initial-ownership`**、**`test-bytes-index`**、**`test-tagged-union`**：全绿；
    - **`test-stores`**：**`236/236`**；
    - **`test-rx-state-app`**（`ReleaseSmall` CLI 实测）：**`8/8`**（注：`-Doptimize=ReleaseSafe` 下 `test-rx-state-app` 与 `test-state-threading` 存在 1 项与 `w231-stage2` 基线完全一致的既有红灯，非本波引入，`test-state-threading` 运行态 4/5 均过）；
    - **`packages/compiler`**：`test-rx`（**`380/380`**）与 `test`（**`39/39`**）全绿；
    - **`packages/cli`**：`test`（**`35/35`**）全绿。

## 3. 下步推进

- **Wave 234**：执行 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 1 / Tier 1B（生成产物与哈希符号 `<3字符type>_<8位base36>` 短命名）** —— 在 `packages/core/src/hash/base36.zx` 实现共享确定性 8 位 Base36 编码，将 `mod_<8b36>.zig`、`typ_<8b36>`、`val_<8b36>`、`viw_<8b36>`、`ini_<8b36>.zig`、`pub_<8b36>.zig`、`types/abi_<id>_<8b36>.zig` 全量收敛并加碰撞防御，更新 Tier 1B 测试断言后验证三阶段按位不动点；完成后再执行 Phase 2（Wave B：`Request.zx`/`Adapter.zx`），随后恢复 `P0 Step B Pilot 3`。
