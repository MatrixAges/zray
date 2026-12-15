> **ARCHIVED（已完成归档）**：本清单全部 196 项任务（Stage 0–4 与 100x 冷态编译架构升级）均已 `[x]` 完结，主线已切换至 [todos_self_hosted.md](../todos_self_hosted.md)。

# Carbon 全仓诊断任务清单（`todos_diagnosis.md`）

> **来源蓝图**：[carbon_diagnosis.md](../carbon_diagnosis.md)（全仓 14 包第 1–9 章）
> **衔接文档**：全部整改完成后转入 [todos_self_hosted.md](../todos_self_hosted.md) 推进终局 Zig → RX/ZX 自举迁移
> **定位说明**：本清单**只记录整体任务、前置依赖、并行关系与任务状态（`[ ]` / `[x]`）**，不记录波次编号、执行流水账或验收日志（执行档案见 [自举执行计划](../自举执行计划/README.md)）。发现任务不合理、过时或边界有误时，直接修订对应任务条目；仅在代码落地且验证通过后勾选 `[x]`，上级复选框仅在其下全部子项均为 `[x]` 时勾选。

---

## 全局依赖拓扑与阶段总览

```mermaid
flowchart TD
    S0["Stage 0: 零 ABI 破坏 P0 止血"]
    S1A["Stage 1A: 64桶分片 + genz直连/Printer + 指纹/冷热表/XML"]
    S1B["Stage 1B: TypeHashIndex + RX并查集 + ZXCM二进制缓存"]
    S1C["Stage 1C: 多符号导出 + 底座哈希/分区 + 16B AST收口"]
    S2A["Stage 2A: 24B ZxSlice(T) + Arena remap (强ABI边界)"]
    S2B["Stage 2B: 非递归T[]平铺 + CanonicalStruct合一 (强ABI边界)"]
    S2C["Stage 2C: 中端内联/SROA + loop原地写 + BCE消Error + DAG唯一性"]
    S3A["Stage 3A: Store三纪元无锁回收 + 生产级HTTP Gateway"]
    S3B["Stage 3B (可独立并行): 单趟零拷贝JSON Codec + CLI/WASM + N-API"]
    S3C["Stage 3C (完全独立并行): 管道Z3验证 + 直降Hardware/Verilog"]
    S4A["Stage 4A: 切片保护递归类型 + 零拷贝slice + warn-loop-copy"]
    S4B["Stage 4B: 内建Map/Set + Parallel Chase-Lev工作窃取"]
    S4C["Stage 4C (除std:json外可随时并行): std:http/url/path/time/crypto补齐"]
    S4D["Stage 4D (生态工具链可独立并行): cli/watch/fmt/lint/pkgs/test"]
    SH["转入 todos_self_hosted.md: 终局 Zig -> RX/ZX 自举"]

    S0 --> S1A
    S0 --> S1B
    S1A --> S1C
    S0 --> S3B
    S0 --> S3C
    S0 --> S4C
    S0 --> S4D
    S1A --> S2A
    S1B --> S2A
    S2A --> S2B
    S2B --> S2C
    S2A --> S3A
    S2B --> S4A
    S3A --> S4B
    S4A --> S4C
    S2C --> SH
    S3A --> SH
    S3B --> SH
    S3C --> SH
    S4A --> SH
    S4B --> SH
    S4C --> SH
    S4D --> SH
```

| 阶段组      | 对应诊断章节                             | 前置条件                         | 可并行轨道数 | `--owns` 主包范围                                                                                                                                         | ABI / 引导器影响                                | 状态                                                            |
| :---------- | :--------------------------------------- | :------------------------------- | :----------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------- | :-------------------------------------------------------------- |
| **Stage 0** | §1.2/1.5/2.1–2.4/4.4/5.3/6.1/7.1–7.3/8.1 | 无                               | 4 轨         | `core, std, compiler/verification, genz, cli, napi`                                                                                                       | 零 ABI 破坏                                     | `[x]`（`S0-A`..`S0-D` 全量完结）                                |
| **1A**      | §2.3 / §3.6 / §4.1 / §4.4                | Stage 0                          | 3 轨         | `backends/zig/{output*,modules,regular_calls}`, `genz/{node,printer,zx}`, `core/{ir/fingerprint,function_table,control_table}`, `dsl/xml`                 | 影响输出分片                                    | `[x]`（`S1-A1/A2/A3` 全量完结）                                 |
| **1B**      | §3.1 / §3.4 / §3.5                       | Stage 0                          | 3 轨         | `core/bytes`, `zx/analysis/{semantic,analyzer}`, `rx/analysis/{inference,constraints}`, `zx/modules`, `rx/analysis/project/mixed/reuse.zig`               | 无 ABI 破坏（`ZXCM` 缓存格式独立）              | `[x]`（`S1-B1/B2/B3` 全量完结）                                 |
| **1C**      | §2.1 / §3.6 / §4.1 / §7.2                | 1A（`S1-C2` 可独立）             | 3 轨         | `backends/zig/library*`, `core/src/{facade,integer/map,u64_map,bytes/index}`, `compiler/build/partition`, `zx/frontend`, `rx/{schema,prepare}`            | 变更生成导出协议时需两步切换引导器              | `[x]`（`S1-C1/C2/C3a/C3b/C3c` 全量完结）                        |
| **2A**      | §1.4                                     | 1A + 1B                          | 1 核心轨     | `genz/src/{analysis/**,zx/{types,auxiliary,members,value_call/locals}.zig}`, `core/src/{columns,facade_view,memory/arena}.zig`, `test`                    | 破坏切片 ABI，需刷固定引导器                    | `[x]`                                                           |
| **2B**      | §1.1 / §1.2 / §7.2                       | **2A**                           | 2 轨         | `genz/src/analysis/{state,types,expressions/read}`, `genz/src/zx/types.zig`, `std/src`, `compiler/build/partition/bridge.zig`                             | 内部与公开 ABI 演进，需刷固定引导器             | `[x]`（`S2-B1` / `S2-B2` 全量完结，已刷新固定 `stage2` 引导器） |
| **2C**      | §2.4 / §3.3 / §4.2 / §4.3                | **2B**                           | 3 轨         | `genz/src/zx/prepare.zig`, `genz/src/analysis/{iteration,bounds,simd,transform,collections,uniqueness}`, `core/src/error_effects.zig`                     | 优化内联/去 ErrorSet，影响代码生成与验证        | `[x]`                                                           |
| **3A**      | §1.3 / §5.1                              | **2A**                           | 2 轨         | `core/src/memory/arena.zig`, `genz/src/analysis/{access/store.zx,expressions/evaluate/store_read.rx,store,gateway}`, `backends/zig/{modules,library}.zig` | 运行时 `<Store>` & Gateway ABI 变更             | `[x]`（`S3-A1` / `S3-A2` 全量完结）                             |
| **3B**      | §5.2 / §5.3                              | Stage 0（可独立并行）            | 2 轨         | `genz/src/analysis/host/{json_codec,json_output,cli,wasm,node}`, `napi`                                                                                   | 宿主 Codec 升级                                 | `[x]`（`S3-B1` / `S3-B2` 全量完结）                             |
| **3C**      | §6.1 / §6.2                              | Stage 0（完全独立）              | 2 轨         | `compiler/src/verification`, `compiler/src/backends/{hardware,verilog}`                                                                                   | 独立后端与验证器，零编译器自编译风险            | `[x]`（`S3-C1` / `S3-C2` 全量完结）                             |
| **4A**      | §3.2 / §9.1(2–4)                         | **2A + 2B**                      | 2 轨         | `zx/analysis/{semantic,analyzer}`, `genz/src/{zx/types.zig,analysis/{collections,uniqueness}}`, `cli/src/cli`                                             | 新增语言类型与内置方法                          | `[x]`                                                           |
| **4B**      | §9.1(1,6)                                | **2A + 3A**                      | 2 轨         | `core`, `compiler/src/{zx,rx}`, `genz/src`                                                                                                                | 新增 `Map<K,V>`/`Set<K>` 与并发运行时           | `[x]`（`S4-B1` / `S4-B2` 全量完结）                             |
| **4C**      | §8.1 / §9.1(5)                           | Stage 0（`std:json` 需 `S4-A1`） | 3 轨         | `packages/std`                                                                                                                                            | 仅标准库包，可提前独立穿插                      | `[x]`（`S4-C1` / `S4-C2` / `S4-C3` 全量完结）                   |
| **4D**      | §7.3 / §7.4 / §7.5 / §9.3                | `D1–D3` 独立；`D4` 需 Stage 1–4  | 3–4 轨       | `cli`, `lint`, `pkgs`, `test`（`D4` 跨编译器）                                                                                                            | `D1–D3` 无自编译风险；`D4` 需全量回归与刷引导器 | `[x]`（`S4-D1`..`S4-D4` 全量完结）                              |

