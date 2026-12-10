# `zx` 命名空间收束与同类生成前缀治理执行计划

> **目标读者**：正在执行 `/goal` 的主控会话  
> **创建日期**：2026-12-09  
> **性质**：纯代码生成结构重构计划（不改变语言语义、不新增运行时、不放宽性能/体积红线）  
> **排期约束**：严格遵循 `AGENTS.md` 的“功能/重构波与 P0 生命周期/性能优化波分离”原则——作为**独立纯重构波**在当前 P0 Step B 节点收口后执行，**严禁与 P0 `copy(...)` / `zx_weaken` 迁移混在同一波次**。建议在 P0 Step B 完成退役 `zx_weaken_*` 之后启动，避免对即将删除的符号做无用迁移。

---

## 1. 问题与目标

当前 `genz` 生成的目标 Zig 源码（包括 `zxc_abi` 共享类型模块、单模块输出、Store 请求/适配器结构体以及模块内辅助声明）将大量编译器内部原语以平铺方式加 `zx` / `Zx` / `zx_` 前缀输出到顶层或结构体表面，例如：

- `zxc_abi` / 单模块顶层平铺：`ZxSlice`、`ZxMap`、`ZxSet`、`ZxArena`、`zxAllocate`、`zxReserve`、`zxReserveExclusive`、`zxRenew`、`zxConvert`、`zxConvertFields`、`zxConvertValue`、`zxCopy`、`zxCopySlice`、`zxCopyFields`、`zxCopyUnion`、`zxCopyMap`。
- Store `Request` / `Adapter` 结构体平铺：`zxScratchBacking`、`zxStoreClaim`、`zxResolveStoreSlot`、`zxReadStoreSlot`、`zxObserveStore`、`zxCommitPrepared`、`zxApplyPreparedEdits`。
- 常量导出引号命名空间：`@"zx.constants"`。
- 文件内私有辅助声明：`zx_compare_<N>`、`zx_shape_<N>`、`zx_sort_worker_<N>`、`zx_task_worker_<N>`、`zx_task_allocator`、`zx_parallel_allocator`。

**本计划的目标**：

1. 将原本靠平铺前缀防冲突/防 Zig shadowing 的编译器原语，**收束到统一的 `zx` 命名空间（`pub const zx = struct { ... };`）中**，内部成员直接使用简洁语义名（`zx.Slice`、`zx.Map`、`zx.Set`、`zx.Arena`、`zx.copy`、`zx.convert`、`zx.reserve` 等），并将纯内部子函数降级为 `zx` 命名空间内的私有 `fn`。
2. 对全仓其他类似 `zx*` / `zxc*` 前缀做**明确分级**：划清哪些该收束、哪些适合独立分波收束、哪些因 Zig 语言机制或外部 ABI/分片契约**必须保持原样**，防止过度重构引入风险。
3. 保证 `type_shards` 分片裁剪、`noinline` 保护、增量缓存指纹、`stage1 == stage2 == stage3` 按位不动点与 `smoke_stage1.py` 性能/RSS/体积红线零回退。

---

## 2. 全仓生成前缀完整审计与分层决策

### Tier 1（Phase 1 必做）：共享 / 单模块顶层运行时原语 → `zx.*` / `zx_abi.zx.*`

