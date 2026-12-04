# Carbon 全仓诊断可执行任务清单（`todos_diagnosis.md`）

> **来源蓝图**：[carbon_diagnosis.md](carbon_diagnosis.md)（全仓 14 包第 1–9 章）
> **当前基线**：基于 `master@b2345ea3f` 完成 **Stage 0 全量**、`S1-A1`、`S3-B1`、`S3-C2` 与 `S3-B2` 同步零拷贝/`tagged_union` 主体整改并准备收口提交
> **衔接文档**：全部整改完成后转入 [todos_self_hosted.md](todos_self_hosted.md) 推进终局 Zig → RX/ZX 自举迁移

---

## 执行与动态修订协议（必读）

1. **先审后改原则（强制）**：
    - 每次认领任意任务前，先核对当前源码实况、语言宪法（`AGENTS.md` / `IR契约.md`）与外部标准（如 WHATWG WPT、Zig 0.17.1 行为）。
    - 一旦发现清单中某条诊断、拆分粒度、依赖顺序或技术方案**不合理、已过时或与实测冲突**，**必须先修改本文件**（写明修订原因、调整后的方案或标注 `[x] (已核实调整：...)` 并在文末「Todo 修订记录」登记），然后再按修订后的 Todo 实施。
    - **严禁绕过本清单私自改道，也严禁明知方案不合理还硬做。**
2. **勾选规范**：
    - 仅在代码落地、对应验证通过且准备提交/已提交时将对应子项从 `- [ ]` 改为 `- [x]`（建议附 commit SHA 或实测摘要）。
    - 上级复选框仅在其下全部子项均为 `[x]` 时才能勾选为 `[x]`。
3. **单波并发与时间盒纪律（对齐 `AGENTS.md` §4）**：
    - 每波仅从**前置条件全部 `[x]`** 的轨道中选取 **2–4 条 `--owns` 互不重叠的正交轨道**并发派发 Codex worker（严禁把 6–8 条全栈轨道一次性塞进同一个未提交工作树）。
    - 严格遵循“**先实现并提交，再单开性能调优波**”，单波目标 45–60 分钟、硬上限 90 分钟或 2 次上下文压缩。

---

## 全局依赖拓扑与并行调度总览

```mermaid
flowchart TD
    S0["Stage 0: 零 ABI 破坏 P0 止血 (8554b4e8d 主体已完成)"]
    W1a["Stage 1 - W1a: 64桶分片 + genz直连/Printer + 指纹/冷热表/XML"]
    W1b["Stage 1 - W1b: TypeHashIndex + RX并查集 + ZXCM二进制缓存"]
    W1c["Stage 1 - W1c: 多符号导出 + 底座哈希/分区 + 16B AST收口"]
    W2a["Stage 2 - W2a: 24B ZxSlice(T) + Arena remap (强ABI边界: Tier 2 刷引导器)"]
    W2b["Stage 2 - W2b: 非递归T[]平铺 + 字段重排 + CanonicalStruct合一 (Tier 2 刷引导器)"]
    W2c["Stage 2 - W2c: 中端内联/SROA + loop原地写 + BCE消Error + DAG唯一性"]
    W3a["Stage 3 - W3a: Store三纪元无锁回收 + 生产级HTTP Gateway"]
    W3b["Stage 3 - W3b (可独立并行): 单趟零拷贝JSON Codec + CLI/WASM + N-API"]
    W3c["Stage 3 - W3c (完全独立并行): 管道Z3验证 + 直降Hardware/Verilog"]
    W4a["Stage 4 - W4a: 切片保护递归类型 + 零拷贝slice + warn-loop-copy"]
    W4b["Stage 4 - W4b: 内建Map/Set + Parallel Chase-Lev工作窃取"]
    W4c["Stage 4 - W4c (除std:json外可随时并行): std:http/url/path/time/crypto补齐"]
    W4d["Stage 4 - W4d (生态工具链可独立并行): cli/watch/fmt/lint/pkgs/translib/test"]
    SH["转入 todos_self_hosted.md: 终局 Zig -> RX/ZX 自举"]

    S0 --> W1a
    S0 --> W1b
    W1a --> W1c
    S0 --> W3b
    S0 --> W3c
    S0 --> W4c
    S0 --> W4d
    W1a --> W2a
    W1b --> W2a
    W2a --> W2b
    W2b --> W2c
    W2a --> W3a
    W2b --> W4a
    W3a --> W4b
    W4a --> W4c
    W2c --> SH
    W3a --> SH
    W3b --> SH
    W3c --> SH
    W4a --> SH
    W4b --> SH
    W4c --> SH
    W4d --> SH
```

| 波次    | 对应诊断章节                             | 前置条件                        | 可并行轨道数       | `--owns` 主包范围                                                                                                                              | ABI / 引导器影响                                           | 推荐验收        | 当前状态                                           |
| :------ | :--------------------------------------- | :------------------------------ | :----------------- | :--------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------- | :-------------- | :------------------------------------------------- |
| **W0**  | §1.2/1.5/2.1–2.4/4.4/5.3/6.1/7.1–7.3/8.1 | 无                              | 4 轨               | `core, std, compiler/verification, genz, cli, napi`                                                                                            | 零 ABI 破坏                                                | Tier 2          | `[x]`（`S0-A`..`S0-D` 全量完结）                   |
| **W1a** | §2.3 / §3.6 / §4.1 / §4.4                | W0 核心                         | 3 轨               | `backends/zig/{output*,modules,regular_calls}`, `genz/{node,printer,zx}`, `core/{ir/fingerprint,function_table,control_table}`, `dsl/xml`      | 影响输出分片；仅改自生成目录则 Tier 2（改 ABI 时刷引导器） | Tier 1 / Tier 2 | `[ ]`（`S1-A1` `[x]`；`S1-A2/A3` 延后跨包门面波）  |
| **W1b** | §3.1 / §3.4 / §3.5                       | W0 核心                         | 3 轨               | `core/bytes`, `zx/analysis/{semantic,analyzer}`, `rx/analysis/{inference,constraints}`, `zx/modules`, `rx/analysis/project/mixed/reuse.zig`    | 无 ABI 破坏（`ZXCM` 缓存格式独立）                         | Tier 1          | `[ ]`（可与 W1a 并行或接续）                       |
| **W1c** | §2.1 / §3.6 / §4.1 / §7.2                | W1a（`S1-C2` 可独立）           | 3 轨               | `backends/zig/library*`, `core/src/{facade,integer/map,u64_map,bytes/index}`, `compiler/build/partition`, `zx/frontend`, `rx/{schema,prepare}` | 变更生成导出协议时需两步切换引导器                         | Tier 2          | `[ ]`（`S1-C2` `[x]`）                             |
| **W2a** | §1.4                                     | W1a + W1b                       | 1 轨（强串行核心） | `genz/src/analysis/{collections,growth}`, `genz/src/zx/types.zig`, `core/src/memory/arena.zig`                                                 | **破坏切片 ABI**，必跑 `stage2 == stage3` 刷引导器         | **Tier 2**      | `[ ]`                                              |
| **W2b** | §1.1 / §1.2 / §7.2                       | **W2a**                         | 2 轨               | `genz/src/analysis/{state,types,expressions/read}`, `genz/src/zx/types.zig`, `std/src`, `compiler/build/partition/bridge.zig`                  | **破坏结构体/桥 ABI**，必跑 `stage2 == stage3` 刷引导器    | **Tier 2**      | `[ ]`                                              |
| **W2c** | §2.4 / §3.3 / §4.2 / §4.3                | **W2b**                         | 3 轨               | `genz/src/zx/prepare.zig`, `genz/src/analysis/{iteration,bounds,simd,transform,collections,uniqueness}`, `core/src/error_effects.zig`          | 优化内联/去 ErrorSet，影响代码生成与验证                   | Tier 2          | `[ ]`                                              |
| **W3a** | §1.3 / §5.1                              | **W2a**                         | 2 轨               | `core/src/memory/arena.zig`, `genz/src/zx/state`, `genz/src/analysis/state`, `backends/zig/modules.zig`, `genz/src/analysis/gateway`           | 运行时 `<Store>` & Gateway ABI 变更                        | Tier 2          | `[ ]`                                              |
| **W3b** | §5.2 / §5.3                              | W0（可独立并行）                | 2 轨               | `genz/src/analysis/host/{json_codec,json_output,cli,wasm,node}`, `napi`                                                                        | 宿主 Codec 升级（若在 W2a 后做直接用 `ZxSlice`）           | Tier 1/2        | `[ ]`（`S3-B1` `[x]`；`S3-B2` 余异步/Promise 项）  |
| **W3c** | §6.1 / §6.2                              | W0（完全独立）                  | 2 轨               | `compiler/src/verification`, `compiler/src/backends/{hardware,verilog}`                                                                        | 独立后端与验证器，零编译器自编译风险                       | Tier 1          | `[ ]`（`S3-C2` `[x]`；`S3-C1` 主体 `[x]` 余 1 项） |
| **W4a** | §3.2 / §9.1(2–4)                         | **W2a + W2b**                   | 2 轨               | `zx/analysis/{semantic,analyzer}`, `genz/src/{zx/types.zig,analysis/{collections,uniqueness}}`, `cli/src/cli`                                  | 新增语言类型与内置方法                                     | Tier 2          | `[ ]`                                              |
| **W4b** | §9.1(1,6)                                | **W2a + W3a**                   | 2 轨               | `core`, `compiler/src/{zx,rx}`, `genz/src`                                                                                                     | 新增 `Map<K,V>`/`Set<K>` 与并发运行时                      | Tier 2          | `[ ]`                                              |
| **W4c** | §8.1 / §9.1(5)                           | W0（`std:json` 需 **S4-A1**）   | 3 轨               | `packages/std`                                                                                                                                 | 仅标准库包，可提前独立穿插                                 | Tier 1          | `[ ]`                                              |
| **W4d** | §7.3 / §7.4 / §7.5 / §9.3                | `D1–D3` 独立；`D4` 需 Stage 1–4 | 3–4 轨             | `cli`, `lint`, `pkgs`, `translib`, `test`（`D4` 跨编译器）                                                                                     | `D1–D3` 无自编译风险；`D4` 需 Tier 2                       | Tier 1 / Tier 2 | `[ ]`                                              |

---

## Stage 0：零 ABI 破坏的正确性漏洞与构建守护止血（`carbon_diagnosis.md` §9.3.1）

