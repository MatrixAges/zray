# Wave 234 归档：`zx` 命名空间收束 Phase 1 收尾（Tier 1B 生成产物与哈希符号 `<3字符type>_<8位base36>` 短命名）

- **基线提交**：`master@1d4439ffe`
- **轨道定位**：按用户优先指令完成 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 1 / Tier 1B（独立纯重构波，零 P0 `copy(...)`/`zx_weaken` 混杂）** —— 建立共享纯 ZX 8 位 Base36 编码模块 [core/hash/base36/](../../../packages/core/src/hash/base36/)，将全仓生成文件与顶层哈希符号从长 hex（16–64 位）统一切换为 `<3字符type>_<8位base36>` 小写 `[0-9a-z]` 短命名，并修复短命名后 `mod_* < zx_abi` 暴露出的 `type_shards` `@import` 顺序依赖缺陷。

## 1. 改动摘要

1. **共享纯 ZX 8 位 Base36 编码器（[const.zx](../../../packages/core/src/hash/base36/const.zx)、[encode_u64.zx](../../../packages/core/src/hash/base36/encode_u64.zx)、[from_bytes.zx](../../../packages/core/src/hash/base36/from_bytes.zx)、[from_hex.zx](../../../packages/core/src/hash/base36/from_hex.zx)、[source_packages.zig](../../../packages/compiler/build/source_packages.zig)）**：
    - 在 `packages/core/src/hash/base36/` 按单默认导出规范实现大端前 8 字节 / 前 16 hex 字符到固定 8 位 `[0-9a-z]` 小写 Base36 的确定性转换（`fromBytes` 与 `fromHex` 数学同态一致，`0 -> 00000000`、`0xff*8 -> 1264sgsf`），并注册 4 个 `core/hash/base36/*` 包名。
2. **`genz` 命名切换与确定性碰撞防御（[const.zx](../../../packages/genz/src/analysis/names/const.zx)、[collision_free.zx](../../../packages/genz/src/analysis/names/collision_free.zx)、[functions.zx](../../../packages/genz/src/analysis/names/functions.zx)、[types.zx](../../../packages/genz/src/analysis/names/types.zx)、[analyze.rx](../../../packages/genz/src/analysis/names/analyze.rx)、[state/const.zx](../../../packages/genz/src/analysis/types/state/const.zx)、[state/name.zx](../../../packages/genz/src/analysis/types/state/name.zx)、[state/view_name.zx](../../../packages/genz/src/analysis/types/state/view_name.zx)、[selected.zx](../../../packages/genz/src/analysis/types/state/construct/selected.zx)、[shared/named.zx](../../../packages/genz/src/analysis/types/shared/named.zx)）**：
    - `type_prefix`：`zx_type_` → `typ_`；`function_prefix`：`zxc_module_` → `mod_`；`state_prefix`：`value_` → `val_`；`view_prefix`：`view_` → `viw_`；新增 `viewName` 剥离 `val_` 前缀，确保生成 `viw_<8b36>` 而非 `viw_val_<8b36>`；
    - 新增 [collision_free.zx](../../../packages/genz/src/analysis/names/collision_free.zx) 在 `names/types.zx` 与 `names/functions.zx` 核查相同短名是否来自不同完整 SHA-256 摘要，杜绝静默覆盖（允许相同结构摘要正常去重）；
    - `zxc_partition_<N>.o` 与 `zxc_partition_panic` 按跨阶段自举规则原样保留。
3. **`compiler` 发布文件、分片命名、顺序扫描修复与缓存版本（[publication/const.zx](../../../packages/compiler/src/backends/zig/publication/const.zx)、[publication/parts.zx](../../../packages/compiler/src/backends/zig/publication/parts.zx)、[prepare_library.zx](../../../packages/compiler/src/backends/zig/store_initializers/workflow/prepare_library.zx)、[record_shard.zx](../../../packages/compiler/src/backends/zig/output/type_shards/render/record_shard.zx)、[scope/scan.zx](../../../packages/compiler/src/backends/zig/output/type_shards/scope/scan.zx)、[scope/signatures.zx](../../../packages/compiler/src/backends/zig/output/type_shards/scope/signatures.zx)、[fingerprint/const.zx](../../../packages/compiler/src/backends/zig/fingerprint/const.zx)）**：
    - `public_` → `pub_`、`zxc_store_initial_` → `ini_`、`types/abi_<id>_<14hex>.zig` → `types/abi_<id>_<8b36>.zig`（保留 `part_<N>/abi.hash` 64 位 BLAKE3 全摘要）；缓存指纹递增至 `"zxc.zig.input.v96"`；
    - **根因修复**：因 `"mod_*" < "std" < "zx_abi"`，`type_shards/source/collect.zx` 按名排序后会将 `const zx_abi = @import("zxc_abi");` 排到 `signatures.zig` 末尾导致单遍扫描漏收，遂升级 [scope/scan.zx](../../../packages/compiler/src/backends/zig/output/type_shards/scope/scan.zx) 为发现迟来 `@import` 绑定自动重扫一遍（常见导入置顶文件 0 额外扫描），并在 [scope/signatures.zx](../../../packages/compiler/src/backends/zig/output/type_shards/scope/signatures.zx) 将非导出声明置前、保持惯用排序快速路径。