| 当前平铺名           | 当前定义位置                                          | 收束后目标名（`zx` 内） | 可见性            | 调用形式（共享模式 / 单模块与 `zxc_abi` 内）                   |
| -------------------- | ----------------------------------------------------- | ----------------------- | ----------------- | -------------------------------------------------------------- |
| `ZxSlice`            | `packages/genz/src/analysis/types/state/const.zx:15`  | `Slice`                 | `pub fn`          | `zx_abi.zx.Slice(T)` / `zx.Slice(T)`                           |
| `ZxMap`              | `packages/genz/src/analysis/types/abi/const.zx:11`    | `Map`                   | `pub fn`          | `zx_abi.zx.Map(K, V)` / `zx.Map(K, V)`                         |
| `ZxSet`              | `packages/genz/src/analysis/types/abi/const.zx:13`    | `Set`                   | `pub fn`          | `zx_abi.zx.Set(K)` / `zx.Set(K)`                               |
| `ZxArena`            | `packages/genz/src/analysis/arena_runtime/const.zx:1` | `Arena`                 | `pub const`       | `zx_abi.zx.Arena` / `zx.Arena`                                 |
| `zxAllocate`         | `packages/genz/src/analysis/growth/const.zx:13`       | `allocate`              | `pub fn`          | `zx_abi.zx.allocate(...)` / `zx.allocate(...)`                 |
| `zxReserve`          | `packages/genz/src/analysis/growth/const.zx:9`        | `reserve`               | `pub inline fn`   | `zx_abi.zx.reserve(...)` / `zx.reserve(...)`                   |
| `zxReserveExclusive` | `packages/genz/src/analysis/growth/const.zx:11`       | `reserveExclusive`      | `pub fn`          | `zx_abi.zx.reserveExclusive(...)` / `zx.reserveExclusive(...)` |
| `zxRenew`            | `packages/genz/src/analysis/growth/const.zx:17`       | `renew`                 | `pub fn`          | `zx_abi.zx.renew(...)` / `zx.renew(...)`                       |
| `zxConvert`          | `packages/genz/src/analysis/growth/const.zx:23`       | `convert`               | `pub noinline fn` | `zx_abi.zx.convert(...)` / `zx.convert(...)`                   |
| `zxConvertFields`    | `packages/genz/src/analysis/growth/const.zx:19`       | `convertFields`         | 私有 `fn`         | `zx` 内部裸名 `convertFields(...)`                             |
| `zxConvertValue`     | `packages/genz/src/analysis/growth/const.zx:21`       | `convertValue`          | 私有 `fn`         | `zx` 内部裸名 `convertValue(...)`                              |
| `zxCopy`             | `packages/genz/src/analysis/growth/const.zx:33`       | `copy`                  | `pub fn`          | `zx_abi.zx.copy(...)` / `zx.copy(...)`                         |
| `zxCopySlice`        | `packages/genz/src/analysis/growth/const.zx:25`       | `copySlice`             | 私有 `fn`         | `zx` 内部裸名 `copySlice(...)`                                 |
| `zxCopyFields`       | `packages/genz/src/analysis/growth/const.zx:27`       | `copyFields`            | 私有 `fn`         | `zx` 内部裸名 `copyFields(...)`                                |
| `zxCopyUnion`        | `packages/genz/src/analysis/growth/const.zx:29`       | `copyUnion`             | 私有 `fn`         | `zx` 内部裸名 `copyUnion(...)`                                 |
| `zxCopyMap`          | `packages/genz/src/analysis/growth/const.zx:31`       | `copyMap`               | 私有 `fn`         | `zx` 内部裸名 `copyMap(...)`                                   |

> 注：`zx` 命名空间内部互相调用（例如 `Set` 调 `Map`、`copy` 调 `copySlice`/`copyFields`/`copyUnion`/`copyMap`、`convert` 调 `convertValue`/`convertFields`、`renew` 调 `reserve`/`reserveExclusive`/`allocate`、`copySlice`/`copyMap` 使用 `Slice`/`Map`）全部直接使用同容器裸名，不带任何前缀。

---

### Tier 2（Phase 2 独立波）：Store `Request` / `Adapter` 上的内部协议方法 → `Request.zx.*` / `Adapter.zx.*`

| 当前方法名             | 定义位置                                                  | 收束后目标（嵌套 `pub const zx = struct { ... };`） |
| ---------------------- | --------------------------------------------------------- | --------------------------------------------------- |
| `zxScratchBacking`     | `packages/genz/src/analysis/allocator/scratch_names.zx:1` | `T.zx.scratchBacking(ctx)`                          |
| `zxStoreClaim`         | `packages/genz/src/analysis/store/claim/const.zx:3`       | `T.zx.storeClaim(ctx)`                              |
| `zxResolveStoreSlot`   | `packages/genz/src/analysis/store/claim/const.zx:5`       | `T.zx.resolveStoreSlot(ctx, ...)`                   |
| `zxReadStoreSlot`      | `packages/genz/src/analysis/store/claim/const.zx:7`       | `T.zx.readStoreSlot(ctx, ...)`                      |
| `zxObserveStore`       | `packages/genz/src/analysis/store/claim/const.zx:15`      | `T.zx.observeStore(ctx, ...)`                       |
| `zxCommitPrepared`     | `packages/genz/src/analysis/store/claim/const.zx:17`      | `T.zx.commitPrepared(ctx, ...)`                     |
| `zxApplyPreparedEdits` | `packages/genz/src/analysis/store/claim/const.zx:19`      | `T.zx.applyPreparedEdits(ctx, ...)`                 |

**关键 Zig 语义限制**：Zig **不支持** `request.zx.storeClaim()` 自动传入 `request` 作为 `self`。嵌套进 `pub const zx = struct { ... };` 后：

- 静态调用形式为 `@TypeOf(ctx.*).zx.storeClaim(ctx)`（若 `ctx` 为值类型则 `@TypeOf(ctx).zx.<fn>(ctx)`）；
- `packages/genz/src/analysis/store/has_method.zx` 当前生成 `comptime std.meta.hasMethod(@TypeOf(ctx), "zxScratchBacking")`，需更新为检查嵌套命名空间声明：`comptime (@hasDecl(Base, "zx") and @hasDecl(Base.zx, "scratchBacking"))`（其中 `Base` 对指针自动解引用一层 `std.meta.Child`，与 `std.meta.hasMethod` 对 `*T` 的语义保持等价）。
- 同步更新 3 个直接测试调用点：
    - `packages/test/tests/stores/loop/batch_observe.zig:15`
    - `packages/test/tests/stores/loop/sparse_observe.zig:24`
    - `packages/test/tests/stores/loop/sparse_request_test.zig:22`