- [x] **Stage 0 总体完成**（`8554b4e8d` 完成主体 4 轨；余下 JSON UTF-8 收口与 `std/src/url` SIMD 切换随本波完成并全绿通过）
    - [x] **W0 并行组（`S0-A` / `S0-B` 主体 / `S0-C` / `S0-D` 主体已于 `8554b4e8d` 落地并过 Tier 2 回归）**
        - 执行条件：无前置依赖；4 轨 `--owns` 严格正交可完全并行。
        - [x] **轨道 `S0-A`：底座数据结构与内存安全（§2.1 / §2.2 / §2.3，OWNS: `packages/core`）**
            - [x] `core/src/integer/map/remove.zx` 改用无墓碑后移删除（`8554b4e8d`）
            - [x] `core/src/memory/arena.zig` 统一 `.@"16"` 块对齐并修复慢路径 OOM 状态更新顺序（`8554b4e8d`）
            - [x] `core/src/memory/column_transfer.zig` + `genz/src/node/import_payloads.zig` 移除 `LengthSlot` 强转、补齐 `@alignCast` 与 `StorageOps.grow -> bool`（`8554b4e8d`）
            - [x] `core/src/memory/rows.zig` 补齐受检算术与 `stride == 0` 保护；`core/src/columns.zig` `own()` 递归深拷贝 + `errdefer` 回滚（`8554b4e8d`）
            - [x] 物理删除死代码 `core/src/refinement.zig`（`-208` 行）（`8554b4e8d`）
            - [x] `core/src/memory/atomic_rows.zig` 读内存序加固为 `.acquire`（`8554b4e8d`）
        - [x] **轨道 `S0-B`：UTF-8 构造防线与 `std` P0 止血（§1.5 / §8.1，OWNS: `packages/core/src/utf8.zig`, `packages/std`, `packages/genz/src/analysis/host`）**
            - [x] 修订 `packages/core/IR契约.md` 与 `packages/std/README.md` 明确 `string` 恒为合法 UTF-8、`u8[]` 承载任意二进制（`8554b4e8d`）
            - [x] `core/src/utf8.zig` & `std/src/bytes/fast.zig` 落地 32B SIMD `isValidUtf8` + $O(1)$ `isUtf8Boundary`（`8554b4e8d`）
            - [x] 闭合 `std/src/encoding.zig`（`sliceBytes` 边界校验）、`std/src/fs/directories.zig`（`readdirMetadata` UTF-8 校验）与 `process_stdio`/`http`/`querystring` 构造入口（`8554b4e8d`）
            - [x] `std/src/child_process/batch.zig` 改用 `std.process.spawn` 流式读错误并修复 `.spawn_error` rodata/heap 混装释放 UB（`8554b4e8d`）
            - [x] `std/src/url/host/root.zig` `xn--` Punycode 分支核查（**已核实调整**：7 个官方 WPT `urltestdata.json` 与 `node:url` 要求纯 ASCII `xn--` 经 WHATWG ASCII 快路径，UTS #46 校验保留在 `idna.toAscii`，`8554b4e8d`）
            - [x] 补齐 `genz/src/analysis/host/{cli,wasm,gateway}/` JSON 输入端 UTF-8 / `\uXXXX` 合法代理对校验，并将 `List(u8)` 解耦为 JSON 数值数组（通过 `json_codec/decode` 静态 `decodeJson_<T>` 落地并接入 CLI/WASM/Gateway invoke）
            - [x] **已核实调整**：`std/src/url/{host/root,file/from_path,file/to_path,search_params/stringify}.zig` 的字节级 `std.unicode.utf8ValidateSlice` 统一切换至 32B SIMD `fast.isValidUtf8`；`std/src/encoding.zig` `encodeUtf8` 实为 `return text;` 零拷贝视图且 `allocation_test.zig:35` 直接测 `Operation.utf8_encode` 拦截非法 UTF-8 报 `error.InvalidUtf8`，故保留其 SIMD `fast.isValidUtf8` 契约；顺手修复 `std/src/crypto/blake3.zig` `restore()` 多 chunk 子树边界延迟合并 `cv_stack` 触发 `error.InvalidState` 漏洞并通过 `test-verification-resources` 与 `test-standard-resources`
        - [x] **轨道 `S0-C`：形式化验证 Soundness、Printer 转义与 ANF 止血（§1.2 / §4.4 / §6.1，OWNS: `packages/compiler/src/verification`, `packages/genz/src/{printer,analysis/state/conversion}`）**
            - [x] `verification/execution/program/walk_body.rx` 补齐非 `void` 落空路径不可达断言（`8554b4e8d`）
            - [x] `verification/scalar/divide.zx` 有符号取余 `INT_MIN % -1` 核查（**已核实调整**：按 `IR契约.md:52` 扩宽 `i33`/`i65` `@rem` 后 `INT_MIN % -1 == 0` 语义合法，保持不误报，`8554b4e8d`）
            - [x] `verification/root.zig` + `solver/*` 惰性化反例证据 JSON 并修复循环内栈局部缓冲覆写 `$in.reply`（`8554b4e8d`）
            - [x] `genz/src/printer/text/identifier/*` 补齐 Zig 全 51 保留字、原语类型与任意位宽整数 `i0..u65535` 安全转义（`8554b4e8d`）
            - [x] `genz/src/analysis/state/conversion/*` 落地复合操作数 ANF 临时绑定 + 常量折叠缺省 `zx_origin`（`8554b4e8d`）
        - [x] **轨道 `S0-D`：并发分配器、常驻守护、原子缓存与 N-API 止血（§2.4 / §5.3 / §7.1 / §7.2 / §7.3，OWNS: `packages/genz/src/zx`, `packages/compiler/build/resident`, `packages/compiler/src/backends/zig/cache.zig`, `packages/cli`, `packages/napi`）**
            - [x] `cli/src/main.zig` 及 `genz/src/zx/*` 并发路径 `page_allocator` 统一切换至 `smp_allocator`/`workspace`（`8554b4e8d`）
            - [x] `genz/src/zx/uniqueness/summaries.zig` `Level` `.release` 内存序与 `ahead.zig` `in_ring` 入队去重（`8554b4e8d`）
            - [x] `compiler/build/resident/{service,watch,socket_io,state}.zig` `.lock` `flock` 单例选举锁、`SO_RCVTIMEO`/`SO_SNDTIMEO`、唤醒管道与双态超时看门狗（`8554b4e8d`）
            - [x] `compiler/src/backends/zig/cache.zig` 升级为 256 分片子目录原子临时文件 `rename`（`8554b4e8d`）
            - [x] `napi/src/*` 补齐 `UnsupportedNodeType` 诊断与 `smp_allocator` 切换（`8554b4e8d`）
            - [x] `compiler/build/resident/modules.zig` + `lru.zig` 单槽 `current` 升级为 8 槽 LRU 多根缓存（已过 `compiler`/`cli` 测试）
            - [x] `compiler/src/backends/zig/cache.zig` + `library.zig` + `resident/state.zig` 按清单指纹隔离 `<manifest_hash>.uniqueness.memo`

---

## Stage 1：编译流水线去瓶颈（`carbon_diagnosis.md` §9.3.2）

> 说明：Stage 1 跨 8 个子系统，为防止单波塞满引发归因失控，拆分为 **W1a / W1b / W1c** 三波推进（每波 ≤ 3 条正交轨道）；注：当前已有运行中会话正在推进 W1a/W1b 部分项，待其提交后逐项核实并勾选 `[x]`。