---

## Stage 0：零 ABI 破坏的正确性漏洞与构建守护止血（`carbon_diagnosis.md` §9.3.1）

- [x] **Stage 0 总体完成**（无前置依赖，4 轨 `--owns` 正交）
    - [x] **轨道 `S0-A`：底座数据结构与内存安全（§2.1 / §2.2 / §2.3，OWNS: `packages/core`）**
        - [x] `core/src/integer/map/remove.zx` 改用无墓碑后移删除
        - [x] `core/src/memory/arena.zig` 统一 `.@"16"` 块对齐并修复慢路径 OOM 状态更新顺序
        - [x] `core/src/memory/column_transfer.zig` + `genz/src/node/import_payloads.zig` 移除 `LengthSlot` 强转、补齐 `@alignCast` 与 `StorageOps.grow -> bool`
        - [x] `core/src/memory/rows.zig` 补齐受检算术与 `stride == 0` 保护；`core/src/columns.zig` `own()` 递归深拷贝 + `errdefer` 回滚
        - [x] 物理删除死代码 `core/src/refinement.zig`
        - [x] `core/src/memory/atomic_rows.zig` 读内存序加固为 `.acquire`
    - [x] **轨道 `S0-B`：UTF-8 构造防线与 `std` P0 止血（§1.5 / §8.1，OWNS: `packages/core/src/utf8.zig`, `packages/std`, `packages/genz/src/analysis/host`）**
        - [x] 明确 `string` 恒为合法 UTF-8、`u8[]` 承载任意二进制
        - [x] `core/src/utf8.zig` & `std/src/bytes/fast.zig` 落地 32B SIMD `isValidUtf8` + $O(1)$ `isUtf8Boundary`
        - [x] 闭合 `std/src/encoding.zig`（`sliceBytes` 边界校验）、`std/src/fs/directories.zig`（`readdirMetadata` UTF-8 校验）与 `process_stdio`/`http`/`querystring` 构造入口
        - [x] `std/src/child_process/batch.zig` 改用 `std.process.spawn` 流式读错误并修复 `.spawn_error` rodata/heap 混装释放 UB
        - [x] `std/src/url/host/root.zig` `xn--` Punycode 分支核查（保留 WHATWG ASCII 快路径与 `idna.toAscii` UTS #46 校验）
        - [x] 补齐 `genz/src/analysis/host/{cli,wasm,gateway}/` JSON 输入端 UTF-8 / `\uXXXX` 合法代理对校验，并将 `List(u8)` 解耦为 JSON 数值数组
        - [x] `std/src/url/{host/root,file/from_path,file/to_path,search_params/stringify}.zig` 统一切换至 32B SIMD `fast.isValidUtf8`；`encoding.encodeUtf8` 保留零拷贝视图与边界 `fast.isValidUtf8` 契约；修复 `std/src/crypto/blake3.zig` `restore()` 多 chunk 子树合并边界漏洞
    - [x] **轨道 `S0-C`：形式化验证 Soundness、Printer 转义与 ANF 止血（§1.2 / §4.4 / §6.1，OWNS: `packages/compiler/src/verification`, `packages/genz/src/{printer,analysis/state/conversion}`）**
        - [x] `verification/execution/program/walk_body.rx` 补齐非 `void` 落空路径不可达断言
        - [x] `verification/scalar/divide.zx` 有符号取余 `INT_MIN % -1` 核查（扩宽 `i33`/`i65` `@rem` 语义合法，保持不误报）
        - [x] `verification/root.zig` + `solver/*` 惰性化反例证据 JSON 并修复循环内栈局部缓冲覆写 `$in.reply`
        - [x] `genz/src/printer/text/identifier/*` 补齐 Zig 全 51 保留字、原语类型与任意位宽整数 `i0..u65535` 安全转义
        - [x] `genz/src/analysis/state/conversion/*` 落地复合操作数 ANF 临时绑定 + 常量折叠缺省 `zx_origin`
    - [x] **轨道 `S0-D`：并发分配器、常驻守护、原子缓存与 N-API 止血（§2.4 / §5.3 / §7.1 / §7.2 / §7.3，OWNS: `packages/genz/src/zx`, `packages/compiler/build/resident`, `packages/compiler/src/backends/zig/cache.zig`, `packages/cli`, `packages/napi`）**
        - [x] `cli/src/main.zig` 及 `genz/src/zx/*` 并发路径 `page_allocator` 统一切换至 `smp_allocator`/`workspace`
        - [x] `genz/src/zx/uniqueness/summaries.zig` `Level` `.release` 内存序与 `ahead.zig` `in_ring` 入队去重
        - [x] `compiler/build/resident/{service,watch,socket_io,state}.zig` `.lock` `flock` 单例选举锁、`SO_RCVTIMEO`/`SO_SNDTIMEO`、唤醒管道与双态超时看门狗
        - [x] `compiler/src/backends/zig/cache.zig` 升级为 256 分片子目录原子临时文件 `rename`
        - [x] `napi/src/*` 补齐 `UnsupportedNodeType` 诊断与 `smp_allocator` 切换
        - [x] `compiler/build/resident/modules.zig` 单槽 `current` 升级为 8 槽 LRU 多根缓存
        - [x] `compiler/src/backends/zig/cache.zig` + `library.zig` + `resident/state.zig` 按清单指纹隔离 `<manifest_hash>.uniqueness.memo`

---

## Stage 1：编译流水线去瓶颈（`carbon_diagnosis.md` §9.3.2）