---

### Tier 3（Phase 3 可选独立波）：其他同类模块级生成前缀

#### 3a. 常量导出命名空间 `pub const @"zx.constants"` → `pub const zx.constants`

- 定义位置：`packages/genz/src/analysis/module/constants/const.zx:1`、`packages/genz/src/zx/render.zig:88`、`packages/compiler/src/backends/zig/modules.zig:1041`、`packages/genz/src/analysis/host/bindings/reexports/surface.zx:1`、`packages/genz/src/analysis/public_exports/constants.zx:7`。
- 消费方遍布 `packages/cli`、`packages/compiler`、`packages/pkgs` 和库发布测试 `packages/test/tests/library_publish/fixtures/barrel/zig/consumer_test.zig:17,19`。
- **必须两阶段自举过渡**（否则 `stage0` 产出 `@"zx.constants"` 与新源码期望 `.zx.constants` 会直接破坏 `stage0 -> stage1` 编译）：
    1. **Step 3a-1**：`genz` 输出 `pub const zx = struct { pub const constants = ...; };` 并保留一行兼容别名 `pub const @"zx.constants" = zx.constants;`；编译并晋升新 `stage0`。
    2. **Step 3a-2**：将 `packages/{cli,compiler,pkgs,test}` 全部切换为 `.zx.constants`，再移除兼容别名 `pub const @"zx.constants"`。
- **单模块重名防护**：若某单模块同时包含运行时 `zx` 命名空间与导出的 `constants`，必须把 `pub const constants = ...;` 合并进同一个 `pub const zx = struct { ... };`，严禁同文件出现两个 `const zx`。

#### 3b. 单文件内部私有辅助声明前缀

| 当前前缀                | 定义位置                                                  | 建议处理                                                                                                      |
| ----------------------- | --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `zx_compare_<N>`        | `packages/genz/src/analysis/comparison/const.zx:1`        | 可收束进文件级私有 `const zx_internal = struct { fn compare_0(...) ... };` 或仅去重命名为统一私有辅助命名空间 |
| `zx_shape_<N>`          | `packages/genz/src/analysis/shape/emit/const.zx:1`        | 同上                                                                                                          |
| `zx_sort_worker_<N>`    | `packages/genz/src/analysis/sorting/const.zx:1`           | 同上                                                                                                          |
| `zx_task_worker_<N>`    | `packages/genz/src/analysis/tasks/worker/const.zx:1`      | 同上                                                                                                          |
| `zx_task_allocator`     | `packages/genz/src/analysis/functions/prelude/const.zx:1` | 改为模块私有辅助命名空间或函数块内局部 `const TaskAllocator = ...;`                                           |
| `zx_parallel_allocator` | `packages/genz/src/analysis/parallel/emit/const.zx:1`     | 同上                                                                                                          |
| `zx_weaken_<N>`         | `packages/genz/src/analysis/state/ownership/const.zx:7`   | **不做迁移**（P0 Step B Pilot 3 完成后整体删除）                                                              |

> 注：如果单模块同时存在运行时 `pub const zx = struct { ... };`，上述每文件私有辅助声明（`compare_*`、`shape_*`、`sort_worker_*`、`task_worker_*`）若合并进共享模块文件的 `const zx = struct { ... }` 需注意不要与 `zx_abi.zx` 混淆；在多模块文件（`shared_types == true`）里文件自身顶层本来**没有** `const zx`（只有 `const zx_abi = @import("zxc_abi");`），因此使用 `const zx_local` 或 `const zx_helpers`（或直接在共享模式文件里放进 `const zx = struct { ... }` 专放本文件私有 helper）都很清晰。**推荐**：Tier 3b 放到 Phase 3 独立评估，不要和 Phase 1 耦合。

---

### Tier 4（明确禁止收束 / 保持原样 — Non-Goals）

以下前缀**不得**在本次计划中强行塞入 `zx` 命名空间，原因如下：

1. **`type_shards` 依赖图粒度所需的扁平顶层标识符**：
    - `zx_type_<hash>`（`packages/genz/src/analysis/names/const.zx:5`）
    - `zxc_module_<hash>`（`packages/genz/src/analysis/names/const.zx:7`）
    - `zxc_shard_private_<name>`（`packages/compiler/src/backends/zig/output/type_shards/const.zx:15`）
    - **原因**：`type_shards` 按 `zxc_abi` 顶层声明做 64 桶哈希分片与按需依赖闭包（`packages/compiler/src/backends/zig/output/type_shards/buckets.zx`）。若把成百上千个 `zx_type_*` 塞进单个 `struct`，将彻底摧毁分片隔离，导致编译耗时与峰值 RSS 剧烈退化。