- [ ] **Stage 1 总体完成**
    - [ ] **Wave 1a（并行组：3 轨并发，前置：Stage 0 核心 `[x]`，验收：Tier 1 / 涉及分片结构则 Tier 2）**
        - 执行条件：前置 Stage 0 核心（`8554b4e8d`）已满足；3 轨 `--owns` 互不重叠，可同波并发派发。
        - [x] **轨道 `S1-A1`：64 桶 AST 直出类型分片、IR 静态可达图与 Gateway 回归收口（§4.1，OWNS: `packages/compiler/src/backends/zig/{output*,modules.zig,partition,gateway}`, `packages/compiler/src/rx/analysis/gateway/routes/write.zx`, `packages/genz/src/{zx/{types,modules,references}*,analysis/{types,names}}`）**
            - [x] **已核实**：`genz/src/analysis/names/{fields,types}.zx` 与 `genz/src/analysis/types/definitions/construct.zx`（`!current.claimed[slot]`）已落地结构布局 64-bit 指纹去重（`zx_type_<16_hex>`），同构匿名结构体只生成唯一定义
            - [x] `backends/zig/output/type_shards/` 按 `layout_hash` 高 6 位分片为 64 个固定桶 `abi_00..3f` 并由 `output.zig` 16-shard 分批释放临时 arena（冷 `main` 分片 24,355 → 64，已通过 `test-types-sharding`）
            - [x] **已核实调整**：在 AST/IR 层直接经 `AstBundle -> extractRawSource -> TypeShardsPrepare` 生成 64 桶分片 `types/abi_00..3f.zig` 与分区代码，彻底消除并物理删除 `type_shards/source/parse.zx` 等 5 个文本词法重解析模块；保留 `types.zig` 作为仅重导出公开 `exported` 类型的极薄入口以兼容全仓 `-Mzxc_abi=.../types.zig` 与 `test-types-sharding` 契约
            - [x] `backends/zig/regular_calls/` 迁移至 IR `references.Graph` 静态可达图并物理删除 9 个文本扫描模块（`scan_sources.rx`、`scan.zx` 等）
            - [x] 完成 `backends/zig/modules.zig` / `partition/scanning/` 余留 `"zxc_module_"` 文本扫描收口（结构化 `variants`/`inline_names`/`imports` 直出并物理删除 `partition/scanning/` 9 文件及 `append_scan_batch.zx`/`support_batch.zx`）
            - [x] 修复主干既有 `test-gateway` / `test-application-json-gateway` 两项回归：`rx/analysis/gateway/routes/write.zx` 按 `in.lengths[current] - prefix` 裁剪 `<Group>` 尾斜杠，以及 `backends/zig/{library.zig,gateway/}` 区分逻辑导出名与 `public_<hash>` Zig 模块名（均全绿通过）
        - [x] **轨道 `S1-A2`：`genz` 节点存储直连、`DenseExprMap` 与单缓冲流式 `Printer`（§4.4，OWNS: `packages/genz/src/{node,printer,zx/{expression_map,modules}.zig}`）**
            - [x] `node/storage.zig` + `node/span_pool.zig` + `builder.zig` 落地 `Storage.append`/`appendDirect` 批预留与 1024-entry `SpanPool` 扁平操作数池消除微切片分配
            - [x] 重写 `zx/expression_map.zig` 为 $O(1)$ `clear` 的定长世代数组 `DenseExprMap`（删除 `Table`/`hashKey`/`overwrite`/`applyColumns` 与哈希 `view`，仅保留稠密 `gens`/`values`/`current_gen`/`count`；补全 `genz/src/analysis/expressions/cache/{lookup,read_value,put}.zx` 并迁移全部 `genz` `.zx`/`.zig` 调用点，物理删除 `aggregate/operands/observe.zx`、`iteration/resources/apply_cache.zx`、`state/entry/publish.zx`）
            - [x] 重构 `printer/**` 为单缓冲流式输出（单 `u8[]` `chunks.zx`、`quoted.zx` 分块批量拷贝、`integer.zx` 单趟提取与原地反转、`render.zig` 多批预估容量与 256 声明分批刷新）
        - [ ] **轨道 `S1-A3`：底座流式指纹、冷热分表与零拷贝 XML（§2.3 / §3.6，OWNS: `packages/core/src/{ir/fingerprint,function_table,control_table}`, `packages/compiler/src/zx/ir/canonical/refinement/assume.zx`, `packages/dsl/src/xml`）**
            - [x] 重构 `core/src/ir/fingerprint/**` 为 4 KiB 缓冲 + 显式迭代栈流式 `sha256Parts` 哈希 + `write/*.zx` 单缓冲直写，消灭 $O(D^2)$ `bytes.join`
            - [ ] `core/src/function_table/storage.zig`（已静态复用 4 个空描述符并跳过 `additional == 0`）与 `control_table/storage.zig`（已跳过 `counts[index] == 0`）；待续：拆分 `ExternalFunctionTable` 冷热侧表（跨 `core`/`compiler`/`genz` 586 处引用，延后单列跨包重构波）
            - [x] `compiler/src/zx/ir/canonical/refinement/assume.zx` 将逐元素 `.push(0)` 改为批量零填充 `bytes.repeat` + `concat`
            - [x] `dsl/src/xml/parser.zig` 无转义属性/文本段直接零拷贝借用原源码子切片

    - [ ] **Wave 1b（并行组：3 轨并发，前置：Stage 0 核心 `[x]`，与 W1a 正交，验收：Tier 1）**
        - 执行条件：前置 Stage 0 核心（`8554b4e8d`）已满足；3 轨可独立并发，若 W1a 同时改动 `genz/src/zx/types.zig` 则避开重复 `--owns`。
        - [ ] **轨道 `S1-B1`：`StringInterner`、`TypeHashIndex`、零拷贝 `.splice` 与 $O(F\log F)$ 对象校验（§3.1，OWNS: `packages/core/src/bytes`, `packages/compiler/src/zx/analysis/{semantic,analyzer}`, `packages/genz/src/analysis/expressions/read`）**
            - [ ] 落地 `core/src/bytes/intern.zig` + `intern/table.zig` `StringInterner`（`StringId: u32`，已实现并导出于 `core/src/root.zig` + `string_interner_test.zig` 2/2 通过；注：`zx/frontend/lex.zig` 仅输出 `{ kind, span }` 切片而不存标识符文本，待按需仅接入 `TypeTable` 字段名列或保持按需评估）
            - [x] 为 `TypeStorage` 与 `NominalOrigins` 增设确定性开放寻址 `TypeHashIndex`（$O(T^2) \to O(1)$，严格保持 `TypeId` 单调分配序 100% 确定性；`test-type-merge` 123/123 全绿收口）
            - [x] 修复既有测试基线债务：`facade.zig` 增设 `value_out`/`executeDirect` 零分配值返回路径（`validate.zig` + `commit.zig`）、`commit.zig` 入口 `hasValidShape()` 零分配预拒、`preflight/resources_test.zig:84` 对齐 `merge.rx` 前缀优先不变量，并更新 `shape_test.zig`、`preflight/prefix_test.zig`、`artifact/frontier/oracle.zig` 与 `nominal/suffix*`（`test-type-validation` 105/105、`test-type-merge` 123/123、`test-module-artifacts`、`test-nominal-origins` 全绿）
            - [x] `genz/src/analysis/expressions/read/splice_removed.zx` 与 `collections/splice/build.rx` 识别只读 `[1]` 的 `.splice` 直降零拷贝借用子切片
            - [x] `analyzer/expressions/objects/{conform,finish}.zx` 改为排序索引 + 双指针/二分扫描（$O(F \log F)$）
        - [x] **轨道 `S1-B2`：RX 路径折半并查集、轮次戳 Occurs Check 与 Watchlist（§3.5，OWNS: `packages/compiler/src/rx/analysis/{inference,project/constraints*}`）**
            - [x] `rx/analysis/inference/{nodes,types}.zig` 升级为按秩合并（`rank: u8`）+ Tarjan 路径折半（Path Halving）并查集
            - [x] `rx/analysis/inference/{occurs_state.zig,unification/occurs/*}` 引入跨调用 `seen_epoch` 轮次戳，删除 `memo_slot.zx`，根治 `$ctx` 链式对象的 $O(2^D)$ 指数爆炸
            - [x] `rx/analysis/inference/{watchlist*,solve/step_watchlist.rx}` & `rx/analysis/project/constraints*` 落地 Per-Variable Watchlist 延迟约束唤醒队列与 `step_scratch` 复用
        - [x] **轨道 `S1-B3`：8B 对齐 `ZXCM` 二进制语义缓存与红绿早期截断（§3.4 / §3.5，OWNS: `packages/compiler/src/zx/modules`, `packages/compiler/src/rx/analysis/project/mixed/reuse.zig`）**
            - [x] `zx/modules/semantic_cache/codec.zig` 重写为 8B 对齐零拷贝二进制格式 `ZXCM`（96B `Header` 含双摘要与 `Wyhash` + 16B `SectionEntry`）
            - [x] `zx/modules/project.zig` 将 `compiled_libraries` 公开签名哈希混入 `context_digest` 并放开带库工程的语义缓存复用
            - [x] `zx/modules/{artifact/type_builder*,project/execution/entry.zig}` 隔离模块局部 `ModuleTypeBuilder`，彻底消除全局 `project.types` 反向扫描（已过 `test-semantic-cache` 零泄漏 + `test-module-artifacts`）
            - [x] `rx/analysis/project/{history.zig,mixed/{cutoff*,relocate*,reuse}.zig}` 基于 `interface_digest` 落地红绿早期截断（Early Cutoff）与线性 `local_to_global_type` 重定位

    - [ ] **Wave 1c（并行组：3 轨并发，前置：`S1-C1` 需 W1a `[x]`、`S1-C2` 无 W1a 数据格式依赖可独立提前并行，验收：Tier 2 / 仅 `S1-C2` 时 Tier 1）**
        - 执行条件：`S1-C1` 需 W1a 的 64 桶与 `library.zig` 边界清理稳定后执行；`S1-C2` 聚焦底座哈希表与分区哈希，只要与 `S1-A1` 错开 `modules.zig` 归属即可独立提前并行；涉及跨阶段门面调用协议变更时必须保持过渡兼容或分两步切换固定引导器。
        - [x] **轨道 `S1-C1`：原生多符号导出模块生成，淘汰 50 字段 `facade.rx`（§4.1，Phase 1 OWNS: `packages/genz/src/{zx/modules.zig,analysis/{public_exports,host/bindings/reexports,entry/public}}`, `packages/compiler/src/{backends/zig/{library*,output/{assembly,tree}},library}`, `packages/test/{build/library_publish.zig,tests/library_publish}`；Phase 2 OWNS: `packages/compiler/build/entries.zig`, `packages/core/src/facade*`, `packages/genz/src/analysis/facade*`）**
            - [x] Phase 1（`stage0` 兼容）：打通 `publicEntry`/`public_exports`/`reexports` + `backends/zig/{library*,output/tree}` 对无 `export default` 聚合桶模块（含 `.zx` 命名函数/常量/值 ABI）的多符号强类型 `pub const`/`pub fn` 平行导出，补齐 `test-library-publish` 集成用例并经 Tier 2 `stage2 == stage3` 刷新固定 `stage0`（`.zig-cache/verification-tmp/wave144-stage2/bin/zxc-bootstrap`，SHA-256 `2a17038c...`）
            - [x] Phase 2（新 `stage0` 生效后）：撤销无调用者的 `cache_facade` 释放 `entries.zig` 槽位，将纯 `.zx` 入口（`core_facade` 与新增 `genz_exports` 桶导出 22 个纯 `.zx` 操作）切至多符号桶直接导出并清除对应 `facade.Operation` 封装与 `.rx` 转发枝（同步物理删除 `genz/src/zx/comptime_operation.zig`），`entries.zig` 净变 `0`（维持 25 入口）；仍分派 `.rx` 工作流的入口保留精简 `.rx` 调度器与 `core/src/facade*.zig` 适配（待各包整体退出 Zig 宿主后按 `todos_self_hosted.md` 自然清零）
        - [x] **轨道 `S1-C2`：底座哈希表统一与 16 核 / Jump Consistent Hash 分区编译（§2.1 / §7.2，OWNS: `packages/core/src/{integer/map,u64_map,bytes/index}`, `packages/std/{interfaces/integer.d.zx,src/integer.zig}`, `packages/compiler/src/backends/zig/{modules.zig,partition/layout/owners.zx}`, `packages/compiler/build/parser.zig`, `packages/genz/src/zx/expression_map.zig`）**
            - [x] 升级并共享 `core/src/integer/map` 与 `u64_map` 的 1B H2 控制字节 + `mix64` + 1 周期位掩码 `andBits(h, mask)` + `bytes.repeat` 批量零初始化与无墓碑后移删除（`u64_map` 废除 `tombstones`/`slot_tombstone`；`integer/map` 保留 `State` 结构体接口以兼容 30+ `rx/analysis` 调用点；同步更新 `genz/src/zx/expression_map.zig` `hashKey` 至 `mix64`）
            - [x] `core/src/bytes/index/` 改为幂次容量 + `andBits` + 单次探测 `probe`（87.5% 负载扩容）
            - [x] `backends/zig/modules.zig` 线程上限放开至 `@min(count, zx.parallel.width(), 16)`；`backends/zig/partition/layout/owners.zx` 改为二级目录 Jump Consistent Hash 分区
            - [x] `build/parser.zig` 核验 Debug 档放开 `aarch64-macos` `-fno-llvm`（实测 Zig `0.17.1` 自托管在 `std/math.zig:560:5` 报 `error: unimplemented mul_with_overflow` 且 `-Odebug` 链接 SEGV，维持 `x86_64` 门控并登记 Change Log）
        - [x] **轨道 `S1-C3a`：双轨解析器收口与逆序 `Hint[]` 遍消除（§3.6，OWNS: `packages/compiler/src/zx/frontend`, `packages/compiler/src/zx/modules/declarations.zig`, `packages/compiler/tests/frontend`, `packages/test/{build/type_parser.zig,tests/bootstrap/type_parser}`）**
            - [x] 核验 `.d.zx` 已全量走自举 `zx/modules/native/parse.rx` -> `zx/frontend/parser/native.rx`，抽离 `Template.interpolationEnd` 与 `StringLiteral.decode`，更新 `combinators_test.zig` 与 `type_parser` 校验基准后物理删除 `packages/compiler/src/zx/frontend/parser.zig`（1,426 行）与死代码 `packages/compiler/src/zx/modules/declarations.zig`（116 行）
            - [x] 彻底消除 `expressions/prepare/{scan,step}.zx` 反向 `Hint[]` 扫描分配与 `.reverse()`，在 `expressions/grammar/**` 改为前向确定性 token 前瞻
        - [x] **轨道 `S1-C3b`：16B 扁平 `CompactNode` + `extra_data` 与 `SyntaxOrder` 反转遍消除（§3.6，OWNS: `packages/compiler/src/zx/{frontend/{module_result.zig,parse.zig,parse_expression.zig,object_selection.zig,facade,parser,syntax/program},analysis/{binding_path*,types/view.zig,analyzer/declarations/request.zx,constants/declarations/item/prepare.zx,expression_program},modules/{native/analysis_input.zx,external/load.rx}}`, `packages/compiler/src/rx/analysis/expression/fast_path`, `packages/lint/src/{syntax/parsed_view.rx,syntax/body_view.zx,source.zig}`）**
            - [x] `zx/frontend/parser/**` 与 `syntax/program/**` 收敛为紧凑定长 `CompactNode` + `extra_data: u32[]`（同步在 `.omit_tokens = mode == .analysis` 下直接保留 span 起止，避免索引被省略的 token 表），移除 `previous` 倒序链表、`SyntaxOrder`/`retainOrder` 反转遍及上下游 `type_order` 逆序边缘读取（已删 11 个逆序/边缘文件并全员 `.zig` 净减 `<= 0`）
        - [x] **轨道 `S1-C3c`：RX 属性 `ParsedRxAttrs` 单次解析与 `rx/schema.zig` 整树单次批量校验（§3.6，OWNS: `packages/compiler/src/rx/{schema.zig,schema,facade,checks.zig,analysis/{expression.zig,expression,project/{prepare.zig,prepare,flow.zig,flow,constraints.zig},flow_compile.zig}}`）**
            - [x] `rx/analysis/project/prepare.zig` + `rx/analysis/expression.zig` 构建 `ParsedRxAttrs` 单次解析复用表（占 80% 纯路径直走微型识别器，复杂 `{...}` 仅解析 1 次并跨校验/合一/降级复用）
            - [x] `rx/schema.zig` + `rx/schema/**` + `rx/facade/**` 改为整树单次批量校验，彻底消除每元素 5–7 次门面往返（核验 `<Switch>/<Case>` 走 `keys/claim.zx` $O(C)$ 哈希去重）

