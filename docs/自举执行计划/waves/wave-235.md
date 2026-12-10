# Wave 235 归档：`zx` 命名空间收束 Phase 2（Store `Request.zx` 与 `Adapter.zx` 协议方法收束）

- **基线提交**：`master@cf1621512`
- **轨道定位**：按 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 2（Wave B：Store 协议方法收束，零 P0 `copy(...)`/`zx_weaken` 混杂，零非测试 `.zig` 改动）** —— 将 Store `Request` 与 `Adapter`（`StoreContext_N`）上的 7 个内部协议方法（`zxScratchBacking`、`zxStoreClaim`、`zxResolveStoreSlot`、`zxReadStoreSlot`、`zxObserveStore`、`zxCommitPrepared`、`zxApplyPreparedEdits`）收束进结构体嵌套 `pub const zx = struct { ... };`，同步升级 `hasMethod` 检测、生成调用点与 Store 测试。

## 1. 改动摘要

1. **命名空间能力检测与静态调用原语（[base_type.zx](../../../packages/genz/src/analysis/store/base_type.zx)、[has_method.zx](../../../packages/genz/src/analysis/store/has_method.zx)、[invoke_zx.zx](../../../packages/genz/src/analysis/store/invoke_zx.zx)）**：
    - 新增 `baseType` 提取 `if (@typeInfo(@TypeOf(ctx)) == .pointer) std.meta.Child(@TypeOf(ctx)) else @TypeOf(ctx)`；
    - 更新 [has_method.zx](../../../packages/genz/src/analysis/store/has_method.zx) 为 `comptime (if (@typeInfo(Base) == .@"struct") (@hasDecl(Base, "zx") and @hasDecl(Base.zx, method)) else false)`；
    - 新增 [invoke_zx.zx](../../../packages/genz/src/analysis/store/invoke_zx.zx) 统一发射 `Base.zx.<method>(target, args...)`。
2. **协议方法名常量与 10 处生成调用点更新（[scratch_names.zx](../../../packages/genz/src/analysis/allocator/scratch_names.zx)、[claim/const.zx](../../../packages/genz/src/analysis/store/claim/const.zx)、[allocator/scratch_backing.zx](../../../packages/genz/src/analysis/allocator/scratch_backing.zx)、[sparse_setup.zx](../../../packages/genz/src/analysis/statements/emit/sparse_setup.zx)、[observe_value.zx](../../../packages/genz/src/analysis/store/claim/observe_value.zx)、[slot_pointer.zx](../../../packages/genz/src/analysis/store/claim/slot_pointer.zx)、[apply_edit.zx](../../../packages/genz/src/analysis/store/request/commit/apply_edit.zx)、[edit.zx](../../../packages/genz/src/analysis/store/request/commit/edit.zx)、[sparse_publish.zx](../../../packages/genz/src/analysis/store/transaction/sparse_publish.zx)、[adapter/{commit,read_slot,resolve_slot}.zx](../../../packages/genz/src/analysis/store/adapter/commit.zx)）**：
    - 将 `"zxScratchBacking"` / `"zxStoreClaim"` / `"zxResolveStoreSlot"` / `"zxReadStoreSlot"` / `"zxObserveStore"` / `"zxCommitPrepared"` / `"zxApplyPreparedEdits"` 统一去 `zx` 前缀并小驼峰化为 `"scratchBacking"`、`"storeClaim"`、`"resolveStoreSlot"`、`"readStoreSlot"`、`"observeStore"`、`"commitPrepared"`、`"applyPreparedEdits"`，全仓 10 处发射调用点统一切换为 `invokeZx` / `Request.zx.applyPreparedEdits`。
3. **`Request.zx` 与 `Adapter.zx` 结构收束（[request/{model,prepare,mark_zx,container,build.rx}](../../../packages/genz/src/analysis/store/request/container.zx)、[adapter/{model,initialize,finish,mark_zx,parameters,begin,commit,observe,read_slot,resolve_slot,scratch_backing,container,build.rx}](../../../packages/genz/src/analysis/store/adapter/container.zx)）**：
    - `Request`（[request/container.zx](../../../packages/genz/src/analysis/store/request/container.zx)）通过 [request/mark_zx.zx](../../../packages/genz/src/analysis/store/request/mark_zx.zx) 与 `zx_count` 边界将 6 个 `Request` 协议方法打包进 `pub const zx = struct { ... };`；
    - `Adapter`（`const StoreContext_N = struct { ... }`，[adapter/container.zx](../../../packages/genz/src/analysis/store/adapter/container.zx)）通过 [adapter/mark_zx.zx](../../../packages/genz/src/analysis/store/adapter/mark_zx.zx) 与 `zx_count` 打包进嵌套 `pub const zx = struct { ... };`。因 Zig 块内局部具名结构体 `StoreContext_N` 不允许方法签名直接自引 `StoreContext_N`，[adapter/parameters.zx](../../../packages/genz/src/analysis/store/adapter/parameters.zx) 区分 `self_any: bool`：外层 `begin` / `commit` 保持 `self: @This()`，嵌套 `Adapter.zx.*` 协议方法统一使用 `self: anytype`（同步调整 `observe` / `read_slot` / `resolve_slot` / `scratch_backing` 与 `finish.zx` 仅在封口生成 `context_name`）。