2. **函数体栈上局部变量前缀**：
    - `zx_scratch_allocator` / `zx_scratch_arena` / `zx_scratch_backing` / `zx_iteration_allocator` / `zx_iteration_arena` / `zx_iteration_backing`
    - `zx_claim` / `zx_execution_claim` / `zx_prepared_edit` / `zx_pending` / `zx_execute_result`
    - `zx_sparse_*` / `zx_str_*` / `zx_map_*` / `zx_error_*` / `zx_capture_*` / `zx_detached_store_owner` / `zx_mutation_owner` / `zx_reserved_length`
    - **原因**：Zig 结构体只能承载类型级声明，不能承载函数栈上局部 `var`/`const` 变量；保留 `zx_` 前缀可稳定避免与 `in`、`allocator`、`value_N` 及顶层声明发生 Zig shadowing 错误。
3. **结构体隐式元数据字段**：
    - `zx_origin`（`packages/genz/src/analysis/types/state/const.zx:5`）及 `zx_origin_` 后缀
    - `zx_store_claim`（`packages/genz/src/analysis/store/claim/const.zx:1`）
    - **原因**：属于 struct 成员字段，且 `compiler`/`genz` 多处 Zig comptime 反射直接依赖 `@hasField(Value, "zx_origin")`，无法改为命名空间。
4. **Zig 模块导入名、外部 ABI / 链接器符号、Verilog 模块与缓存指纹域**：
    - Zig 构建图模块名：`zxc_abi`、`zxc_abi_canonical`、`zxc_standard`、`zxc_signatures`、`zxc_state`、`zxc_gateway_state`、`zxc_bridge`、`zxc_functions`、`zxc_comptime`、`zxc_c`、`zxc_napi`、`zxc_store_initial_*`、`zxc_partition_*`、以及绑定名 `zx_abi` / `zx_native` / `zx_native_*`。
    - 外部 C/WASM/链接符号：`zxc_exec_host_hooks`、`zxc_alloc`、`zxc_execute`、`zxc_reset`、`zxc_deinit`、`zxc_result_ptr`、`zxc_result_len`、`zxc_call`、`zxc_scalar_result`。
    - Verilog 模块名：`zxc_core`、`zxc_kernel`。
    - 缓存指纹/魔数域名：`zxc.zig.input.v*`、`zxc.uniqueness.*`、`zxc.bootstrap.inputs.v2`、`zxc-inputs-v1` 等。
    - Compiler 内部 IR 合成类型名：`RxInput*` / `RxOutput*`。

---

## 3. Phase 1 详细技术设计与关键陷阱清单

### 3.1 `pub const zx = struct { ... };` 的结构化 AST 组装设计

当前在 `packages/genz/src/analysis/types/definitions/build.rx` 和 `packages/genz/src/zx/types.zig:194-196` 中，`growth`、`maps`、`arena` 三个子模块分别返回独立 AST 声明表并通过 `appendTypeRows` 依次追加到顶层 `declarations`。

**关键 AST 约束**：`genz` 的 `ContainerType`（`struct { ... }`）使用连续范围 `[decls_start, decls_start + decls_count)` 引用 `nodes.declaration_rows`，而 `growth`、`maps`、`arena` 各自内部都先放了容器成员方法（`Slice` 的 2 个方法、`Map`/`Set` 方法、`Arena` 方法），随后才放外层声明（由 `declaration_start` 标记起始偏移）。因此三者的外层声明在追加后并不相邻。

**推荐实现（零改动 `ContainerType` 布局、零改动三者内部索引、零运行时转发开销）**：

1. 在 `packages/genz/src/analysis/types/definitions/` 新增 `zx_namespace` 收口步骤（或在 `packages/genz/src/zx/types.zig` 的 `TypeDefinitions.build` 中，仅当 `growth != null || maps != null || arena != null` 时触发）：
    - 先正常 `appendOwned` 将 `growth`、`maps`、`arena` 的表达式、语句、字段与声明表写入 `nodes`（但**不**把它们的外层声明加入顶层 `roots.spans`），同时记下各自外层声明区间 `[base_i + decl_start_i, base_i + decl_len_i)`。
    - 在 `nodes.declaration_rows` 尾部**追加一份连续的外层声明头拷贝**（最多仅 16 条声明头行，所有内部 `body_start`/`parameters_start`/`value_expr` 索引完全保持原值无需重定位！），记起始索引 `zx_decls_start` 与总数 `zx_decls_count`。
    - 追加一个 `ContainerType` 表达式节点（`fields_count = 0`, `decls_start = zx_decls_start`, `decls_count = zx_decls_count`）。
    - 追加唯一一条顶层常量声明：`pub const zx = struct { ... };`（`exported = exported`；单模块模式 `exported = false` 时为 `const zx = struct { ... };`，`zxc_abi` 模式 `exported = true` 时为 `pub const zx = struct { ... };`），并仅将这一条顶层声明加入 `roots.spans`。