---

## Stage 2：值布局与中端 IR 革命（`carbon_diagnosis.md` §9.3.3）

> 说明：本阶段变更核心值表示与函数 ABI，**`W2a -> W2b -> W2c` 必须严格串行推进**，且 `W2a`、`W2b` 完成时均须通过 **Tier 2 三阶段自编译（`stage2 == stage3`）并刷新 `.zig-cache/.cleanup-keep` 固定引导器**。

- [ ] **Stage 2 总体完成**
    - [ ] **Wave 2a（串行主攻波：24B 无头 `ZxSlice(T)` 与 Arena 原地延展，前置：W1a + W1b `[x]`，验收：Tier 2）**
        - 执行条件：必须等待 Stage 1 稳定后单独成波；必须在 W2b、W3a、W4a 之前完成并刷新引导器。
        - [ ] **轨道 `S2-A1`：`ZxSlice(T)` 三字长切片与 Arena 尾部零拷贝延展（§1.4，OWNS: `packages/genz/src/analysis/{collections,growth}`, `packages/genz/src/zx/types.zig`, `packages/core/src/memory/arena.zig`）**
            - [ ] 废除堆上负偏移 `ZxHeader` 与 `.storage` 包装，统一生成 24B 无头 `ZxSlice(T) { ptr, len, cap }`（`cap == 0` 借用/共享哨兵，`len < cap` 3 指令独占快路径）
            - [ ] 升级 `zxReserveExclusive`：采用 $1.5\times$ 增长因子；独占时先尝试 `allocator.remap`，失败再 `alloc + @memcpy + free(old_mem)`；共享时仅复制有效前缀不释放旧指针
            - [ ] 增强 `core/src/memory/arena.zig` `resize` 支持 `self.last(memory)` 溢出时调用 `self.child.rawResize` 原地扩页
            - [ ] 完成 `stage0 -> stage1 -> stage2 == stage3` 逐字节对照并刷新 `.zig-cache/.cleanup-keep` 固定引导器

    - [ ] **Wave 2b（并行组：2 轨并发，前置：**W2a `[x]` 且引导器已刷新**，验收：Tier 2）**
        - 执行条件：依赖 W2a 的 24B 无头切片 ABI；2 轨按文件边界拆清协同落地，收口必刷固定引导器。
        - [ ] **轨道 `S2-B1`：非递归 `T[]` 连续平铺、Place Projection 与结构体字段对齐重排（§1.1，OWNS: `packages/genz/src/analysis/{state,types,expressions/read}`, `packages/std/src`）**
            - [ ] `element_storage.zx` 对所有非内联值环自递归的 `List(T)` 一律返回 `.inlined`（同步更新 `packages/core/IR契约.md` 与 `packages/std/src/**` 返回切片元素类型，如 `readdirMetadata` `MetadataEntry[]`）
            - [ ] `genz/src/analysis/expressions/read/` 落地 Place Projection：`use_count == 1` 的 `FieldRead(IndexRead(list, idx), k)` 直接发射 `&list.ptr[idx].field_k`，实参直接传 `list.ptr[idx]`（Zig PRO），独占 `push`/局部字段更新原地写入
            - [ ] 新增 `genz/src/analysis/types/field_order.zx` 按 `(-align_bytes, -size_bytes, logical_index)` 编译期重排结构体物理字段顺序（构造时按 IR 源码顺序先绑定副作用子表达式）
        - [ ] **轨道 `S2-B2`：三套平行类型合一 `CanonicalStruct` 与按值分区桥（§1.2 / §7.2，OWNS: `packages/genz/src/zx/types.zig`, `packages/genz/src/analysis/types/state`, `packages/compiler/build/partition/bridge.zig`）**
            - [ ] 依托 Zig PRO + `sret` NRVO 合并 `zx_type_*` / `value_*` / `view_value_*` 为单一规范按值 `CanonicalStruct`，删除 `zx_origin` 隐藏字段与内部 `toPublic_*`/`fromPublic_*` 递归封送包装
            - [ ] 升级 `compiler/build/partition/bridge.zig` 直接传递规范按值结构体（废除 6 参数上限与逐参取地址桥），并在 Release 构建中验证开启 `-flto=thin`
            - [ ] 完成 `stage0 -> stage1 -> stage2 == stage3` 逐字节对照与全量回归，刷新 `.zig-cache/.cleanup-keep` 固定引导器

    - [ ] **Wave 2c（并行组：3 轨并发，前置：**W2b `[x]` 且引导器已刷新**，验收：Tier 2）**
        - 执行条件：3 轨 `--owns` 完全正交，可同波并发；涉及中端优化与唯一性求解，完成后执行 Tier 2 回归与性能对比。
        - [ ] **轨道 `S2-C1`：三趟线性中端 Place/CFG IR 优化（§4.2，OWNS: `packages/genz/src/zx/prepare.zig`, `packages/genz/src/analysis/iteration`, `packages/genz/src/node/builder.zig`）**
            - [ ] Pass 1：全程序 DAG 单点调用（`call_sites == 1 && !is_public_root`）或微型函数（`expr_count <= 24`）自底向上内联 + SROA（聚合标量替换消除临时结构体/元组）
            - [ ] Pass 2：`analysis/iteration/` 识别 `loop.next` 独占状态线性覆盖链，改为顶层 `var state` 原地字段赋值
            - [ ] Pass 3：`node/builder.zig` 折叠空 `block` 与冗余恒等局部绑定
        - [ ] **轨道 `S2-C2`：错误集精确推导、支配区间 BCE 与 SIMD / 集合原地算子（§3.3 / §4.3，OWNS: `packages/core/src/error_effects.zig`, `packages/compiler/src/zx/analysis/analyzer/expressions/capture.zx`, `packages/genz/src/analysis/{bounds,simd,transform,collections}`）**
            - [ ] `core/src/error_effects.zig` 移除 `<Store>`/`<Parallel>` 无条件 `unknown = true` 毒化，落地基于 `ErrorInternBitset` 的精确有限错误集格推导
            - [ ] 新增 `genz/src/analysis/bounds/prove.zx` 支配区间与归纳变量 BCE：已证访问去检查、未证访问单次 `@branchHint(.cold)` + 去二次检查，全安全函数剥离 `ErrorSet!` 返回类型解锁 LLVM 自动向量化
            - [ ] 扩展 `genz/src/analysis/simd/` 支持整数算术/位运算向量、`@splat` 外层不可变标量与纯归约 `.reduce`；打通独占 `.filter` 原地紧缩、同尺寸 `.map` 原地覆写与独占 `.splice` 原地平移
        - [ ] **轨道 `S2-C3`：单趟 DAG 参数化唯一性摘要、分离字段追踪与 $O(1)$ 前缀和（§2.4，OWNS: `packages/genz/src/analysis/uniqueness`, `packages/genz/src/zx/uniqueness`）**
            - [ ] 实现纯函数 `Summary(f)`（`borrows_only_mask`、`consumes_in_place_mask`、`output_aliases_input_mask`），沿跨文件 DAG 逆拓扑序单趟并行求解（单函数自递归局部 ≤ 3 轮收敛）并存入 `ZXCM` 缓存，消灭全局 `Settle -> Demand` 重启
            - [ ] `uniqueness/state/` 细化追踪键为 `PlaceKey(symbol, field_idx, kind)` 一层分离字段所有权（防止兄弟字段共享互相污染降级）
            - [ ] `uniqueness/order/store_interference.zx` 改为按 Store 槽构造 `write_prefix` 前缀和表，$O(1)$ 区间减法判定借用干扰