4. **缓存指纹与测试同步（[fingerprint/const.zx](../../../packages/compiler/src/backends/zig/fingerprint/const.zx)、[batch_observe.zig](../../../packages/test/tests/stores/loop/batch_observe.zig)、[sparse_observe.zig](../../../packages/test/tests/stores/loop/sparse_observe.zig)、[sparse_request_test.zig](../../../packages/test/tests/stores/loop/sparse_request_test.zig)）**：
    - 递增缓存指纹至 `"zxc.zig.input.v97"`，更新 3 个 Store 循环测试对 `.zx.<method>` 的调用。

## 2. 量化结果与验证证据

- **命名规范与代码门禁**：
    - `TIER2_DOD_GREP=PASS`（`packages/genz/`、`packages/compiler/`、`packages/test/` 零 `zxScratchBacking` / `zxStoreClaim` / `zxResolveStoreSlot` / `zxReadStoreSlot` / `zxObserveStore` / `zxCommitPrepared` / `zxApplyPreparedEdits` 残留）；
    - `FMT_AND_LINT=PASS`（31 个新建/修改 `.zx`/`.rx` 文件全部零错误且 `<= 233` 行；`PROD_ZIG NET=0`）。
- **三阶段按位不动点与晋升**：
    - `w235-stage2`：**`11,568,496 B`（`11.03 MB`）**、`Segment __TEXT = 11,361,406 B`；
    - `sha256(w235-stage2) == sha256(w235-stage3) == cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`（洁净 `bootstrap-functions` 全编按位不动点）；已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **性能与端到端实测（`w235-stage2`）**：
    - `smoke_stage1.py`（`main.json`）：`w235-stage1` `7.82s / 244 MB / 11.03 MB`；`w235-stage2` **`6.62s / 245 MB / 11.03 MB`**（`infer 1886ms, emit 3877ms, write 283ms`，`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.33s real / 243.6 MiB RSS`**（`255,410,176 B`, `peak 237.4 MiB` / `248,890,376 B`；`infer 1873ms, emit 3850ms, write 270ms`；较 `w234-stage2` **`-0.28s / -50.2 MiB`**）；
        - `execution.json`：**`7.54s real / 334.5 MiB RSS`**（`350,765,056 B`, `peak 330.3 MiB` / `346,309,520 B`；`infer 2458ms, emit 4461ms, write 314ms`；较 `w234-stage2` **`-0.28s / -2.4 MiB`**）。
    - `calc.zx`（`--mode app --optimize small`，`w235-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，`167,304 B`，输入 `20` 输出 `'42'`）：
        - 空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`5.13s real / 311.7 MiB RSS`**（`peak 73.9 MiB`）；
        - `B1`（`--no-cache`，暖工具链）：**`0.89s real / 242.4 MiB RSS`**（`peak 5.8 MiB`）；
        - 暖工具链填充：**`0.66s real / 168.9 MiB RSS`**；暖增量构建（变更 `--out` 路径）：**`0.65s real / 169.1 MiB RSS`**。
- **回归矩阵（均用 `w235-stage2` `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - **`packages/compiler`**：`29/29 steps, 380/380 tests passed`（`test-rx` **`39/39`**、`zx-frontend-tests` **`320/320`**、`zx-integration-tests` **`21/21`**）；
    - **`packages/cli`**：`99/99 steps, 35/35 tests passed`（`zx-runtime-tests` **`31/31`**、`zx-store-tests` **`4/4`**）；
    - **`packages/test` 12 套定向套件全绿**：`test-stores`、`test-rx-store-loop`、`test-rx-store-runtime`、`test-rx-store-io`、`test-store-alias-lifetime`、`test-store-ownership-proof`、`test-rx-memory-state`、`test-ownership-contracts`、`test-library-store-publish`、`test-library-rx-boundary`、`test-scalar-wrapper`、`test-types-sharding`；
    - **`test-store-reclamation`**：`readonly.zig` `2/2` 通过，`borrowed.zig`、`failure.zig`、`owned.zig` 中 3 项 OOM 注入失败（`SwallowedOutOfMemoryError` / `TestUnexpectedResult`）已在 `w234-stage2` 基线对照复现（完全一致的 `30/34 steps` 失败），确认非本波回归。

## 3. 下步推进

- [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 1 与 Phase 2 全部收官**（Phase 3 为可选扩展项、暂缓）。
- **下波立即切回 P0 严格无标注生命周期模型 Step B Pilot 3**（基于 Wave 232 `ZXC_CHECK_OWNERSHIP=1` `807` 基线收紧误报 → 全仓真实快照点显式 `copy(...)` 迁移 → 编译器对隐式 COW 硬报错并退役 `zx_weaken`）。