2. **内部可见性收紧**：
    - 在 `packages/genz/src/analysis/growth/declarations/complete.zx` 中，对 `ConvertFields`、`ConvertValue`、`CopySlice`、`CopyFields`、`CopyUnion`、`CopyMap` 设置 `exported: false`（`zx` 内部私有 `fn`）；
    - 对 `Slice`、`Allocate`、`Reserve`、`ReserveExclusive`、`Renew`、`Convert`、`Copy` 以及 `Map`、`Set`、`Arena` 统一设置 `exported: true`（即使在单模块模式 `const zx = struct { ... }` 内，对外暴露的成员也必须是 `pub`，外部才能通过 `zx.Slice` / `zx.copy` 访问！）。
    - ⚠️ **细节陷阱**：原代码 `complete.zx:63` / `map_runtime/declarations/publish.zx:63,79` / `arena_runtime/declarations/publish.zx:20` 用 `state.source.exported` 控制外层声明是否 `pub`（单模块下 `exported = false`）。放进 `const zx = struct { ... };` 后：**外层 `const zx` 本身**用 `exported` 控制 `pub`，而 `zx` **内部供外部调用的 10 个公开成员必须无条件 `pub`（`exported: true`）**，否则单模块模式下 `zx.copy` 会报 `error: 'copy' is not marked 'pub'`！

### 3.2 统一引用辅助函数（消除重复拼接与硬编码字符串）

把现有的 `packages/genz/src/analysis/string_append/named_ref.zx` 抽提升级为通用 `runtime_ref`（例如放在 `packages/genz/src/analysis/runtime/ref.zx`），统一处理：

- `shared_types == false` → 发射 `zx.<member>`（`Identifier("zx")` + `Field(member)`）
- `shared_types == true` → 发射 `zx_abi.zx.<member>`（`Identifier("zx_abi")` + `Field("zx")` + `Field(member)`）

同时在 `packages/genz/src/analysis/runtime/const.zx`（或对应 `const.zx`）定义唯一常量 `export const namespace_name: string = "zx"`，并将所有调用点统一收口到该 helper：

1. `packages/genz/src/analysis/allocator/arena_type.zx`（`ZxArena` → `Arena`）
2. `packages/genz/src/analysis/expressions/evaluate/copy_result.zx`（`zxCopy` → `copy`）
3. `packages/genz/src/analysis/growth/target.zx`（`zxReserve` / `zxReserveExclusive` / `zxAllocate` / `zxRenew` → `reserve` / `reserveExclusive` / `allocate` / `renew`）
4. `packages/genz/src/analysis/state/conversion/emit/helper_call.zx`（`zxConvert` → `convert`）
5. `packages/genz/src/analysis/string_append/emit_copy.zx`（`reserve_exclusive_name`）
6. `packages/genz/src/analysis/string_append/emit_init.zx:59`（消除硬编码 `"ZxSlice"`）
7. `packages/genz/src/analysis/string_append/wrap_buffers.zx:70`（消除硬编码 `"ZxSlice"`）
8. `packages/genz/src/analysis/map_runtime/opt_to_state.zx:32`（消除硬编码 `"ZxSlice"`）
9. `packages/genz/src/analysis/map_runtime/declarations/containers/set_container.zx:38`（消除硬编码 `"ZxMap"`，改用 `map_type_name` = `"Map"`）
10. `packages/genz/src/analysis/map_runtime/declarations/publish.zx:47,68`（消除硬编码 `"ZxMap"` / `"ZxSet"`，改用常量）

---

### 3.3 七大必查陷阱清单（实施前逐条核对）

#### 陷阱 1：`zxConvert` 的 `noinline` 硬编码（高危！丢失会引发体积/RSS 退化）

- **位置**：`packages/genz/src/printer/declaration/function.zx:58-62`
    ```zx
    const noinline_helper =
        unprefixed && bytes.equals(name, bytes.fromText("zxConvert"))
    ```
- **问题**：`zxConvert` 改名为 `convert` 后，如果直接把 `"zxConvert"` 改成 `"convert"`，会误伤可能叫 `convert` 的其他函数；如果漏改，则会丢失 `noinline` 导致 Zig 内联爆炸！
- **正确修复**：
    - 在 AST 函数声明表（`ast/declarations/function.zx`、`ast/declarations/table/*`、`ast/rows/declarations.d.zx`、`printer/model/declarations.zx`、`genz/src/node.zig`）增加显式 `function_noinline: bool[]` 列（或将 `function_inlined` 升级为 `InlineHint`：`Default` / `Inline` / `Noinline`），在 `growth/declarations/complete.zx` 中仅对 `Method.Convert` 设置 `noinline: true`，并彻底删除 `printer/declaration/function.zx:58-59` 的函数名硬编码。
    - 若想把首波改动面压到最小，也可先作为过渡在 `complete.zx` + `function.zx` 核验 `function_noinline` 字段后再删硬编码；无论哪种方式，**必须用生成代码检查确认 `pub noinline fn convert(` 仍在输出中**。