- [x] **Stage 1 总体完成**
    - [x] **Stage 1A（并行组：3 轨并发，前置：Stage 0 `[x]`）**
        - [x] **轨道 `S1-A1`：64 桶 AST 直出类型分片、IR 静态可达图与 Gateway 回归收口（§4.1，OWNS: `packages/compiler/src/backends/zig/{output*,modules.zig,partition,gateway}`, `packages/compiler/src/rx/analysis/gateway/routes/write.zx`, `packages/genz/src/{zx/{types,modules,references}*,analysis/{types,names}}`）**
            - [x] `genz/src/analysis/names/{fields,types}.zx` 与 `genz/src/analysis/types/definitions/construct.zx` 结构布局 64-bit 指纹去重（`zx_type_<16_hex>`）
            - [x] `backends/zig/output/type_shards/` 按 `layout_hash` 高 6 位分片为 64 个固定桶 `abi_00..3f` 并由 `output.zig` 16-shard 分批释放临时 arena
            - [x] AST/IR 层直出 64 桶分片 `types/abi_00..3f.zig` 并物理删除 `type_shards/source/parse.zx` 等 5 个词法重解析模块；保留 `types.zig` 作为极薄公开重导出入口
            - [x] `backends/zig/regular_calls/` 迁移至 IR `references.Graph` 静态可达图并物理删除 9 个文本扫描模块
            - [x] 完成 `backends/zig/modules.zig` / `partition/scanning/` 余留 `"zxc_module_"` 文本扫描收口并物理删除扫描目录
            - [x] 修复 `test-gateway` / `test-application-json-gateway` 回归（`<Group>` 尾斜杠裁剪与逻辑导出名/模块名区分）
        - [x] **轨道 `S1-A2`：`genz` 节点存储直连、`DenseExprMap` 与单缓冲流式 `Printer`（§4.4，OWNS: `packages/genz/src/{node,printer,zx/{expression_map,modules}.zig}`）**
            - [x] `node/storage.zig` + `builder.zig` 落地 `Storage.append`/`appendDirect` 批预留与扁平操作数池消除微切片分配
            - [x] 重写 `zx/expression_map.zig` 为 $O(1)$ `clear` 的定长世代数组 `DenseExprMap` 并迁完全部调用点、清除哈希 `Table` 回退
            - [x] 重构 `printer/**` 为单缓冲流式输出（单 `u8[]` `chunks.zx`、`quoted.zx` 分块批量拷贝、`integer.zx` 单趟反转、`render.zig` 多批预估与分批刷新）
        - [x] **轨道 `S1-A3`：底座流式指纹、冷热分表与零拷贝 XML（§2.3 / §3.6，OWNS: `packages/core/src/{ir/fingerprint,function_table,control_table}`, `packages/compiler/src/zx/ir/canonical/refinement/assume.zx`, `packages/dsl/src/xml`）**
            - [x] 重构 `core/src/ir/fingerprint/**` 为 4 KiB 缓冲 + 显式迭代栈流式 `sha256Parts` 哈希 + `write/*.zx` 单缓冲直写，消灭 $O(D^2)$ `bytes.join`
            - [x] `core/src/function_table/storage.zig`（静态复用空描述符并跳过 `additional == 0`）与 `control_table/storage.zig`（跳过 `counts[index] == 0`），抽出共享 `core/src/external_table/` 并将 `FunctionTable`/`SignatureTable` 11 个冷原生列拆至 `external: ExternalTable` + `externals: u32?[]` 侧表（跨 `core`/`compiler`/`genz`/`cli`/`test` 收口并补齐单元测试）
            - [x] `compiler/src/zx/ir/canonical/refinement/assume.zx` 将逐元素 `.push(0)` 改为批量零填充 `bytes.repeat` + `concat`
            - [x] `dsl/src/xml/parser.zig` 无转义属性/文本段直接零拷贝借用原源码子切片（后续旧 XML 解析器已退役）

    - [x] **Stage 1B（并行组：3 轨并发，前置：Stage 0 `[x]`，与 1A 正交）**
        - [x] **轨道 `S1-B1`：`StringInterner`、`TypeHashIndex`、零拷贝 `.splice` 与 $O(F\log F)$ 对象校验（§3.1，OWNS: `packages/core/src/bytes`, `packages/compiler/src/zx/analysis/{semantic,analyzer}`, `packages/genz/src/analysis/expressions/read`）**
            - [x] 落地 `core/src/bytes/intern.zig` + `intern/table.zig` `StringInterner` 并导出 `core.bytes.{StringId, StringInterner}`；经评估 `TypeTable.field_names` 与 `ZXCM` 语义缓存均直接零拷贝借用切片且 `lex.zig` 仅产出 `{ kind, span }`，强行替换为 `u32` ID 会增加字节池拷贝与二次查表开销，故保持 `field_names: string[]` 零拷贝布局并为 `StringInterner` 补齐单测覆盖
            - [x] 为 `TypeStorage` 与 `NominalOrigins` 增设确定性开放寻址 `TypeHashIndex`（$O(T^2) \to O(1)$，严格保持 `TypeId` 单调分配序）
            - [x] 修复既有测试基线债务（`facade.zig` 零分配值返回路径、`commit.zig` `hasValidShape()` 预拒、`preflight/resources_test.zig` 与 `shape_test`/`nominal/suffix*` 对齐）
            - [x] `genz/src/analysis/expressions/read/splice_removed.zx` 与 `collections/splice/build.rx` 识别只读 `[1]` 的 `.splice` 直降零拷贝借用子切片
            - [x] `analyzer/expressions/objects/{conform,finish}.zx` 改为排序索引 + 双指针/二分扫描（$O(F \log F)$）
        - [x] **轨道 `S1-B2`：RX 路径折半并查集、轮次戳 Occurs Check 与 Watchlist（§3.5，OWNS: `packages/compiler/src/rx/analysis/{inference,project/constraints*}`）**
            - [x] `rx/analysis/inference/{nodes,types}.zig` 升级为按秩合并（`rank: u8`）+ Tarjan 路径折半并查集
            - [x] `rx/analysis/inference/unification/occurs/*` 引入跨调用 `seen_epoch` 轮次戳，删除 `memo_slot.zx`，根治 `$ctx` 链式对象 $O(2^D)$ 指数爆炸
            - [x] `rx/analysis/inference/{watchlist*,solve/step_watchlist.rx}` & `rx/analysis/project/constraints*` 落地 Per-Variable Watchlist 延迟约束唤醒队列与 `step_scratch` 复用
        - [x] **轨道 `S1-B3`：8B 对齐 `ZXCM` 二进制语义缓存与红绿早期截断（§3.4 / §3.5，OWNS: `packages/compiler/src/zx/modules`, `packages/compiler/src/rx/analysis/project/mixed/reuse.zig`）**
            - [x] `zx/modules/semantic_cache/codec.zig` 重写为 8B 对齐零拷贝二进制格式 `ZXCM`（96B `Header` + 16B `SectionEntry`）
            - [x] `zx/modules/project.zig` 将 `compiled_libraries` 公开签名哈希混入 `context_digest` 并放开带库工程的语义缓存复用
            - [x] `zx/modules/{artifact/type_builder*,project/execution/entry.zig}` 隔离模块局部 `ModuleTypeBuilder`，消除全局 `project.types` 反向扫描
            - [x] `rx/analysis/project/{history.zig,mixed/{cutoff*,relocate*,reuse}.zig}` 基于 `interface_digest` 落地红绿早期截断与线性 `local_to_global_type` 重定位

    - [x] **Stage 1C（并行组：3 轨并发，前置：`S1-C1` 需 1A `[x]`、`S1-C2` 可独立）**
        - [x] **轨道 `S1-C1`：原生多符号导出模块生成，淘汰 50 字段 `facade.rx`（§4.1）**
            - [x] Phase 1：打通 `publicEntry`/`public_exports`/`reexports` + `backends/zig/{library*,output/tree}` 对无 `export default` 聚合桶模块的多符号强类型 `pub const`/`pub fn` 平行导出
            - [x] Phase 2：撤销无调用者 `cache_facade`，将纯 `.zx` 入口（`core_facade` 与 `genz_exports` 桶）切至多符号桶直接导出并物理删除 `genz/src/zx/comptime_operation.zig`（`.rx` 工作流分发保留精简外壳待终局退出）
        - [x] **轨道 `S1-C2`：底座哈希表统一与 16 核 / Jump Consistent Hash 分区编译（§2.1 / §7.2）**
            - [x] 升级并共享 `core/src/integer/map` 与 `u64_map` 的 1B H2 控制字节 + `mix64` + 位掩码 `andBits` + `bytes.repeat` 零初始化与无墓碑后移删除
            - [x] `core/src/bytes/index/` 改为幂次容量 + `andBits` + 单次探测 `probe`（87.5% 负载扩容）
            - [x] `backends/zig/modules.zig` 线程上限放开至 `@min(count, zx.parallel.width(), 16)`；`backends/zig/partition/layout/owners.zx` 改为二级目录 Jump Consistent Hash 分区
            - [x] `build/parser.zig` 核验 Debug 档 `aarch64-macos` `-fno-llvm`（Zig `0.17.1` 自托管后端未实现 `mul_with_overflow` 且 `-Odebug` 链接 SEGV，维持 `x86_64` 门控）
        - [x] **轨道 `S1-C3a`：双轨解析器收口与逆序 `Hint[]` 遍消除（§3.6）**
            - [x] 核验 `.d.zx` 已全量走自举 `zx/modules/native/parse.rx`，物理删除 `packages/compiler/src/zx/frontend/parser.zig` 与 `packages/compiler/src/zx/modules/declarations.zig`
            - [x] 彻底消除 `expressions/prepare/{scan,step}.zx` 反向 `Hint[]` 扫描分配与 `.reverse()`，改为前向确定性 token 前瞻
        - [x] **轨道 `S1-C3b`：16B 扁平 `CompactNode` + `extra_data` 与 `SyntaxOrder` 反转遍消除（§3.6）**
            - [x] `zx/frontend/parser/**` 与 `syntax/program/**` 收敛为紧凑定长 `CompactNode` + `extra_data: u32[]`，移除 `.previous` 倒序链表、`SyntaxOrder`/`retainOrder` 反转遍及上下游 `type_order` 逆序读取
        - [x] **轨道 `S1-C3c`：RX 属性 `ParsedRxAttrs` 单次解析与 `rx/schema.zig` 整树单次批量校验（§3.6）**
            - [x] `rx/analysis/project/prepare.zig` + `rx/analysis/expression.zig` 构建 `ParsedRxAttrs` 单次解析复用表
            - [x] `rx/schema.zig` + `rx/schema/**` + `rx/facade/**` 改为整树单次批量校验（`RxValidateTree`）