4. **测试同步与覆盖增强（[scalar_wrapper/codegen_test.zig](../../../packages/test/tests/language/types/scalar_wrapper/codegen_test.zig)、[tagged_union/codegen_test.zig](../../../packages/test/tests/language/types/tagged_union/codegen_test.zig)、[library/bundle_test.zig](../../../packages/test/tests/library/bundle_test.zig)、[entry_test.ts](../../../packages/test/tests/library_publish/entry_test.ts)、[runtime_test.ts](../../../packages/test/tests/library_publish/runtime_test.ts)、[types_sharding/fixture.zig](../../../packages/test/tests/incremental/types_sharding/fixture.zig)）**：
    - 更新上述测试对 `typ_`/`val_`/`viw_`/`pub_`/`mod_`/`types/abi_<id>_<8b36>.zig` 的断言；在 `bundle_test.zig` 新增 Base36 边界用例与零旧名回归断言；在 `types_sharding/fixture.zig` 将私有 `@import("zxc_abi")` 命名 `zz_abi` 置于末尾锁死迟来导入回归覆盖。

## 2. 量化结果与验证证据

- **命名规范与代码门禁**：
    - `DOD_GREP=PASS`（`packages/genz/` 与 `packages/compiler/` 零旧常量字符串）、`FMT_AND_LINT=PASS`（15+2 个新改 `.zx`/`.rx` 零错误且全 `<= 240` 行）；
    - 抽检 `w234-stage1` 发射之 `main.json`：`types/abi_00_*.zig` 含 `pub const zx = struct {` 与 `pub noinline fn convert(`，`typ_` 1,420 条、`val_` 179 条、`viw_` 38 条，`types/abi_<2hex>_<8b36>.zig` 65 个零异常，`zxc_module_*`/`zxc_store_initial_*`/`public_*` 产物文件数为 `0`。
    - 自研构建 `core/hash/base36/{from_bytes,from_hex}.zx` 实测运行 `{"b1":true,"b2":true,"b3":true,"b4":true,"b5":true,"b6":true,"ff_bytes":"1264sgsf","ff_hex":"1264sgsf","sha_bytes":"q2vd8mei","sha_hex":"q2vd8mei"}`（`sha256(".")` 一致性通过）。
- **三阶段按位不动点与晋升**：
    - `w234-stage2`：**`11,568,496 B`（`11.03 MB`）**、`Segment __TEXT = 11,359,356 B`（`Section __text = 10,120,096 B`）；
    - `sha256(w234-stage2) == sha256(w234-stage3) == 678eed7ff0ac1a1dff0d042cda03e8dd04f1c58037448e913f887f2b9d74e878`（洁净 `bootstrap-functions` 全编按位不动点）；已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **性能与端到端实测（`w234-stage2`）**：
    - `smoke_stage1.py`（`main.json`）：`w234-stage1` `7.70s / 245 MB / 11.00 MB`；`w234-stage2` **`6.62s / 254 MB / 11.03 MB`**（`infer 1905ms, emit 3840ms, write 289ms`，`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.61s real / 293.8 MiB`**（`308,117,504 B`, `peak 284.9 MiB`；较 `w233-stage2` **`-0.07s / -4.9 MiB`**）；
        - `execution.json`：**`7.82s real / 336.9 MiB`**（`353,288,192 B`, `peak 332.7 MiB`；`infer 2457ms, emit 4579ms, write 534ms`）。
    - `calc.zx`（`--mode app --optimize small`，`w234-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，`167,272 B`，输出 `'42'`）：
        - 空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`4.22s real / 311.7 MiB`**（`peak 73.8 MiB`）；
        - `B1`（`--no-cache`）：**`1.43s real / 309.9 MiB`**；
        - 暖工具链填充：**`4.22s real / 310.7 MiB`**；暖增量构建（变更 `--out` 路径）：**`0.66s real / 168.4 MiB`**。
- **回归矩阵（均用 `w234-stage2` `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - **`packages/compiler`**：`test-rx`（**`39/39`**）与 `test`（**`341/341`**）全绿；
    - **`packages/cli`**：`test`（**`35/35`**）全绿；
    - **`packages/test` Zig 10 套定向套件**（**`76/76` steps、`410/410` tests 全绿**）：`test-scalar-wrapper`、`test-types-sharding`、`test-library-link`、`test-library-codec`、`test-tagged-union`（`27/27`）、`test-ownership-contracts`（`118/118`）、`test-map-set`（`10/10`）、`test-loop-string-copy`（`4/4`）、`test-bytes-index`（`2/2`）、`test-stores`（`236/236`）；
    - **`packages/test` `test-library-publish`**：12 套中 **`11/12` 全绿**（`runtime` `2/2`、`failure` `4/4`、`closure` `1/1`、`entry` `5/5`、`native` `1/1`、`store` `2/2`、`rx_boundary` `8/8`、`compiled` `4/4`、`contract` `3/3`、`inventory` `12/12`、`barrel` `1/1`）；仅 `test-library-rx-compiled` 中 `rx_rejections.ts:62`（`nonvoid target requires input`）实测返回空诊断 `': \n'`（`15 pass / 2 fail`），已用 `w233-stage2` 对照实跑复现完全一致，属既有基线现象而非本波引入。

## 3. 下步推进

- **Wave 235**：执行 [zx_namespace_consolidation_plan.md](../../zx_namespace_consolidation_plan.md) **Phase 2（Wave B：Store 协议方法收束进 `Request.zx` / `Adapter.zx`）** —— 更新 `packages/genz/src/analysis/store/has_method.zx` 为 `@hasDecl(Base, "zx") and @hasDecl(Base.zx, method)`，将 7 个 `zx*` 方法收束至结构体嵌套 `pub const zx = struct { ... };`，同步 3 个 `packages/test/tests/stores/loop/*` 调用点并全量回归 `test-stores` / `test-rx-store-*`。
- 完成收束计划后立即恢复 **P0 严格无标注生命周期模型 Step B Pilot 3**（基于 `ZXC_CHECK_OWNERSHIP=1` `807` 基线收紧误报 → 全仓显式 `copy(...)` 迁移 → 编译器对隐式 COW 硬报错并退役 `zx_weaken`）。