#### 陷阱 2：预计算 AST 表达式节点计数 `+1` 偏移（三处精确位置！）

由于 `ZxSlice(T)` → `zx.Slice(T)`、`ZxMap(K, V)` → `zx.Map(K, V)`、`zx_abi.ZxMap(K, V)` → `zx_abi.zx.Map(K, V)` 各增加 1 个 `ExpressionsKind.Field` 节点，以下 3 处预计算节点偏移**必须同步 `+1`**，否则会触发 AST 节点 ID 错位崩溃：

1. **State `List` 类型构造**（`zxc_abi` 与单模块内）：
    - `packages/genz/src/analysis/types/state/const.zx:19`：`list_nodes: 4 -> 5`
    - `packages/genz/src/analysis/types/state/construct/list.zx:40-53`：
        - 原 3 节点：`[ConstSlice, Identifier("ZxSlice"), Call(callee = start + 1)]`（`selected.zx` 再追加 1 个 `Identifier(name)` = 4）
        - 改 4 节点：`[ConstSlice, Identifier("zx"), Field(target = start + 1, name = "Slice"), Call(callee = start + 2)]`（`selected.zx` 再追加 1 个 `Identifier(name)` = 5，`declaration_value = in.value - 1` 自动指向 `Call`）
2. **ABI 定义 `Map`/`Set` 类型构造**（`zxc_abi` 与单模块内）：
    - `packages/genz/src/analysis/types/definitions/construct.zx:39-61`：
        - `map_or_set` 节点数从 `wrapped_nodes (2)` 改为 `pointer_nodes (3)`
        - `value` 索引从 `start + 1` 改为 `start + 2`
    - `packages/genz/src/analysis/types/definitions/construct/map_set.zx:31-48`：
        - 原 2 节点：`[Identifier("ZxMap"), Call(callee = start)]`
        - 改 3 节点：`[Identifier("zx"), Field(target = start, name = "Map"|"Set"), Call(callee = start + 1)]`
3. **Shared-ABI `Map`/`Set` 引用构造**（多模块消费者引用 `zx_abi`）：
    - `packages/genz/src/analysis/types/abi/const.zx`：新增 `export const map_set_nodes: u64 = 4`
    - `packages/genz/src/analysis/types/abi/span.zx:16`：`in.target == Kind.Map || in.target == Kind.Set => map_set_nodes`（`types/abi/construct.zx:51` 的 `value = end - 1` 自动适配）
    - `packages/genz/src/analysis/types/abi/emit/map_set.zx:32-53`：
        - 原 3 节点：`[Identifier("zx_abi"), Field(target = start, name = "ZxMap"), Call(callee = start + 1)]`
        - 改 4 节点：`[Identifier("zx_abi"), Field(target = start, name = "zx"), Field(target = start + 1, name = "Map"|"Set"), Call(callee = start + 2)]`

#### 陷阱 3：`type_shards` 依赖闭包与分片根种子

- `packages/compiler/src/backends/zig/output/type_shards/root_scope.zx:35-44`：
    - 将 `"ZxSlice"`, `"ZxMap"`, `"ZxSet"`, `"ZxArena"`, `"zxConvert"`, `"zxCopy"` 6 条合并替换为单条 `"zx"`。
- `type_shards` 兼容性已核实：
    - `type_shards/source/push_expr.zx:40-61` + `push_decls.zx` 已原生支持 `ContainerType`（`pub const zx = struct { ... };`）的嵌套声明与 shadow 追踪；
    - `type_shards/source/push_expr.zx:64-67` 遍历 `Field(Identifier("zx"), "Slice")` 时会推入 `Identifier("zx")`，正确把 `zx_type_*` 对 `zx.Slice` 的依赖记到顶层 `"zx"` 上；
    - `type_shards/scope/scan.zx:86-99` 扫描 `zx_abi.zx.copy` 时 `selector(after)` 提取首段成员 `"zx"`，精确命中 `sources.abi` 中的 `"zx"`。
- **性能确认**：原 `root_scope.zx` 已将 6 个符号全部种子化进 bucket 0（`isolated` root shard），收束为单个 `pub const zx` 后 bucket 0 代码量持平且减少顶层转发别名；Zig 对 `struct` 内声明惰性 Sema，未调用的 `Map`/`Arena`/`copy` 不产生实例化开销。

#### 陷阱 4：缓存指纹版本递增

- `packages/compiler/src/backends/zig/fingerprint/const.zx:1`：将 `domain` 从 `"zxc.zig.input.v94"` 递增为 `"zxc.zig.input.v95"`（或递增当前最新版本号），防止复用旧缓存中仍引用 `zx_abi.ZxSlice` / `zx_abi.zxCopy` 的模块源码。

#### 陷阱 5：单模块模式下的 `zx` 顶层名冲突检查