---

## Stage 2：值布局与中端 IR 革命（`carbon_diagnosis.md` §9.3.3）

> 说明：本阶段变更核心值表示与函数 ABI，**`2A -> 2B -> 2C` 必须严格串行推进**，且 `2A`、`2B` 完成时均须刷新固定引导器。

- [x] **Stage 2 总体完成**
    - [x] **Stage 2A：24B 无头 `ZxSlice(T)` 与 Arena 原地延展（前置：1A + 1B 核心 `[x]`）**
        - [x] **轨道 `S2-A1`：`ZxSlice(T)` 三字长切片与 Arena 尾部零拷贝延展（§1.4）**
            - [x] 废除堆上负偏移 `ZxHeader` 与 `.storage` 包装，统一生成 24B 无头 `ZxSlice(T)`（`ptr: [*]T = @as([]T, &.{}).ptr, len: usize = 0, cap: usize = 0`；`cap == 0` 借用/共享哨兵、`len < cap` 独占快路径）并清理旧双布局兼容桥
            - [x] 升级 `zxReserveExclusive`（$1.5\times$ 增长因子、独占优先 `remap`、共享仅复制有效前缀不释放旧指针）；移除 `zxRetract`
            - [x] 增强 `core/src/memory/arena.zig` `resize` 支持 `self.last(memory)` 溢出时调用 `self.child.rawResize` 原地扩页
            - [x] 完成三阶段自编译不动点与固定引导器刷新

    - [x] **Stage 2B：非递归 `T[]` 连续平铺、Place Projection 与 `CanonicalStruct` 合一（前置：2A `[x]`）**
        - [x] **轨道 `S2-B1`：非递归 `T[]` 连续平铺、Place Projection 与结构体字段对齐（§1.1，OWNS: `packages/genz/src/analysis/{state,types,expressions/read,value/call,native_namespaces,external}`, `packages/std/src`）**
            - [x] （Phase 2A）`element_storage.zx` + `records.zx` + `row_storage.zx` + `locals/storage.zx` + `queries/build.zx` + `types/state/construct/{step,list}.zx` 对所有非 `visible`、非值环自递归的 `List(T)`（`Object`、`Tuple`、`TaggedUnion`）启用 `.inlined` 连续平铺
            - [x] （Phase 2B-1）补齐 `Kind.TaggedUnion` `.inlined` 平铺、`Operation.TaggedUnion`、`ViewType` 无 `__zx_origin_*` 裁剪及 `list.zx` `[]const views[child]` 准备
            - [x] （Phase 2A）`genz/src/analysis/{access/projection,expressions/read}/` 扩展 Place Projection：支持 `Kind.Tuple` / `TupleField` 与 `.inlined` `List(T)` 元素的 `&list.ptr[idx].field_k` 直接投影与实参直传（Zig PRO）
            - [x] `S2-B1.3` 关闭（Zig `0.17.1` `.auto` 结构体布局已自动按对齐紧缩，且 `core` `checkLayout(..., ordered = true)` 约束逻辑字段顺序，无需在 `genz` 重排字段）
        - [x] **轨道 `S2-B2`：三套平行类型合一 `CanonicalStruct` 与按值分区桥（§1.2 / §7.2，OWNS: `packages/genz/src/zx/types.zig`, `packages/genz/src/analysis/types/state`, `packages/compiler/build/partition/bridge.zig`）**
            - [x] （Phase 2A）新增 `origin_storage.zx` 传播根，对不流向 `visible`/借用/存储/显式 origin 读取的内部聚合体省略 `__zx_origin_*` 隐藏字段与封送检查
            - [x] `S2-B2.2`（Phase 1）：升级 `compiler/build/partition/bridge.zig` 废除 6 参数上限（扩至 `take0..take16` + `@call(.always_inline, ...)`）；Zig `0.17.1` `aarch64-macos` 不支持 `callconv(.auto)` `@export` 与 Mach-O `-flto=thin`，保持 `callconv(.c)` 跨平台桥接
            - [x] （Phase 2A）完成内部 ABI 三阶段不动点与引导器刷新
            - [x] （Phase 2B-1）完成 `ViewType` 无 `__zx_origin_*` 裁剪、`Kind.TaggedUnion` `.inlined`、`Operation.TaggedUnion` 及 `list.zx` `[]const views[child]` 准备
            - [x] （Phase 2B-2a）解除 `state/frozen.zx` 对 `built` 对象的 `count >= 6 && has_list` 装箱上限（保留 `!built` 与 `element_storage.zx` `!visible_row` 待与 `abi_types` 原子翻转）；补齐 `state/conversion/` `Mode.AbiView`/`Mode.ViewAbi` 转换基础设施与 `genz` 代码生成单测；在 `core/src/{columns,memory/{rows,reference_rows}}.zig` 与 `genz/src/zx/{members,auxiliary,construction/publication,value_call/locals}.zig` 补齐轻量编译期 `*const T` / 按值 `T` 双兼容
            - [x] （Phase 2B-2b + 2B-3，前置 `Phase 2B-2a` `[x]`）原子统一切换 `.d.zx` 原生签名边界、`zxc_abi.native.<mod>`、`zxc_abi.layouts.<mod>` 与 `entry/public` 门面 `Input`/`Output`/`executeIn` 为单一值优先 `CanonicalStruct`（`abi.native.<mod>.T == abi.layouts.<mod>.T`，剪除 `zx_origin`），同步解除 `element_storage.zx` `!visible_row` 与 `frozen.zx` `!built`、在 `core`/`std`/`genz/src/zx`/`compiler` 保留最小 `comptime` `stage0` 兼容并直切 `cli`/`lint`/`pkgs`/`test` 与 `backends/hardware/root.zig`，完成三阶段自编译与 Tier 2 全量回归并刷新固定 `stage2` 引导器
            - [x] （Phase 2B-3 收尾，前置 `Phase 2B-2b + 2B-3` 引导器已刷新）基于新固定 `stage0` 退役 `core`/`std`/`genz`/`compiler` 中的 `stage0` `*const` 兼容包装并确认无双布局遗留
            - [x] （Phase 2B-3 P0 红线恢复与固定引导器刷新）完成 `borrows` 别名消解、按需生成 `pub fn call`（`-32.3%`）、叶子 `original/` + 根闭包 `signatures.zig` + `part_*_abi.zig` 分片恢复（`-60.6%` 生成体积）、`Scope.read`/worker scratch 止漏、`page_allocator` 大块 arena 页级回收、`discard_local_symbols`/`unwind_tables=.none`、`facade.zig` 去全零填充、四大按值 Facade 切换 tagged enum、`statements >= 120` 选择性 `pub noinline fn` 及 `access/reference.zx` 借用解引用转换修复；全绿通过 `smoke_stage1.py`（三轮冷跑 `10.37s–10.47s` / `803–804 MB` / `12.35 MB`）、三阶段自编译不动点（`stage2 == stage3`）、5 清单逐字节等价、`test-type-validation` 与 `verify_tier1.py`，并刷新固定 `stage2` 引导器
            - [x] （Phase 2B-3 延伸 / Phase B2–C）零 `.zx`/`.rx`->Zig 旁路前提下，将冷态 `main.json` `ru_maxrss` 稳定压降至 **`507–515 MB`**（较 `803 MB -> 651 MB` 累降 **`-290+ MB`**，`<= 550 MB` 且清零 `06_types_done` `+100 MB` 瞬时峰值）、`wall` 压至 **`8.45–8.47s`** / `emit 4.46–4.50s` / `infer 3.08–3.10s` / `bin 12.39 MB`（热增量 **`46 ms` / `29.3 MB` RSS**），完成三阶段不动点与 `stage2` 引导器刷新并解锁 `Stage 2C`；原 `Settle -> Demand` 全局固定点剩余耗时（`~3.22s`）不再用 Zig 旁路微调，交由紧随其后的 `S2-C3` 单趟 DAG 摘要从算法层根治（详见 [100x 诊断报告](../perf_rss_100x_diagnosis.md)）

    - [x] **Stage 2C（并行组：3 轨并发，前置：2B `[x]` 且引导器已刷新）**
        - [x] **轨道 `S2-C1`：三趟线性中端 Place/CFG IR 优化（§4.2，OWNS: `packages/genz/src/zx/prepare.zig`, `packages/genz/src/analysis/iteration`, `packages/genz/src/node/builder.zig`）**
            - [x] Pass 1：全程序 DAG 迭代三色后序（`inline/order.zx`）自底向上内联（单点调用或 `expr_count <= inline_budget`）+ Tuple/Object SROA（`inline/sroa/{slot,scan_use,check,apply}.zx`）+ 立即字面量投影折叠（`inline/expression/{pure_leaf,fold}.zx`）
            - [x] Pass 2：`analysis/{scope/reuse,iteration}` 识别 `loop.next` 独占状态线性覆盖链（含捕获闭包外层传递与 `verify_in_place.zx` 闭链校验），改为顶层状态原地字段赋值并消除 `var updated_` 与回写赋值
            - [x] Pass 3：`ast/**` 与 `analysis/{aggregate,scope/bindings,statements/emit}` 折叠空 `block`、跳过控制块/作用域未用纯 `Reference` 绑定并做不可变恒等局部别名消解（`alias_candidate.zx` / `skip_binding.zx` / `skip_evaluate.zx`）
        - [x] **轨道 `S2-C2`：错误集精确推导、支配区间 BCE 与 SIMD / 集合原地算子（§3.3 / §4.3，OWNS: `packages/core/src/error_effects.zig`, `packages/compiler/src/zx/analysis/analyzer/expressions/capture.zx`, `packages/genz/src/analysis/{bounds,simd,transform,collections}`）**
            - [x] `core/src/error_effects/` 移除 `<Store>`/`<Parallel>` 无条件 `unknown = true` 毒化，落地基于 `ErrorInternBitset` 的精确有限错误集格推导
            - [x] 新增 `genz/src/analysis/bounds/prove.zx` 支配区间与归纳变量 BCE：已证访问去检查、未证访问单次 `@branchHint(.cold)` + 去二次检查，全安全函数剥离 `ErrorSet!` 返回类型解锁 LLVM 自动向量化
            - [x] `genz/src/analysis/simd/` 支持整数（`u8..u64`/`i32`/`i64`）与浮点算术向量、`@splat` 外层不可变标量与纯归约 `.reduce`（ZX 语法无中缀位运算符，`std:integer` 走原生调用）；打通独占 `.filter` 原地紧缩、同尺寸 `.map`（标量 + SIMD）原地覆写与独占 `.splice` 原地平移（保留 `cap >= total && cap != 0` 与 `allocator.dupe` 删段备份）
        - [x] **轨道 `S2-C3`：Tarjan SCC 分层批量求解、细粒度字段区间追踪与 $O(1)$ 前缀和（§2.4，OWNS: `packages/genz/src/analysis/uniqueness`, `packages/genz/src/zx/uniqueness`）**
            - [x] 在纯 `.rx`/`.zx` 中落地 Tarjan SCC + 双向 DAG 分层（`topology/{tarjan,depths,bucket_sort,layers}.zx`）与逐层 `VisitBatch` 并行批量驱动（`work/round/{take_layer,feedback_batch,add_dirty,plan_chunk}.zx`、`program/driver/visit_batch.rx`、`ahead.zig` `Pool.runBatch` 与 `visits.batch`），配合 `init_deps.zx`/`visit.zx`/`contributions.zx`/`outputs.zx`/`merge.zx`/`classify.zx` 热循环去 COW 与缓存短路，零旁路压降冷跑 `05c_uniqueness_done`（`3,223–3,351 ms -> 2,128 ms`，整包冷墙钟 `8.45–8.47s -> 7.33s`）；跨调用永久函数摘要 `Summary(f)` 入 `ZXCM` 留待热缓存二期
            - [x] `uniqueness/sites/` 已完整实现按扁平化槽位区间 `[lo, hi)` 的多级字段分离所有权追踪（严格通用化原 1 层 `PlaceKey` 设想），并已在 `packages/compiler/tests/ownership/consumption_test.zig` 补齐兄弟结构体列表字段独立追踪回归单测
            - [x] `uniqueness/order/store_interference.zx` 已改为按 Store 槽构造 `write_prefix` 前缀和表（`write_prefix.zx`），实现 $O(1)$ 区间减法判定借用干扰