---

## Stage 3：生产级多目标宿主、`<Store>` 三纪元回收、验证与硬件后端（`carbon_diagnosis.md` §9.3.4）

> 说明：拆为 3 个正交波次；其中 **`W3b`（JSON/CLI/WASM/N-API）与 `W3c`（Z3 验证 / Hardware / Verilog）不依赖 Stage 2 ABI**，可在任意空闲窗口提前独立并行推进！

- [ ] **Stage 3 总体完成**
    - [ ] **Wave 3a（并行组：2 轨并发，前置：**W2a `ZxSlice` `[x]`**，验收：Tier 2 含长稳并发压测）**
        - 执行条件：`S3-A1` 与 `S3-A2` 需要 W2a 的 `cap == 0` 借用与 Arena 包围盒语义；两者 `--owns` 仅注意将 `modules.zig` 归属给 `S3-A1`。
        - [ ] **轨道 `S3-A1`：`<Store>` 三纪元无锁快照与双缓冲 $O(\text{Live})$ 压缩（§1.3，OWNS: `packages/core/src/memory/arena.zig`, `packages/genz/src/{zx,analysis}/state`, `packages/compiler/src/backends/zig/modules.zig`）**
            - [ ] `zx.Arena` 增加区间包围盒 `{ min_addr, max_addr }` 实现 $O(1)$ `contains(ptr)`；确保每请求结束无条件执行 `request_scratch.reset(256 << 10)`
            - [ ] 静态生成 `StoreCell(T)`、64B 对齐 `ReaderSlot`、Commit 期增量 `promote_T`（含菱形共享 `forward_map`）与 3 纪元无锁原子读 + 双缓冲 `evacuate_T` 疏散压缩
            - [ ] 移除 `backends/zig/modules.zig` `storesOwnValues` 全局回收禁用门控，补齐高并发 + `...state` 结构共享长稳零泄漏测试
        - [ ] **轨道 `S3-A2`：生产级并发 HTTP Gateway 服务端（§5.1，OWNS: `packages/genz/src/analysis/gateway`）**
            - [ ] `gateway/host/` 接入 `std.Io` 有界并发池（`Semaphore`）、`accept` 瞬态错误自愈、四段硬超时（防 Slowloris）、Keep-Alive 复用与 `LimitedAllocator` 单请求 OOM 隔离（返回静态 503/413 不断服）
            - [ ] `http/read_content.zx` 落地 `8 KiB` 起步 $1.5\times$ 渐进 `remap` 防 `Content-Length` 内存放大；`response/encoded.zx` 改用 `req.respondStreaming` 零 `gpa` 中转直写并删重复 `validHead`
            - [ ] `gateway/routing/` 按 Method + 静态 Radix Trie 生成路由匹配（保留 `?query` 查询串、$O(\text{path\_len})$ 0 分配）

    - [x] **Wave 3b（并行组：2 轨并发，前置：Stage 0 核心 `[x]`；可独立提前并行，验收：Tier 1/2）**
        - 执行条件：完全正交于编译器主体与 Z3/Hardware；若在 W2a 前执行需兼容当前列表表示，若在 W2a 后执行可直接原生使用 `ZxSlice(T)`。
        - [x] **轨道 `S3-B1`：静态特化单趟零拷贝 JSON Codec 与 CLI/WASM 加固（§5.2 / §1.5 余项，OWNS: `packages/genz/src/analysis/{host/{json_codec,json_output,cli,wasm},gateway/invoke}`, `packages/cli/src/cli/{rx/execution/backend/target.zx,build/command}`）**
            - [x] 新增 `json_codec/encode` 编译期按 `TypeId` 生成融合单趟 `encodeJson_<T>`（合并静态键名、内联 `isFinite`、SIMD 转义、`List(u8)` 按 JSON 数值数组输出，接入 CLI/WASM/Gateway invoke 并退役 `json_output/`）
            - [x] 新增 `json_codec/decode` 编译期按 `TypeId` 生成单趟零拷贝 `decodeJson_<T>`（无转义借用切片、未知字段跳过、合法 UTF-8/代理对校验、`List(u8)` 数值数组解码，已全面接入 `cli/input/json.zx`、`wasm/input_parse.zx`、`gateway/invoke/input/parse_input.zx`）
            - [x] `cli/input/` 支持 `"-"` 或无参数且非空 `stdin` 时流式读取突破 `ARG_MAX`（空 `stdin` + 0 参数保留 `ExpectedJsonInput`）；`target.zx` 改为前缀匹配 `wasm32`/`wasm64`，并核验 `cli/build/command/prefix/start.zx` 移除 `-rdynamic` 在 Zig `0.17.1` 下导致 `zxc_alloc: undefined`，维持 `-rdynamic`
            - [x] `wasm/allocation_begin.zx` 删除 `std.heap.BrkAllocator.big_frees` 私有反射与 `allocation_limits.zx`，配合 `wasm/allocation_check.zx` `max_allocation_bytes` 软上限校验
        - [x] **轨道 `S3-B2`：Node N-API `tagged_union` 与零拷贝高性能桥（§5.3，OWNS: `packages/napi`, `packages/genz/src/analysis/host/node`）**
            - [x] `napi/src/{declarations,read,write}.zig` 与 `node/napi/codec/` 补齐 `tagged_union` `.d.ts`（`{ tag, value }` 可区分联合）与 `{ tag, value }` 双向编解码（已通过 `test-napi-protocol` 与 `test-napi-bindings`）
            - [x] `node/{context,runner}/` 与 `napi/src/{api,read,write,value}.zig` 落地 `AddonContext.sync_arena`（`retain_with_limit = 128 << 10`）、`std.heap.c_allocator` 切换、同步 `Uint8Array` 零拷贝借用（`readBorrowed`）、`napi_define_properties` 批量定义对象属性、32 位 `i32`/`u32` 直通及 256B 栈短串快路径
            - [x] 补齐余项：预缓存属性/标签 `napi_ref`、预创建异步资源名、单块嵌入 `AsyncJob`、异步 `ArrayBuffer` pin、原生 `napi_deferred` Promise 与全路径彻底迁移至静态特化编解码

    - [x] **Wave 3c（并行组：2 轨并发，前置：Stage 0 `[x]`；**完全独立于 ABI，随时可并行**，验收：Tier 1）**
        - 执行条件：`verification` 与 `backends/{hardware,verilog}` 互相正交，且完全不改动编译器自编译热路径，可在任意阶段插空并发落地。
        - [x] **轨道 `S3-C1`：单进程增量管道 `z3 -in` 与模块化 Hoare 契约验证（§6.1，OWNS: `packages/compiler/src/verification`）**
            - [x] `verification/solver/` 改为单进程双向管道常驻 `z3 -in -smt2` + `(reset)`/`(push 1)`/`(pop 1)` + `:memory_max_size 2048` + Blake3 AST 256 槽缓存（未传 `--out` 时 0 临时文件、`sat` 同管道 `(get-model)`）
            - [x] 补齐 `solver/` 每查询独立 `:timeout 10000` 与 `(get-value ...)` 增量按需提取（后续微调，且新增验证器 `.zig` 文件在 Stage 4 后 `SH3-C` 迁至 RX/ZX）
            - [x] `verification/execution/call/` 落地模块化 Hoare 调用契约推理（前置义务 + 新鲜 Skolem 返回 + `assume ensures`），支持外部调用链与自递归归纳契约证明（已过 `verify_test.ts` 31 场景）
            - [x] 补齐 `Scope`、`Optional(T)`/`TaggedUnion`（位宽标签+载荷 ITE 编码）与 `Iteration`（16 步有界 BMC）SMT 编码（显式用户 `invariant(...)` 语法随 Stage 4 扩展）
        - [x] **轨道 `S3-C2`：Hash-Consed 硬件图直降与工业级 Verilog RTL（§6.2，OWNS: `packages/compiler/src/backends/{hardware,verilog}`）**
            - [x] 重构 `backends/hardware/` 为直接 `zx.ir -> HardwareGraphBuilder`（`WideInt` 多字 limbs 1..256 位常量、常量折叠、代数化简、Hash-Consed CSE），物理删除 51 个 `hardware/terms/**`/`from_smt.zx`/旧 `construction/` SMT 文本重解析文件并断开 `verification/root.zig`
            - [x] **已核实调整**：`backends/verilog/` 除零安全除数钳位阻断 `'bx` 传播、有符号宽位取余显式切片消除 Verilator `WIDTHTRUNC`、故障时钟门控、支持可选模块名按入口符号命名空间化（默认维持 `zxc_kernel`/`zxc_core` 以兼容 `evaluation_test.ts` / `clocked_test.ts` / `cli/compilation/fpga/const.zx` 契约）
            - [x] **已核实调整**：支持标准 2 寄存器 AXI4-Stream Skid Buffer（可配置启用或独立模式，默认保持 `clocked_test.ts` 1 拍 `input_ready` 握手契约）与 64 位整数 radix-4 除法多拍有限状态机（已通过 `test-hardware-resources`）

---

## Stage 4：高杠杆新语言原语、标准库补齐与生态工具链收口（`carbon_diagnosis.md` §9.3.5）