- 普通 ZX 函数名会被 mangled 为 `zxc_module_*`，参数名为 `in`，局部变量为 `value_N`，默认入口为 `execute`/`executeIn`/`executeValue`/`executeState`，常规情况下不冲突。
- 需额外增加单测覆盖：**单模块或库导出包含 `export function zx(...)` 或局部变量 `const zx = ...`**，确认生成代码无 Zig shadowing/redeclaration 冲突。

#### 陷阱 6：测试套件断言同步更新清单

以下测试直接断言或调用旧生成符号，Phase 1 需同步更新：

- `packages/test/tests/collections/iterate_buffer/ownership/shape.zig:39,45,53`（`"zxRenew"`, `"zxReserveExclusive"`, `"zxAllocate"` → 注意 AST 节点从裸 `Identifier` 变为 `FieldAccess`，需检查该文件如何提取被调函数名！）
- `packages/test/tests/collections/s4a2b_loop_string_copy_test.zig:130,131,233,278`（`"zxReserveExclusive"`, `"ZxSlice"` → `"zx.reserveExclusive"`, `"zx.Slice"`）
- `packages/test/tests/collections/s4b1_map_set_test.zig:179,223,224,451`（`"ZxMap("`, `"ZxMap"`, `"ZxSet"`, `"ZxSet("` → `"zx.Map("`, `"zx.Set("` 等）
- `packages/test/tests/collections/state_threading/shape_test.zig:52,53`（`"zxReserve("`, `"zxReserveExclusive("` → `"zx.reserve("`, `"zx.reserveExclusive("`）
- `packages/test/tests/core/bytes_index/compile.zig:66`（`"zxReserve("` → `"zx.reserve("`）
- `packages/test/tests/core/bytes_index/root.zig:45,58,59,60,72`（`abi.ZxSlice(u64)` → `abi.zx.Slice(u64)`，`abi.zxReserveExclusive(...)` → `abi.zx.reserveExclusive(...)`）
- `packages/test/tests/language/types/tagged_union/codegen_test.zig:126,127,181,182`（`"ZxSlice(*const "`, `"ZxSlice("` → `"zx.Slice(*const "`, `"zx.Slice("`）
- `packages/test/tests/ownership/returns_test.zig:2144,2174,2188,2853,2863`（`"ZxArena).init("` → `"zx.Arena).init("`，`"zxCopy("` → `"zx.copy("`）

#### 陷阱 7：自举交界与分步回滚安全

- 本重构修改了 `zxc_abi` 导出符号名（`zx_abi.ZxSlice` → `zx_abi.zx.Slice` 等），**所有消费方与 `zxc_abi` 均由同一版本 `zxc-bootstrap` 成对生成**，因此：
    - `stage0`（旧引导器）编译仓库代码生成 `stage1` 时，全链路使用旧符号，**零自举断层**；
    - `stage1`（新生成器）重新生成全仓代码编出 `stage2` 时，全链路使用新 `zx.*` 符号；
    - `stage2` 生成 `stage3` 验证 `sha256(stage2) == sha256(stage3)` 按位不动点。
- **切记**：Phase 1 中**不要**顺手修改 `packages/{cli,compiler,pkgs}` 直接消费的 `@"zx.constants"`（留到 Phase 3a 按两阶段自举桥单独做），以免引入 `stage0 -> stage1` 跨版本接口不兼容。

---

## 4. 分波执行路线（先试点验证，再全量收口）

### Wave A（Phase 1：Tier 1 顶层运行时原语收束进 `zx` 命名空间）

1. **Step 1（AST `noinline` 与通用 `runtime_ref` 基础设施）**：
    - 补齐 `function_noinline`（或 `InlineHint`）消除 `printer/declaration/function.zx:59` 的 `"zxConvert"` 硬编码；
    - 建立 `runtime/ref.zx` 统一生成 `zx.<member>` / `zx_abi.zx.<member>`。
2. **Step 2（`types/definitions` 组装 `pub const zx = struct { ... };` + 同步全部定义与引用点）**：
    - 更新 `growth/const.zx`、`arena_runtime/const.zx`、`types/state/const.zx`、`types/abi/const.zx`；
    - 更新 3 处预计算 AST 节点数（`list_nodes = 5`、`definitions/construct.zx` `map_or_set = 3`、`abi/span.zx` `map_set_nodes = 4`）；
    - 消除 `map_runtime/` 与 `string_append/` 中的硬编码 `"ZxSlice"` / `"ZxMap"` / `"ZxSet"`；
    - 更新 `type_shards/root_scope.zx` 种子表与 `fingerprint/const.zx` 版本号；
    - 同步更新 §3.3 陷阱 6 所列测试断言，并补 1 个单模块导出/变量防冲突测试。