---

## Stage 3：生产级多目标宿主、`<Store>` 三纪元回收、验证与硬件后端（`carbon_diagnosis.md` §9.3.4）

- [x] **Stage 3 总体完成**
    - [x] **Stage 3A（并行组：2 轨并发，前置：2A `ZxSlice` `[x]`）**
        - [x] **轨道 `S3-A1`：`<Store>` 三纪元无锁快照与双缓冲 $O(\text{Live})$ 压缩（§1.3，OWNS: `packages/core/src/memory/arena.zig`, `packages/genz/src/analysis/{access/store.zx,expressions/evaluate/store_read.rx,store,gateway/{adapter,host}}`, `packages/compiler/src/backends/zig/{modules,library}.zig`）**
            - [x] `zx.Arena` 增加区间包围盒 `{ min_addr, max_addr }`（含 `rewind`/`reset` 边界重算 `recomputeBounds`）实现 $O(1)$ `contains` 快速拒绝；请求退出时无条件释放请求期 `arena`（取消 `release_disabled` 长留），`gateway` 与请求复用 `commit` 同步最新已提交槽位指针
            - [x] 静态生成 `ReaderSlot`（`MAX_READER_SLOTS = 128`）、Commit 期增量 `promote`（含菱形共享 `PtrForwardMap`、`updateClaimSlot` 重键）与 3 纪元无锁原子发布/读取 + 双缓冲 `evacuate` 疏散压缩，以及跨模块调用 `zxReadStoreSlot` 实时槽位转发
            - [x] 移除 `backends/zig/modules.zig` `storesOwnValues` 回收禁用门控（改为 `independent = true`），通过 `test-rx-store-runtime`（含 `test-rx-memory-state` / `test-rx-store-io` / `stores/loop/*`）、`test-rx-state-app` 与 `test-gateway` 并发读写与结构共享回归测试
        - [x] **轨道 `S3-A2`：生产级并发 HTTP Gateway 服务端（§5.1，OWNS: `packages/genz/src/analysis/gateway`）**
            - [x] `gateway/host/` 接入 `std.Io` 有界并发池（`Semaphore`）、`accept` 瞬态错误自愈、四段硬超时（防 Slowloris）、Keep-Alive 复用与 `LimitedAllocator` 单请求 OOM 隔离（返回静态 503/413 不断服）
            - [x] `http/read_content.zx` 落地 `8 KiB` 起步 $1.5\times$ 渐进 `remap` 防 `Content-Length` 内存放大；`response/encoded.zx` 按编译期浮点可达性对非浮点响应直走 `req.respondStreaming` 零 `gpa` 中转直写（含浮点响应走受限缓冲保尾端溢出原子 500；经核查 Zig `0.17.1` `Head.parse` 不拒绝畸形头，保留 `validHead` 以守 RFC 9112 安全）
            - [x] `gateway/routing/` 按 Method + 静态 Radix Trie 生成路由匹配（保留 `?query` 查询串、$O(\text{path\_len})$ 0 分配）

    - [x] **Stage 3B（并行组：2 轨并发，前置：Stage 0 `[x]`）**
        - [x] **轨道 `S3-B1`：静态特化单趟零拷贝 JSON Codec 与 CLI/WASM 加固（§5.2 / §1.5 余项）**
            - [x] 新增 `json_codec/encode` 编译期按 `TypeId` 生成融合单趟 `encodeJson_<T>`（合并静态键名、内联 `isFinite`、SIMD 转义、`List(u8)` 按 JSON 数值数组输出，退役 `json_output/`）
            - [x] 新增 `json_codec/decode` 编译期按 `TypeId` 生成单趟零拷贝 `decodeJson_<T>`（无转义借用切片、未知字段跳过、合法 UTF-8/代理对校验、`List(u8)` 数值数组解码）
            - [x] `cli/input/` 支持 `"-"` 或无参数且非空 `stdin` 流式读取突破 `ARG_MAX`；`target.zx` 前缀匹配 `wasm32`/`wasm64`；维持 `-rdynamic` 保留 `zxc_alloc`
            - [x] `wasm/allocation_begin.zx` 删除 `std.heap.BrkAllocator.big_frees` 私有反射与 `allocation_limits.zx`，配合 `wasm/allocation_check.zx` `max_allocation_bytes` 软上限校验
        - [x] **轨道 `S3-B2`：Node N-API `tagged_union` 与零拷贝高性能桥（§5.3）**
            - [x] `napi/src/{declarations,read,write}.zig` 与 `node/napi/codec/` 补齐 `tagged_union` `.d.ts` 与 `{ tag, value }` 双向编解码
            - [x] `node/{context,runner}/` 与 `napi/src/{api,read,write,value}.zig` 落地 `AddonContext.sync_arena`、`std.heap.c_allocator`、同步 `Uint8Array` 零拷贝借用、`napi_define_properties` 批量定义、32 位直通与 256B 栈短串快路径
            - [x] 补齐预缓存属性/标签 `napi_ref`、预创建异步资源名、单块嵌入 `AsyncJob`、异步 `ArrayBuffer` pin、原生 `napi_deferred` Promise 与全路径静态特化编解码

    - [x] **Stage 3C（并行组：2 轨并发，前置：Stage 0 `[x]`）**
        - [x] **轨道 `S3-C1`：单进程增量管道 `z3 -in` 与模块化 Hoare 契约验证（§6.1）**
            - [x] `verification/solver/` 改为单进程双向管道常驻 `z3 -in -smt2` + `(reset)`/`(push 1)`/`(pop 1)` + `:memory_max_size 2048` + Blake3 AST 256 槽缓存
            - [x] 补齐 `solver/` 每查询独立 `:timeout 10000` 与 `(get-value ...)` 增量按需提取
            - [x] `verification/execution/call/` 落地模块化 Hoare 调用契约推理（前置义务 + 新鲜 Skolem 返回 + `assume ensures`）
            - [x] 补齐 `Scope`、`Optional(T)`/`TaggedUnion` 与 `Iteration`（16 步有界 BMC）SMT 编码
        - [x] **轨道 `S3-C2`：Hash-Consed 硬件图直降与工业级 Verilog RTL（§6.2）**
            - [x] 重构 `backends/hardware/` 为直接 `zx.ir -> HardwareGraphBuilder`（`WideInt`、常量折叠、代数化简、Hash-Consed CSE），物理删除 51 个 SMT 文本重解析文件并断开 `verification/root.zig`
            - [x] `backends/verilog/` 除零安全除数钳位、有符号宽位取余显式切片、故障时钟门控、可选模块命名空间化
            - [x] 支持可配置 2 寄存器 AXI4-Stream Skid Buffer 与 64 位整数 radix-4 除法多拍 FSM