- [ ] **Stage 4 总体完成**
    - [ ] **Wave 4a（并行组：2 轨并发，前置：**W2a `ZxSlice` `[x]` + W2b `CanonicalStruct` `[x]`**，验收：Tier 2）**
        - 执行条件：依赖规范值布局与无头切片；两轨协同但注意拆分 `semantic` 与 `collections/uniqueness/cli` 边界。
        - [ ] **轨道 `S4-A1`：受切片保护的名义递归数据类型（§3.2 / §9.1 特性 2，OWNS: `packages/compiler/src/zx/analysis/semantic`, `packages/genz/src/zx/types.zig`）**
            - [ ] `semantic/resolving/name.zx` 落地两阶段名义类型预注册（壳预留 `TypeId` → 体填充），将 `validation/children.zx` `child < current.owner` 放宽为 `child < table.count()`
            - [ ] 新增 `semantic/types/validation/value_cycles.zx` 沿值内联边运行 $O(V+E)$ Tarjan SCC 检查（拦截无限大小直环报 `RecursiveTypeHasInfiniteSize`，放行经 `List(T)` 截断的 `JsonValue`/`AstNode`/`Tree` 并按需支持单节点 ADT 回边自动 Arena 装箱）
        - [ ] **轨道 `S4-A2`：零拷贝 `slice`、循环字符串拼接融合与 `--warn-loop-copy`（§9.1 特性 3–4，OWNS: `packages/compiler/src/zx/analysis/analyzer`, `packages/genz/src/analysis/{collections,uniqueness}`, `packages/cli/src/cli/lint`）**
            - [ ] 落地 `array.slice(start, end)` 与带 2 指令 `isCharBoundary` 校验的 `string.slice(startByte, endByte)`（含唯一性 `view borrows arr` 别名边与安全 COW 触发）
            - [ ] `genz` 识别循环内独占状态字符串追加 `` s.acc = `${s.acc}${piece}` `` 自动升级为 `ZxSlice(u8)` 尾部 `zxReserveExclusive` 原地扩容（$O(N^2) \to O(N)$）
            - [ ] 新增 `zxc check --warn-loop-copy` / `zxc lint` 诊断，报告循环内退化为深拷贝的集合更新与借用冲突证据链

    - [ ] **Wave 4b（并行组：2 轨并发，前置：**W2a `ZxSlice` `[x]` + W3a `<Store>` 无锁读 `[x]`**，验收：Tier 2）**
        - 执行条件：`S4-B1` 复用 2.1/2.4 哈希与唯一性模型；`S4-B2` 依赖 1.3 `<Store>` 无锁原子读快照才能放行并发只读 `$store.*`。
        - [ ] **轨道 `S4-B1`：语言内建不可变 `Map<K, V>` 与 `Set<K>`（§9.1 特性 1，OWNS: `packages/core`, `packages/compiler/src/zx`, `packages/genz/src`）**
            - [ ] 前端/类型系统内建 `Map<K, V>`、`Set<K>` 类型构造器与确定性可哈希键静检，落地纯值消费式 API（`Map.empty()`/`#{}`, `get`, `has`, `size`, `set`, `delete`）
            - [ ] `genz` 编译为平铺 `ZxMap(K, V)`（`cap == 0` 共享位 + 1B H2 控制字节 + 确定性插入序数组）并接入唯一性分析实现独占原地更新 / 共享 COW
        - [ ] **轨道 `S4-B2`：`<Parallel>` 并发 I/O、无锁只读 `<Store>` 放行与 Chase-Lev 工作窃取池（§9.1 特性 6，OWNS: `packages/compiler/src/rx/analysis`, `packages/core/src/parallel.zig`）**
            - [ ] `rx/analysis/` 允许 `<Parallel>` 分支调用 `external.concurrent == true` 纯值 I/O 及只读 `$store.*` 快照（严格禁止 `<Parallel>` 内含 `setter={[$store.*]}`）
            - [ ] 将 `packages/core/src/parallel.zig` 全局互斥队列升级为每线程私有无锁 Chase-Lev 环形双端工作窃取队列（本地 LIFO、窃取 FIFO）

    - [ ] **Wave 4c（并行组：`packages/std` 升级与纯值新模块，除 `std:json` 依赖 `S4-A1` 外其余随时可并行，验收：Tier 1）**
        - 执行条件：`S4-C1`、`S4-C2` 与 `S4-C3`（非 JSON 项）**完全独立于编译器 ABI**，可任意穿插提前完成；`std:json` 需等待 `S4-A1` 递归类型 `[x]`。注意三轨均在 `packages/std` 内，建议合并为 1 个或按子目录 `--owns` 切分派发。
        - [ ] **轨道 `S4-C1`：`std:http` & `std:child_process` 生产级升级（§8.1，OWNS: `packages/std/src/{http,child_process}`, `packages/std/interfaces/{http,child_process}.d.zx`）**
            - [ ] `std:http/transport.zig` 落地 `std.Once` 进程级只读 `RootCaBundle` 缓存 + 64 槽空闲 `ConnectionPool`（默认 `keep_alive = true`，60s 淘汰）
            - [ ] `http.d.zx` 补齐 `TlsDisabled`/`Timeout`/`TooManyRedirects` 与 `timeout_ms`/`max_redirects`（跨域重定向自动剥离 `Authorization`/`Cookie`）；响应头改为 8 KiB 栈起步按需扩容
            - [ ] `std:child_process/{root,batch}.zig` 补齐 `timeout_ms`（`SIGTERM -> 200ms -> SIGKILL`）并删除 `batch.zig` 内部私建 `page_allocator` GPA
        - [ ] **轨道 `S4-C2`：`std:url`、`std:querystring`、`std:path`、`std:zlib`、`std:crypto` 零碎片升级（§8.1，OWNS: `packages/std/src/{url,querystring,path,zlib,crypto}`）**
            - [ ] `std:url` 改为栈上 512B 构造 + 1 次 `allocator.dupe` 单缓冲 `Url` 布局、`url.canParse` `NoopSink` 0 分配校验、`search_params/sort.zig` 0 分配 UTF-16 码元序比较、`querystring/percent.decode` 零拷贝快路径
            - [ ] `std:path/resolve.zig` 改为 `[64][]const u8` 栈段数组 + 单次 `alloc` 拼装；`std:zlib`/`zstd` 接入在线 `ChecksumWriter` 与小帧按实际窗口分配；`std:crypto/blake3.zig` 改为动态 `stack_depth * 32` 切片并补单趟 `blake3()`
        - [ ] **轨道 `S4-C3`：标准库核心纯值新模块补齐（§9.1 特性 5，OWNS: `packages/std`）**
            - [ ] 新增 `std:time`（`monotonicNs`, `nowUnixNs`, `sleepMs`）、`std:crypto` CSPRNG（`randomBytes`, `randomUuidV4`）、`std:string` 零拷贝检索切片族（`trim`/`startsWith`/`endsWith`/`indexOf`/`split`/`lines`）、`std:math` 浮点函数族与 `std:fs`（`readRange`, `chmod`, `mkdtemp`, `readdirMetadataBytes`）
            - [ ] （**前置：`S4-A1` 递归类型 `[x]`**）新增 `std:json`（递归 `JsonValue` + `parse`/`stringify`）

    - [ ] **Wave 4d（并行组：`D1 / D2 / D3` 完全独立随时可并行；`D4` 为 Stage 1–4 终验收口，验收：Tier 1 / `D4` Tier 2）**
        - 执行条件：`S4-D1`、`S4-D2`、`S4-D3` `--owns` 完全不重叠且不碰编译器核心，可随时并行提前解决开发期体验瓶颈；`S4-D4` 必须在前面全部核心原语 `[x]` 后压轴执行。
        - [ ] **轨道 `S4-D1`：CLI 增量构建、`--watch` 事件驱动与 `fmt`/`lint` 单次解析并发化（§7.3 / §7.4，OWNS: `packages/cli`, `packages/lint`, `packages/compiler/src/zx/frontend/syntax/program/order`）**
            - [ ] `cli/build/native.zig` 改为流式 Blake3 指纹（删 `json(bundle.modules)`），大工程复用分区 `.o` 缓存并维护 `.zxc/build` 16 项 LRU 清理
            - [ ] `cli/watch/driver/storage.zig` 持久化 `SemanticCache`/`GenerationCache`/`ParseCache` 并改用 `kqueue`/`inotify` + 30ms 去抖定向失效；`cli/rx/load.zig` `check-rx` 顶层共享单次 `WorkspaceSnapshot`
            - [ ] `cli/lint/source.zig`、`order/document.rx`、`lint/src/layout/` 合并为单次 `parseModuleWithTrivia`（彻底删除二次/三次重解析）、增设 $O(T)$ `matching_delim` 与 `flat_width_suffix`、并在 `arguments/scan.zx` 放开多路径/目录递归并发批处理
        - [ ] **轨道 `S4-D2`：`pkgs` 菱形依赖合一与 `translib` 自愈提速（§7.5，OWNS: `packages/pkgs`, `packages/cli/src/package`, `packages/translib`）**
            - [ ] `pkgs` 落地同主版本 `ActiveTrack` 区间求交合一、`pkgs/src/graph/walk.zx` 消除 `.splice` 线性化、`archive/extract` 小写路径哈希碰撞检测 + `.verified_sha256` 只读缓存印记
            - [ ] `translib/scripts/processes.ts` `owner.json` PID 存活检测自愈锁、`json/parse.ts` 粘性正则 `/y` 消除 $O(N^2)$、`{evidence,parity}.ts` 文件摘要缓存 + `Bun.version` 指纹 + 并发跑批
        - [ ] **轨道 `S4-D3`：`packages/test` 测试二进制合流与单进程 Node 批量运行器（§7.5，OWNS: `packages/test`）**
            - [ ] `packages/test/build.zig` 按子系统自动合流 `*_test.zig` 入口二进制（700+ → ~15），`build/runtime.zig` 合并进批量 `zxc-bootstrap` 调用，移除确定性校验步骤上的 `has_side_effects = true` 改为 `.ok` 印记
            - [ ] 新增 `packages/test/scripts/batch_node_runner.mjs` 在单 Node 进程内通过 `vm.compileFunction` 与 Worker 跑完 JS/WASM/N-API 套件
        - [ ] **轨道 `S4-D4`：终局反哺简化自举源码并刷清全量基线（§9.3.5，前置：Stage 1–4 全部核心原语 `[x]`）**
            - [ ] 用新落地的 `Map<K, V>` / `Set<K>`、平铺 `T[]`、零拷贝 `slice` 与 `std:*` 纯值模块替换编译器自举源码中的手搓平行切片数组与冗余辅助模块
            - [ ] 执行清缓存 Tier 2 三阶段自编译（`stage1 == stage2 == stage3`）、全量回归套件与冷基准（确认 Wall/CPU/RSS 全面达标），刷新固定引导器并切换主线至 [todos_self_hosted.md](todos_self_hosted.md)

---

## Todo 修订记录（Change Log）

> 每次因实际代码、标准或实验结果发现某项 Todo 需调整时，先修改上方对应 Todo 并在此登记：