3. **Step 3（小范围试点验证，严禁直接跑全量）**：
    - 确认 `export ZXC_RESIDENT_GENERATOR=0`，增量构建 `stage1`；
    - 先跑定向单测：`test-ownership-contracts`、`test-map-set`、`test-loop-string-copy`、TaggedUnion 与 `bytes_index` 测试；
    - 跑 `scripts/smoke_stage1.py`（检查生成产物中确认存在 `pub const zx = struct`、`pub noinline fn convert(`、且无旧 `ZxSlice`/`ZxMap`/`ZxSet`/`ZxArena`/`zxCopy`/`zxConvert`/`zxReserve` 残留，同时核验 `<= 12s / 1200 MB / 13 MB` 红线且相对基线无明显回退）。
4. **Step 4（Tier 2 全验封口与晋升）**：
    - `zxc fmt --write && zxc lint`（0 错误，所有新增/改动 `.zx` `<= 240` 行）；
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）；
    - 执行 1 次清缓存三阶段自编译（`stage1 == stage2 == stage3` 按位不动点），跑冷 `main.json`/`execution.json` 基准与 `compiler` `test-rx` / `test` 回归；
    - 晋升新 `stage2` 引导器，更新 `HANDOFF.md` 与独立波次归档后全量提交推送。

### Wave B（Phase 2，独立波：Tier 2 Store 协议方法收束进 `Request.zx` / `Adapter.zx`）

1. 修改 `packages/genz/src/analysis/store/has_method.zx` 支持检测 `@hasDecl(Base, "zx") and @hasDecl(Base.zx, method)`。
2. 将 `Request` 与 `Adapter` 上的 7 个 `zx*` 方法收束到结构体内部 `pub const zx = struct { ... };`，所有调用点改为静态类型命名空间调用 `@TypeOf(ctx.*).zx.<method>(ctx, ...)`。
3. 更新 `packages/test/tests/stores/loop/{batch_observe,sparse_observe,sparse_request_test}.zig`。
4. 定向跑 `packages/test` Store 套件 + `stage1` 冒烟 + 规则门禁，通过后独立提交。

### Wave C（Phase 3，按需独立波：Tier 3a `zx.constants` 与 Tier 3b 文件内私有辅助前缀）

1. **Tier 3a（`@"zx.constants"` → `zx.constants`）**：
    - Sub-wave C1：`genz` 输出 `zx.constants` 并附带过渡别名 `pub const @"zx.constants" = zx.constants;`（若同文件已有运行时 `zx` 则合并入同一 `struct`），验证三阶段不动点并晋升 `stage0`。
    - Sub-wave C2：批量迁移 `packages/{cli,compiler,pkgs,test}` 消费方至 `.zx.constants`，删除过渡别名，全量验证收口。
2. **Tier 3b（文件内私有 `zx_compare_*` / `zx_shape_*` / `zx_*_worker_*` / `zx_*_allocator`）**：
    - 仅在确认无阴影冲突且不增加 `type_shards` 复杂度前提下收束到文件私有 `const zx_internal = struct { ... };`。

---

## 5. 验收完成标准（Definition of Done）

Phase 1 完成时必须全部满足：

1. **零旧平铺运行时符号残留**：
    - 生成的 `types.zig`（`zxc_abi`）与单模块 `.zig` 中不再出现顶层 `ZxSlice`、`ZxMap`、`ZxSet`、`ZxArena`、`zxAllocate`、`zxReserve`、`zxReserveExclusive`、`zxRenew`、`zxConvert`、`zxConvertFields`、`zxConvertValue`、`zxCopy`、`zxCopySlice`、`zxCopyFields`、`zxCopyUnion`、`zxCopyMap`。
    - 仓库内 `git grep -E '"(Zx(Slice|Map|Set|Arena)|zx(Allocate|Reserve|ReserveExclusive|Renew|Convert|Copy)[A-Za-z]*)"' -- packages/genz/ packages/compiler/` 返回空。
2. **关键生成属性未丢失**：
    - `zx.convert` 保持 `noinline`（且不再依赖 printer 中的字符串名硬编码）；
    - `zx.reserve` 保持 `inline`；
    - `convertFields`/`convertValue`/`copySlice`/`copyFields`/`copyUnion`/`copyMap` 在 `zx` 内为非 `pub` 私有函数；
    - `type_shards` 正常产出分片，未引入整文件依赖退化。
3. **构建、不动点与性能红线全绿**：
    - `scripts/smoke_stage1.py`：`STAGE1_SMOKE=PASS`，墙钟与峰值 RSS 相对当前基线（`w231-stage2`：`6.59s / 245 MB / 10.94 MB`）无明显退化（墙钟 `+<= 1s`、RSS 无显著抬升、`__TEXT` 无膨胀）；
    - 三阶段自编译按位不动点：`sha256(stage2) == sha256(stage3)`；
    - 定向测试全过：`test-ownership-contracts`、`test-map-set`、`test-loop-string-copy`、TaggedUnion / `bytes_index`、`compiler` `test-rx` & `test`；
    - `REPO_RULES=PASS`、四类越界零新增、`zxc fmt --write && zxc lint` 0 错误。