---

## Stage 4：高杠杆新语言原语、标准库补齐与生态工具链收口（`carbon_diagnosis.md` §9.3.5）

- [x] **Stage 4 总体完成**
    - [x] **Stage 4A（并行组：2 轨并发，前置：2A `ZxSlice` `[x]` + 2B `CanonicalStruct` `[x]`）**
        - [x] **轨道 `S4-A1`：受切片保护的名义递归数据类型（§3.2 / §9.1 特性 2，OWNS: `packages/compiler/src/zx/analysis/semantic`, `packages/genz/src/analysis/`）**
            - [x] `semantic/resolving/`（`open_declaration.zx`/`shell_reserve.zx`/`shell_commit.zx`/`recursive_decl.zx`/`value_cycles.zx` 等）落地两阶段名义类型预注册（壳预留 `TypeId` → 字段拼接补全），将 `validation/children.zx` `Object`/`TaggedUnion` 子引用边界放宽为 `child < table.kinds.length && child_kind != Kind.ErrorSet`（保持 `Tuple` 严序）
            - [x] 新增 `semantic/types/validation/value_cycles.zx` 沿值内联边运行迭代三色值周期检查（拦截无限大小直环报 `"recursive type has infinite size"`，放行经 `List(T)` 截断的 `JsonValue`/`Tree`/`NodeA↔NodeB` 并禁止无名义自环别名）；打通 `extracting/`、`merging/`、`normalizing/`、`querying/`、`closure.zx` 与 `genz/src/analysis/` 全部布局/状态/名称/借用/所有权分析及 `s4a1_recursive_types_test.zig` + `test-recursive-types` 端到端源码/库执行验证
        - [x] **轨道 `S4-A2`：零拷贝 `slice`、循环字符串拼接融合与 `--warn-loop-copy`（§9.1 特性 3–4，OWNS: `packages/compiler/src/zx/analysis/analyzer`, `packages/genz/src/analysis/{collections,uniqueness}`, `packages/cli/src/cli/lint`）**
            - [x] 落地 `array.slice(start, end)` 与带 2 指令 `isCharBoundary` 校验的 `string.slice(startByte, endByte)`（含唯一性 `view borrows arr` 别名边与安全 COW 触发）
            - [x] `genz` 识别循环内独占状态字符串追加 `` s.acc = `${s.acc}${piece}` `` 自动升级为 `ZxSlice(u8)` 尾部 `zxReserveExclusive` 原地扩容（$O(N^2) \to O(N)$）
            - [x] 新增 `zxc check --warn-loop-copy` / `zxc lint` 诊断，报告循环内退化为深拷贝的集合更新与借用冲突证据链

    - [x] **Stage 4B（并行组：2 轨并发，前置：2A `ZxSlice` `[x]` + 3A `<Store>` 无锁读 `[x]`）**
        - [x] **轨道 `S4-B1`：语言内建不可变 `Map<K, V>` 与 `Set<K>`（§9.1 特性 1，OWNS: `packages/core`, `packages/compiler/src/zx`, `packages/genz/src`）**
            - [x] 前端/类型系统内建 `Map<K, V>`、`Set<K>` 类型构造器与确定性可哈希键静检，落地纯值消费式 API（`Map.empty()`/`#{}`, `get`, `has`, `size`, `set`, `delete`）
            - [x] `genz` 编译为平铺 `ZxMap(K, V)`（`cap == 0` 共享位 + 1B H2 控制字节 + 确定性插入序数组）并接入唯一性分析实现独占原地更新 / 共享 COW
        - [x] **轨道 `S4-B2`：`<Parallel>` 并发 I/O、无锁只读 `<Store>` 放行与 Chase-Lev 工作窃取池（§9.1 特性 6，OWNS: `packages/core/src/parallel.zig`, `packages/compiler/src/rx/analysis`, `packages/compiler/src/zx/{frontend.zig,ir}`, `packages/genz/src/analysis/{parallel,statements/emit}`）**
            - [x] `rx/analysis/`、`zx/ir/` 与 `genz/src/analysis/` 允许 `<Parallel>` 分支调用 `external.concurrent == true` 纯值 I/O 及只读 `$store.*` 快照（透传 `io` 与只读 Store 上下文并严格禁止 `<Parallel>` 内含 `setter={[$store.*]}`）
            - [x] 将 `packages/core/src/parallel.zig` 全局互斥队列升级为每线程私有无锁 Chase-Lev 环形双端工作窃取队列（本地 LIFO、窃取 FIFO）与边界溢出回退

    - [x] **Stage 4C（并行组：`packages/std` 升级与纯值新模块，除 `std:json` 依赖 `S4-A1` 外其余随时可并行）**
        - [x] **轨道 `S4-C1`：`std:http` & `std:child_process` 生产级升级（§8.1，OWNS: `packages/std/src/{http,child_process}`, `packages/std/interfaces/{http,child_process}.d.zx`）**
            - [x] `std:http/transport.zig` 落地 `std.Once` 进程级只读 `RootCaBundle` 缓存 + 64 槽空闲 `ConnectionPool`（默认 `keep_alive = true`，60s 淘汰）
            - [x] `http.d.zx` 补齐 `TlsDisabled`/`Timeout`/`TooManyRedirects` 与 `timeout_ms`/`max_redirects`（跨域重定向自动剥离 `Authorization`/`Cookie`）；响应头改为 8 KiB 栈起步按需扩容
            - [x] `std:child_process/{root,batch}.zig` 补齐 `timeout_ms`（`SIGTERM -> 200ms -> SIGKILL`）并确认 `batch.zig` 零内部私建 `page_allocator` GPA
        - [x] **轨道 `S4-C2`：`std:url`、`std:querystring`、`std:path`、`std:zlib`、`std:crypto` 零碎片升级（§8.1，OWNS: `packages/std/src/{url,querystring,path,zlib,crypto}`）**
            - [x] `std:url` 改为栈上 512B 构造 + 1 次 `allocator.dupe` 单缓冲 `Url` 布局、`url.canParse` `NoopSink` 0 分配校验、`search_params/sort.zig` 0 分配 UTF-16 码元序比较、`querystring/percent.decode` 零拷贝快路径
            - [x] `std:path/resolve.zig` 改为 `[64][]const u8` 栈段数组 + 单次 `alloc` 拼装；`std:zlib`/`zstd` 接入在线 `ChecksumWriter` 与小帧按实际窗口分配；`std:crypto/blake3.zig` 改为动态 `stack_depth * 32` 切片并补单趟 `blake3()`
        - [x] **轨道 `S4-C3`：标准库核心纯值新模块补齐（§9.1 特性 5，OWNS: `packages/std`）**
            - [x] 新增 `std:time`（`monotonicNs`, `nowUnixNs(io): i64`, `sleepMs`）、`std:crypto` CSPRNG（`randomBytes`, `randomUuidV4`）、`std:string` 零拷贝检索切片族（`trim`/`startsWith`/`endsWith`/`indexOf`/`split`/`lines`）、`std:math` 浮点函数族与 `std:fs`（`readRange`, `chmod`, `mkdtemp`, `readdirMetadataBytes`）
            - [x] （前置：`S4-A1` 递归类型 `[x]`）新增 `std:json`（递归 `JsonValue` + RFC 8259 零拷贝 `parse` / `tryParse` / `stringify` / `stringifyPretty`）

    - [x] **Stage 4D（并行组：`D1 / D2 / D3` 完全独立随时可并行；`D4` 为 Stage 1–4 终验收口）**
        - [x] **轨道 `S4-D1`：CLI 增量构建、`--watch` 事件驱动与 `fmt`/`lint` 单次解析并发化（§7.3 / §7.4，OWNS: `packages/cli`, `packages/lint`, `packages/compiler/src/{root.zig,zx/frontend/{module_result.zig,syntax/program/order}}`）**
            - [x] `cli/build/native.zig`（`fingerprintModules` 流式 Blake3 指纹，删 `json(bundle.modules)`）、大工程分区 `.o` 缓存与 `cli/build/lru.zig` `.zxc/build/lru_manifest.bin` 16 项 LRU 清理
            - [x] `cli/watch/driver/storage.zig` 持久化 `SemanticCache`/`GenerationCache` 并经 `cli/watch/events.zig` 改用 `kqueue`/`inotify` + 30ms 去抖定向失效；`cli/rx/load.zig` `check-rx` 顶层共享单次 `WorkspaceSnapshot`
            - [x] `compiler`（`checkAndFormatSource` + `order/document*.rx` + `remap_spacing`）、`cli/lint/source`、`lint/src/layout/`（$O(T)$ `partners` 与 `flat_width_suffix`）合并为单次解析 + 格式化校验，`cli/lint/batch.zig` 启用多路径/目录递归并发批处理
        - [x] **轨道 `S4-D2`：`pkgs` 菱形依赖合一与图校验线性化（§7.5，OWNS: `packages/pkgs`, `packages/cli/src/package`）**
            - [x] `pkgs` 落地同主版本 `ActiveTrack` 区间求交合一（含多版本冲突回溯）、`pkgs/src/graph/{walk,walk_flat}.zx` 消除 `.splice` 线性化、`archive/extract` 小写路径哈希碰撞检测 + `.verified_sha256` 只读指纹印记缓存与 `package_store.archive` 导出对齐
        - [x] **轨道 `S4-D3`：`packages/test` 测试二进制合流与单进程 Node 批量运行器（§7.5，OWNS: `packages/test`）**
            - [x] `packages/test/build.zig` 与 `build/consolidate.zig` 按子系统自动合流测试入口二进制（~767 -> ~19 个可执行体、保留 309 个 `b.step`）、`build/runtime.zig` 经 `scripts/batch_compile_suites.mjs` 合并为 6 组批量 `zxc` 编译，并以 `.ok` 印记 + `build/source_inputs.zig` 消除全部 `has_side_effects = true`
            - [x] 新增 `packages/test/scripts/batch_node_runner.mjs` 在单 Node 进程内支持 `--check`、`vm.compileFunction` `--syntax-check` 与 `node:worker_threads` `--suites`（JS/WASM/N-API/SIMD 批量并发）
        - [x] **轨道 `S4-D4`：终局反哺简化自举源码并刷清全量基线（§9.3.5，前置：Stage 1–4 全部核心原语 `[x]`）**
            - [x] 用新落地的 `Map<K, V>` / `Set<K>`、平铺 `T[]`、零拷贝 `slice` 与 `std:*` 纯值模块替换编译器自举源码中的手搓平行切片数组与冗余辅助模块
            - [x] 执行清缓存三阶段自编译（`stage1 == stage2 == stage3`）、全量回归套件与冷基准，刷新固定引导器；并在下方 `100x 冷态编译 RSS 与墙钟架构升级` 与本清单全部 `[x]` 后切换主线至 [todos_self_hosted.md](../todos_self_hosted.md)