| 日期       | 涉及条目                                                  | 修订类型           | 核实依据与调整说明                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| :--------- | :-------------------------------------------------------- | :----------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 2026-12-03 | `S0-B` `std/src/url/host/root.zig`                        | 已核实调整         | 实测 7 个官方 WPT `urltestdata.json`（index 310..316, 839, 921）及 `node:url` 均要求纯 ASCII `xn--` 域名走 WHATWG ASCII 小写快路径，UTS #46 校验维持在 `idna.toAscii`，不再强行拦截 `parseDomain`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| 2026-12-03 | `S0-C` `verification/scalar/divide.zx`                    | 已核实调整         | 按 `packages/core/IR契约.md#L52` 编译器已对有符号取余做 `i33`/`i65` 位宽扩宽，`INT_MIN % -1 == 0` 在目标语义下合法无溢出陷阱，维持不误报。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| 2026-12-03 | `S1-A1` 64 桶类型分片与可达图                             | 拆分细化           | 核实 `output/type_shards/` 64 桶 `abi_00..3f` 分片与 `output.zig` 16-shard 分批释放、`regular_calls/` 基于 IR `references.Graph` 可达图并删 9 个扫描模块已落地并通过 `test-types-sharding`；将 AST 直出移除 `types.zig`/`parse.zx` 与余留 `partition/scanning/` 拆为未完成子项以便独立归因。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| 2026-12-03 | `S1-B1` 既有测试基线债务                                  | 新增跟进项         | 收口核验暴露既有提交遗留测试回归（均早于本波）：`5c98d1196` `facade.Operation` `boxed` 分支 unconditional `allocator.create` 导致 `test-type-validation`（104 例）及 `test-type-merge` `preflight/resources_test.zig:60` 在 `FailingAllocator(0)` 下报 `OutOfMemory`；`74052ddc3`/`merge.rx` 与 `resources_test.zig:84` 断言顺序不一致；`2ec43816ed`/`1fd58b851` 后 `shape_test.zig:257`、`preflight/prefix_test.zig:26`、`artifact/frontier/oracle.zig:37` 与 `nominal/suffix*` `.append` 未同步更新。在 `S1-B1` 显式单列修复项（`TypeHashIndex` 因 `test-type-merge` 未全绿暂保留 `[ ]`）。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| 2026-12-03 | `S1-B3` `ZXCM` Header 布局                                | 核实调整           | `zx/modules/semantic_cache/binary/format.zig` `extern struct Header` 实际含 `compiler_digest`（32B）与 `context_digest`（32B），固定头部为 `96B`（`comptime assert` 验证，非 `64B`）+ `16B SectionEntry`，已通过 `test-cache-codec`/`test-semantic-cache`/`test-persistent-cache`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| 2026-12-03 | `S1-B1` `preflight/resources_test:84`                     | 已核实调整         | 核实 `74052ddc3`/`b68f621207` 后 `merge.rx` 刻意在临时区先完成 `preflight/prefix` 校验，仅 `Status.Ready` 时才由 `commit.zig` 在 `owner` 分配 `mapping`；同步更新 `resources_test.zig:84` 为 `owner_induced = false` + `error.InvalidModule`，并在 `commit.zig` 入口增加零分配 `hasValidShape()` 预拒，使 `test-type-validation`（105/105）与 `test-type-merge`（123/123）全绿。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| 2026-12-03 | `S1-A2` `expression_map.zig` `Table`                      | 范围延后           | `genz/src/zx/{iteration_consumer,state_value/root}.zig` 及约 10 个 `genz/src/analysis/` 门面模块直接依赖 `core/integer/map` 列布局，延后至 `W1c` 门面演进波一并移除 `Table` 回退。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| 2026-12-03 | `S1-A3` `ExternalFunctionTable` 拆分                      | 范围延后           | `FunctionTable` 稀疏原生列在 `core`/`compiler`/`genz` 共存在 586 处直接字段访问，延后为独立跨包重构轨道以免与并发轨道冲突。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| 2026-12-03 | `S1-C2` 哈希表接口与分区路径核实                          | 核实调整           | 实盘核查：（1）`packages/compiler/build/partition/plan.zig` 不存在，目录哈希归属 `backends/zig/partition/layout/owners.zx`；（2）`core/integer/map` `State` 被 `rx/analysis` 与 `genz` 30+ 文件直接导入且已在 `8554b4e8d` 落地后移删除，故通过 `std:integer` 共享 `mix64`/`h2Tag` 原语升级两套表（`u64_map` 删 `tombstones` 改后移删除），保留 `integer/map.State` 外形至 Stage 4 `Map<K,V>`；（3）`S1-C2` 不依赖 `S1-A1` 数据格式，可在错开 `modules.zig` 时独立并行。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| 2026-12-03 | `S3-B1` CLI 空参契约与 `-rdynamic` 路径                   | 核实调整           | `protocol_cases.ts:7` 明确要求无参数且无输入时返回 `ExpectedJsonInput`，故 `cli/input/` 约定 `"-"` 或无参数且非空 `stdin` 流式读入、`argv:[]` + 空 `stdin` 仍报 `ExpectedJsonInput`；并核实 `-rdynamic` 位于 `cli/src/cli/build/command/prefix/start.zx` 而非 `target.zx`。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| 2026-12-03 | `S1-C2` / `S3-B1` / `S3-C1` 实盘核实与拆项                | 已核实调整         | （1）`build/parser.zig:309` 实测 Zig `0.17.1` `aarch64-macos` `-fno-llvm` 在导入 `std` 时于 `std/math.zig:560:5` 报 `error: unimplemented mul_with_overflow`（且 `-Odebug` 链接 SEGV），保留 `x86_64` 门控；更新 `genz/src/zx/expression_map.zig` `hashKey` 至 `mix64` 后完成三阶段 `stage1==stage2==stage3`。（2）`start.zx` 实测移除 `-rdynamic` 会剥离 `zxc_alloc`，保留 `-rdynamic`；`S3-B1` 拆出已完成 `json_codec/encode`（CLI/WASM/Gateway + `List(u8)` 数值数组 + 删 `json_output/`）与未完成 `decodeJson_<T>`，同步更新 `stdio/run_test.ts:43`。（3）`S3-C1` `solver/{pipe,session,cache}.zig` 与 `execution/{extended,iteration,optional,skolem,terms,unions,call/modular}.zig` 先行过门禁落地并通过 31 场景 Z3 验证，后续自举 `SH3-C` 迁移与 `gateway` 既有主干回归（`4d8234176` `write.zx`、`/api//v1//items/` 与 `198860f6b` `gateway` 模块命名不匹配）单列跟进。                                                                                                                                                                                                                                                                                                                                                                                             |
| 2026-12-03 | `S0-B` / `S1-A1` / `S3-B1` / `S3-B2` / `S3-C2`            | 收口核实与缺陷定位 | （1）`std/src/encoding.zig` `encodeUtf8` 实已是零拷贝 `return text;`，且 `allocation_test.zig:35` 直接测 `Operation.utf8_encode` 拒非法 UTF-8 报 `error.InvalidUtf8`，故保留 SIMD `fast.isValidUtf8`；`std/src/url/*.zig` 4 处切至 `fast.isValidUtf8`。（2）定位并修复 `std/src/crypto/blake3.zig` `restore()` 在多 chunk 子树边界未立即合并 `cv_stack` 时触发 `error.InvalidState` 的边界漏洞（`cv_stack_len` 合法区间 `[@popCount(counter)+1, @popCount(counter)+@ctz(counter)]`），`partition-objects` / `test-verification-resources` 全绿。（3）`S3-B2` 拆出已完成同步/union 项与待补异步 `napi_ref`/`AsyncJob`/`ArrayBuffer` pin/`napi_deferred` 项，诚实勾选。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| 2026-12-03 | `S0-B` / `S1-A1` / `S3-B2` / `S3-C2` 实盘先审后改         | 已核实调整         | 开工前逐文件实测核对：（1）`test-standard-resources` 直接从 Zig 单元测试传入 `"\xff"` 调用 `std` FFI 并断言 `error.InvalidUtf8`，故 `S0-B` 保留 Zig FFI 边界 SIMD `fast.isValidUtf8`，仅将 `encoding.encodeUtf8` 改 $O(1)$ 视图并把 `std/src/url/` 4 处标量 `utf8ValidateSlice` 统一为 `fast.isValidUtf8`；（2）`S1-A1` 中 `genz/src/analysis/names/{fields,types}.zx` 与 `definitions/construct.zx` 已实现结构布局去重（`zx_type_<16_hex>`），同时全仓 `-Mzxc_abi=.../types.zig` 依赖 `types.zig` 存在，故将 `types.zig` 保留为极薄公开重导出入口并直出 64 桶去除 `type_shards/source/parse.zx` 词法重解析，同时并入 `gateway` 两项主干回归；（3）`napi/src/read.zig:17,25` 已包含 `defer allocator.free(name)`；（4）`evaluation_test.ts` 与 `clocked_test.ts` 断言 `manifest.top === 'zxc_kernel'` 与 1 拍 `input_ready` 握手，且本机未安装 `yosys`/`verilator`，故 `S3-C2` 以可选命名与 Skid Buffer 开关保留默认兼容，新增 `HardwareGraphBuilder` 直降与 Verilog 安全除数/宽余切片/故障门控/多拍 FSM 单元测试。                                                                                                                                                                                                                                                        |
| 2026-12-03 | `S1-C3` 拆分为 `S1-C3a/b/c`                               | 拆分细化           | 开工前实盘核查：（1）`.d.zx` 已全量经 `zx/modules/native/parse.rx` -> `zx/frontend/parser/native.rx` 自举解析，`zx/modules/declarations.zig`（116L）实为无引用死代码，`parser.zig`（1,426L）仅余 `format_xml.zig:59`（`Template.interpolationEnd`）、`object_selection.zig:79`（`StringLiteral.decode`）、`combinators_test.zig` 与 `test/tests/bootstrap/type_parser/` 引用；（2）`rx/schema/keys/claim.zx` 已落地 $O(C)$ 开放寻址哈希去重，未落地的仅是 `rx/schema.zig` 整树单次批量校验与 `prepare.zig` `ParsedRxAttrs`；（3）`CompactNode` + `extra_data` + `SyntaxOrder` 反转消除涉及 `parser/expressions/**`、`retention/`、`module_result.zig`、`binding_path/` 等 70+ 文件，与 `rx/` 刚好拆为正交的 `S1-C3a`（删 `parser.zig`/`declarations.zig` + 消 `Hint[]` 逆序遍）、`S1-C3b`（`CompactNode` + `extra_data` + `SyntaxOrder`）、`S1-C3c`（`ParsedRxAttrs` + `rx/schema.zig` 整树单次校验），确保每轨严格正交并在 45–60 分钟可控收敛。                                                                                                                                                                                                                                                                                                                           |
| 2026-12-03 | `S1-C3a/c`、`S3-B2`、`S3-C1` 完成与回归修复               | 阶段收口           | 3 轨并行完成：（1）`S1-C3a` 物理删除 `zx/frontend/parser.zig`（`-1426L`）与 `zx/modules/declarations.zig`（`-116L`），抽离 `Template.interpolationEnd`/`StringLiteral.decode` 并消除 `expressions/prepare` 逆序 `Hint[]` 遍；（2）`S1-C3c` 落地 `ParsedRxAttrs` 缓存、`rx/analysis/expression/fast_path/**` 及 `rx/schema/tree/*.zx` 整树批量校验（`RxValidateTree`）；（3）`S3-B2` 补齐 `napi_ref` 键缓存、预创建 `async_resource_name`、单块 `AsyncJob`、异步 `ArrayBuffer` pin、原生 `napi_deferred` 与静态特化编解码接线；（4）`S3-C1` 补齐 Z3 `:timeout 10000` 与 `(get-value)` 按需提取。同步修复验收集露的 3 处 `master` 原有缺陷：`zx/analysis/analyzer/source/literal.zx` 字符串切片改用 `node.name`（修复 `empty.rx`/`unicode_entities.rx`）、`rx/analysis/flow_compile.zig` `ParallelTask.compile` 更新 `next_binding`、`genz/src/analysis/inline/selection/walk.zx` 避免顶层并行分支 `.Call` 被内联替换。                                                                                                                                                                                                                                                                                                                                                      |
| 2026-12-03 | `S1-C1` 分两步、`S1-C3b` 边界与 `SH3-C` 提前穿插          | 开工前先审后改     | 开工前实盘核查：（1）`stage0` 编译 `stage1` 时仍用旧版 `reexports/surface.zx` 与 `public_exports/item.zx` 解析 `entries.zig`，故 `S1-C1` 明确拆为 Phase 1（打通无 `export default` 聚合桶多符号导出代码生成并保持 `entries.zig` 对 `stage0` 兼容，待 Tier 2 刷新固定 `stage0`）与 Phase 2（切换 `entries.zig` 并淘汰 `facade.rx`/`core/src/facade*.zig`）；（2）`S1-C3b` `parse.zig:64` 在 `.analysis` 模式下设定 `.omit_tokens = true` 且 `type_order` 横跨 `analysis/types/view.zig`、`zx/modules`、`rx/fast_path` 与 `lint/src/parsed_view.rx`，同步补全 OWNS 与无 token 表的 span 保留契约；（3）为以正向自举达成 `--wave-gate`（`PROD_ZIG_NET <= -1000`、`DEL >= 2`），按 `todos_self_hosted.md` 授权提前穿插正交的 `SH3-C` 验证器执行层自举（吸收 `verification/execution/*.zig` 7 文件与 `verification/root.zig` 协程往返至 `verification/` RX/ZX）。                                                                                                                                                                                                                                                                                                                                                                                                               |
| 2026-12-03 | `S1-C1` Phase 1、`S1-C3b`、`SH3-C` 验证器完成与三阶段固定 | 阶段收口           | 3 轨并行收口并通过全套合并验证与干净三阶段固定点：（1）`S1-C1` Phase 1 打通 `public_exports`/`reexports`/`library.zig`/`output/tree` 对无 `export default` 命名聚合桶（常量、类型、值 ABI `callValue`）导出生成并新增 `test-library-barrel` 过 12 套件/60 例 `test-library-publish`；（2）`S1-C3b` 落地 `extra_data: u32[]` 取代 `.previous` 倒序链表，删 11 个逆序/边缘文件并全员 `.zig <= 0` 净收口；（3）`SH3-C` 物理删除 `verification/execution/*.zig` 7 文件（`-455L`）并以纯 ZX/RX 虚拟机把 `verification/root.zig` 由 703 行压至 161 行（`-533L`），Z3 31/31 + enum 74/74 + public 8/8 + resources 全过；总审计 `PROD_ZIG: +112 -1149 NET=-1037 DEL=7 MAX_SINGLE=+8`（`AUDIT=PASS POW=PASS`）；clean 3-stage `stage1 == stage2 == stage3` SHA-256 `2a17038c...`（`FIXED_POINT=EXACT`、`PARSER_PARITY=EXACT`）并钉选新 `stage0` 至 `wave144-stage2`。余下 `S1-C1` Phase 2 与全量 Tier 2 重矩阵/冷基准交由下波接力。                                                                                                                                                                                                                                                                                                                                                 |
| 2026-12-04 | `S1-C1` Phase 2、`S1-B1` 与独立自举收敛                   | 开工前先审后改     | 实盘核查：（1）按 `AGENTS.md` 禁止 `ZX -> RX` 导入及 `entries.zig <= 0` 门禁，`S1-C1` Phase 2 先删除无调用者的 `cache_facade` 释放 `entries.zig` 槽位，使 `core_facade` 直接转 `.zx` 桶并新增 `genz` 纯 `.zx` 聚合桶 `exports.zx`（`entries.zig` 净变 `0`），`.rx` 工作流分发入口继续保留精简 `.rx` 外壳（且 `core/src/facade*.zig` 仍需服务未切桶的子系统故暂留）；（2）核实 `zx/frontend/lex.zig` 只输出 `{ kind, span }`，不存储标识符字符串，修订 `S1-B1` 不强行改造词法器；（3）本波将 `S1-C1` Phase 2 + `S1-A2`（`DenseExprMap` 清零 `Table` 哈希回退）与 `todos_self_hosted.md` 中可独立正交收敛的 `SH5-B`（`core/error_effects*` 退回已自举 `core/error_effects` + `core_facade`）、`SH1-C/SH4-A`（`dsl/{grammar,xml/parser*}`、`zx/frontend/format_xml`、`rx/checks.zig`）与 `object_selection.zig`/`union_arm.zx` 并行推进。                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| 2026-12-04 | `S1-C1` Phase 2、`S1-A2` 与 `SH1-C/SH4-A/SH5-B` 先行收口  | 阶段收口           | 3 轨并行收口并通过 `--wave-gate` 与定向回归：（1）`S1-C1` Phase 2 删除 `cache_facade` 与 `comptime_operation.zig`，`core_facade` 改 `.zx` 多符号桶并新增 `genz_exports`（22 个纯 `.zx` 导出、`entries.zig` 维持 25 入口），精简 `.rx` 分发枝与 15 个 `genz` 调用方；（2）`S1-A2` 彻底清除 `genz/src/zx/expression_map.zig` 哈希 `Table`/`hashKey`/`overwrite`/`applyColumns`/`view`，全部 45 `.zx` 与 3 `.zig` 调用方切至 `expressions/cache/{lookup,read_value,put}.zx` 并删 3 个旧适配文件；（3）正交落地 `SH5-B`（物理删除 `core/src/error_effects*.zig` `-532L` 与 `object_selection.zig` `-120L`）、`SH1-C` 部分（物理删除 `dsl/{grammar,xml/parser,attribute_location,expression}.zig` `-654L` 并切 `format_xml.zig` 至 `parseXml`）、`SH4-A` 先行（物理删除 `rx/checks.zig` `-275L`）、`unit_meta` 自举上收 `backends/zig/modules.zig`、拆分 `union_arm.zx`/`resume.zx`（`≤200L`）及清理 `lint/src/{root,source}.zig`（`-335L`）。全仓审计 `总 Zig 净删行=-2,164`（`DEL_FILES=10`）、`单文件最大 Zig 净增=+36`（`rx/schema.zig`）、`seed Zig 净变=+0`；81/81 `.zx`/`.rx` 过 `fmt`/`lint`、`core`/`dsl`/`pkgs`/`compiler`/`cli` 与定向 `packages/test` 通过，因触发 2 次压缩上限，Tier 2 3 阶段固定与重矩阵交由下波接力。                                            |
| 2026-12-04 | 基线回归修复、纯算法自举先行与 Tier 2 刷新                | 开工前先审后改     | 针对既有测试基线与 Tier 2 里程碑收口：（1）单列基线回归修复项——`zx/analysis/expression.zig:135` RLS arena 泄漏（修复 `test-expression-bindings` 26 泄漏与 `test-xml-expression` 6 泄漏）、`native_conflicts_test.zig:63` `.seed` -> `.borrow`（修复 `test-library-link`）、`cli/rx/{load,compile}.zig` macOS `/var` 符号链接不一致（修复 `store_paths_test.ts`；核实 `watch_test.ts` 在 `ReleaseSmall` 下已 1/1 通过），并排查 `-Odebug` `test-expression-bindings`/`test-xml-expression` 崩溃；（2）与 `todos_self_hosted.md` 同步推进 3 条零 ABI 依赖的正交纯算法自举轨（`SH1-A/B` 轻包收口、`zx/modules/artifact/type_builder/` 10 文件自举、`rx/analysis/project/mixed/{cutoff*,relocate*}` 12 文件自举）并执行全量 Tier 2 三阶段不动点与冷基准刷新，为下波 `W2a`（`ZxSlice(T)`）清扫干净基线。                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| 2026-12-04 | 基线回归修复、纯算法自举与 Tier 2 里程碑收口              | 阶段收口           | 3 轨并行收口并通过全量 Tier 2 里程碑验收：（1）修复 `expression.zig:135`、`parse_expression.zig:129,131` 与 `format_xml.zig:289` 3 处 RLS arena 拷贝先于分配泄漏（`test-expression-bindings` `ReleaseSafe` 40/40 零泄漏、`test-xml-expression` `ReleaseSmall` 15/15 零泄漏），修复 `native_conflicts_test.zig:63` `.seed` -> `.borrow` 与 `pkgs/src/root.zig` `Index.validate` 分配器；定位 `store_paths_test.ts` 1/16 失败为共享 `collection`/`source_graph` 路径长度相关 `@memcpy arguments alias` 缺陷，定位 `-Odebug` `test-expression-bindings` 崩溃与 `zig test -Osafe` 编译期 SEGV 均为 Zig `0.17.1` aarch64 macOS 编译器/后端缺陷；（2）3 轨合计 `总 Zig 净删行=-1,154`（`DEL_FILES=21`、`单文件最大 Zig 净增=+44`、`seed Zig 净变=+0`、`AUDIT=PASS POW=PASS`）；（3）清缓存 3 阶段 `ReleaseSmall` 自编译达成 `stage1 == stage2 == stage3` 逐字节精确不动点（SHA-256 `7c2ef6b16bc1858bfe7320eb9e1eba162f6cbd688a98bbaa66c5a8851d65874b`），5 清单（`collections`/`execution`/`growth`/`host`/`main`）三阶段逐字节一致，3 轮交错冷 `main` 中位 `wall=7.706s cpu=21.407s`（较 `wave144-stage2` `6.768s/21.076s` `Δ wall +0.938s / cpu +0.331s`，处于 1s 容差内），`compiler`/`cli`/`pkgs` 及 14 项 `packages/test` 套件全绿，刷新钉选 `stage0` 至 `wave146-stage2`。 |