---

## 端到端 `100x` 冷态编译 RSS 与墙钟架构升级（`zray -> bin`，来源：[perf_rss_100x_diagnosis.md](../perf_rss_100x_diagnosis.md)，切换至 [todos_self_hosted.md](../todos_self_hosted.md) 前置门禁）

- [x] **端到端 `zray -> bin` 全冷 `100x` 架构升级总体完成（空 `out` 与空 `.zig-cache` / `--no-cache` 全冷实测，耗时与峰值 RSS 均以生成最终二进制 `bin` 的端到端全冷构建为准，同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`，严禁用热缓存替代或放宽 `1200 MB / 12s / 13 MB` 默认红线）**
    - [x] **`Phase A2`：`execution_genz_facade` 巨型按值 Union 拆分与副本消解（OWNS: `packages/genz/src/analysis/facade`, `packages/genz/src/zx/`）**
        - [x] 先行 1–2 个轻量变体试点并全仓拆离 `execution_model.zx` 中 4 个巨型按值变体（`LowerLoop` / `LowerParallel` / `ExecuteTransform` / `ExecuteStatementTraversal`），彻底消除 `zcu.o` `819 KB` 全零 `__const` 模板与 `236 KB` 栈帧拷贝
    - [x] **`Phase B2`：端到端 `.zig -> bin` + 流式 `O(1)` 模块工作集、并发推断与重复产物清零（OWNS: `packages/compiler/build`, `packages/compiler/src/{rx,backends/zig}`, `packages/cli/src/cli/build`）**
        - [x] 拆解 `compile exe zxc-bootstrap` 的 `3.0 GB / ~60s` 单体瓶颈（将 `execution` 分区移出 `zxc-bootstrap` 单体、将 `collections`/`growth` 并入分区 `main`（保持 `main`/`execution` 4 清单并行以守 `5.56s / 236 MB`，实测合并反致 `12.84s / 625 MB`），并用 `abi_00` 根隔离 + `types_ref/b_*.zig` 淘汰 `types_all.zig` 将根 `types.zig` 压缩 `94–96%`，全冷 `bin/zxc-bootstrap` 降至 `54.65s / 952.1 MiB`）
        - [x] 诊断并大幅削减用户程序 `zxc build` 端到端冷 `zray -> bin` 耗时与峰值 RSS（修复解包内存泄漏、`tar --zstd` + 编译期 `.tar.zst` 工具链、ARM64 `.sha2`、`-fstrip -fno-unwind-tables`，冷构建从 `7.71s / 1.05 GB` 降至 `4.15–4.31s / 312.6 MiB`）
        - [x] 完成 `03_infer` 并发化、`03d` `base_index`、双构图消重与一次性前端/压缩/打印/分析 Arena 按阶段按页释放，将 `main.json` 冷态 `zray -> .zig` 从 `14.98s / 1,010 MB` 压至 `5.56s / 236 MB`（热态 `51 ms / 42.8 MB`）
    - [x] **`Phase C1 + C2`：内容寻址模块级二进制缓存与端到端 `zray -> bin` 冷/热 Honest Floor 量化证明（OWNS: `packages/compiler/src/{library,zx/modules,backends/zig}`, `packages/cli/src/cli/rx/execution/backend`, `docs/perf_rss_100x_diagnosis.md`）**
        - [x] 落地内容寻址 `ZXCM` 语义缓存与 `.zxc/build/<digest>/artifact.bin` 二进制产物缓存（`zxc build` 热无改 `18.1–39.1 ms / 13.8 MiB`、LRU 命中 `40.6 ms / 14.3 MiB`；`bootstrap-stage` 热无改 `0.41s / 44.2 MiB`），并在 [perf_rss_100x_diagnosis.md](../perf_rss_100x_diagnosis.md) 输出严格隔离的冷全量 vs 单行编辑 vs 热无改 Honest Floor 账本与物理下限分解
