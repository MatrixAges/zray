# zray 构建速度五大瓶颈深度诊断与增量/并发分片架构提速执行方案（`BS-1..6`）

> **目标读者**：`/goal` 主控与编译器性能优化执行者
> **创建日期**：2026-12-24
> **状态**：已确认并登记排期（`BS-1..3` 紧随当前 `MVS` 统一 24B 布局里程碑稳定后作为独立性能里程碑优先推进，第一时间解除 `smoke_stage1` `11.97s / 12.0s` 贴线危机并砍半自举冷耗时；`BS-4..6` 与 `BIR-3`、`BT-13`、`SH-4..6` 合流推进）
> **关联方案**：[终局自举任务清单](todos_self_hosted.md) · [生成 Zig 九大冗余与 Rspack 式极简代码生成方案（`CZ-1..6`）](zx_compact_zig_codegen_plan.md) · [冷构建 < 10s 与双层原生后端方案](zx_cold_build_10s_simd_backend_plan.md) · [Blood as Teacher 借鉴蓝图](blood_as_teacher.md) · [BIR 借用摘要与快慢双路径方案](zx_bir_summary_fastpath_plan.md) · [100x RSS 与耗时历史诊断档案](perf_rss_100x_diagnosis.md)

---

## 1. 实测现状对照：为什么 `zxc` 当前构建速度存在巨大瓶颈？

对比本仓最新实测基线（Apple M6 12 核 ARM64，24 GiB UMA）与同级自举编译器 [Blood](file:///Users/xwd/Documents/MatrixAges/blood/bench/receipts/build.json)（`v0.0.19`，4,646 个 `.blood` 文件，8 核 AMD EPYC Zen 4 实测回执），两者的差距主要集中体现在**分片并发度、单点修改增量重编范围、运行时样板重复生成税、以及前端/后端跨阶段内存驻留**：

| 维度                                   | `zxc` 当前实测表现（12 核 Apple M6）                                                                               | Blood 实测表现（8 核 Zen 4，`build.json`）                                                                                | 核心差距本质                                                                                |
| :------------------------------------- | :----------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------ |
| **编译器主清单生成**（`zray -> .zig`） | **`11.92s–11.97s`** / 峰值 RSS **`537–588 MB`**（距 `12.0s` 硬上限仅剩 **`0.03s`**；较早期 `6.52s` 退化 `+83.6%`） | 热工作区单文件修改增量检查 **`0.20s–1.63s`**（热无改 **`0.04s`**）                                                        | `zxc` 每次整图合表常驻 5,164+ 模块，且动态拼装 4.9 万行运行时 Zig AST、写出 8,000+ 小文件   |
| **编译器全冷自举**（`-> bin`）         | **`99.50s`** / 峰值 RSS **`1,175.3 MiB`** / 产物 **`15.42 MB`**（`ReleaseSmall`，锁死 `N=4` 分区）                 | 全冷自举 `258.3s`（8 核 `-O3`）；但 41 程序套件切 **43 分片**冷编机器码+链接仅 **`1.15s`**（总 `6.57s` vs Rust `96.38s`） | `zxc` 被每分区重复源码编译 `std`/`memory` 锁死在 `N=4`（12 核闲置 8 核），且跑 4 套重叠清单 |
| **单行函数体修改增量构建**             | 同桶 **1,000+ 个未改函数**陪跑 Zig + LLVM 重编（占全编译器 `1/4`），若牵动 `types.zig` 则 4 桶全灭                 | 仅重编命中那 **1/64 ~ 1/128** 小分片（热库重编 41 程序仅 **`0.69s`**，`--dev` 槽位补丁 **`< 20 ms`**）                    | `zxc` 桶粒度粗 `16x–32x`，缺少单函数扫描摘要缓存与防洗牌稳定分片算法                        |
| **用户小工程构建**（2 文件 `calc.zx`） | 全冷 **`4.04s–7.11s`** / **`312.2 MiB`**                                                                           | 单命令亚秒级（标准库预编译封存免重编）                                                                                    | `zxc` 下游每次重新拉起外部 `zig` 解包并从源码重编底层运行时与标准库                         |

---

## 2. 源码级五大结构性瓶颈完整诊断记录（`P1`–`P5`）

经对 [packages/compiler/build.zig](../packages/compiler/build.zig)、[packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig)、[packages/std/src/root.zig](../packages/std/src/root.zig)、[packages/compiler/src/backends/zig/library.zig](../packages/compiler/src/backends/zig/library.zig)、[packages/compiler/src/backends/zig/modules.zig](../packages/compiler/src/backends/zig/modules.zig) 及 `packages/genz/src/analysis/` 的逐层取证，`zxc` 构建慢由以下 **5 个互相放大的结构性病根**造成：

### 2.1 瓶颈 `P1`：分区数硬锁 `CAP = 4`，且每个分区都把 `zxc_standard` 与 `memory` 当 Zig 源码重编一遍

1. **锁核证据**：[packages/compiler/build.zig](../packages/compiler/build.zig#L4-L15) 中 `defaultGeneratedPartitions` 在 `ReleaseSafe` / `ReleaseSmall` 下写死 `@min(@max(cpus, 4), 4)`，导致 12 核主机在分区编译阶段最多只能利用 4 个核，且每个分区塞入 1,000+ 个函数，改 1 行代码连坐重编上千个无关函数。
2. **不敢开大分区数的真正根因**：[packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig#L510-L542) 在构造每个分区的 `zig build-obj` 命令时，直接以源码模块形式传入了：
    - `-Mzxc_standard=packages/std/src/root.zig`（而 [packages/std/src/root.zig](../packages/std/src/root.zig#L1-L9) 顶层直接 `@import` 了 `gateway/root.zig`、`sys/root.zig`、`simd.zig`、`request_context.zig`、`sha256_backend` 与上游 2 万文件的 Zig `std`）；
    - `-Mmemory=packages/core/src/memory/root.zig`、`-Msha256_backend=...`、`-Mbytes_backend=...`。
3. **连锁恶果**：`main` 4 个分区 + `execution` 4 个分区 + `host` 主干 = **至少 9 个独立 `zig` 编译进程各自从源码解析、类型检查并用 LLVM 优化整套 `zxc_standard` 与 `memory`**。此前尝试将 `N` 调至 `8` 或 `12` 时，等于把这套底层源码重复编译 **16–24 遍**，不仅吃光多核并行收益，还在每个 `.o` 内产生大量无法被 Apple `ld` 去重的 `OUTLINED_FUNCTION_*` 副本，导致 `zxc-bootstrap` 二进制体积越线。

### 2.2 瓶颈 `P2`：每次构建用 `4.9 万行` `.zx` 动态手搓运行时 Zig AST，前后端双重交税

1. **源码体量实证**：即使在合并了 41 个重复 `ast/*.zx` 之后，`packages/genz/src/analysis/` 下负责合成运行时辅助 Zig AST 的 7+1 个目录（`arena_runtime`、`map_runtime`、`parallel_map_runtime`、`vector_runtime`、`page_region`、`mem_runtime`、`store/epoch` 及 `growth/` `132f / 11,837L`）仍高达 **`438 个文件 / 49,460 行`**。
2. **双重性能税**：
    - **前半程（拖慢 `zray -> .zig` 至 `11.97s`）**：每次运行代码生成器，`genz` 都要在 160 列 `AstState` 上逐个 AST 节点拼出哈希表、内存池、工作线程、切片扩容与深拷贝函数，并序列化为数十 MB `.zig` 源码；
    - **后半程（拖慢 `zig -> .o`）**：这些本应全局固定编译一次的底层容器/内存池实现与未按类型结构哈希跨分区归并的拷贝/释放胶水，被塞进生成模块反复交给 Zig Sema 与 LLVM 重新编译；再叠加旧双套 `val_*`/`viw_*` 镜像结构与冗余 `pub fn call` 入口包装，造成生成代码膨胀约 **10 倍**。

### 2.3 瓶颈 `P3`：自举拆成 4 套重叠大清单跑 4 遍生成器，且保留 `original/` 冗余源码树挂载

1. **4 次重叠全图运行**：[packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig#L123-L185) 对 `.main`、`.execution`、`.io`、`.host` 分别启动一次生成器进程（外加一次 `--standard-abi`），各自独立输出一套巨型 `types.zig`（`main_abi`、`execution_abi`、`io_abi`，再经 `standard_types.zig` 桥接）。
2. **共享模块多处重编**：只要修改 `packages/core` 或 `packages/genz` 中任意一个底层公共 `.zx`，多套清单的整图推导与类型表同时失效，数百个共享函数在 `zcu.o` 与分区 `.o` 中被重复生成、重复编译。
3. **`original/` 双树遗留**：[parser.zig](../packages/compiler/build/parser.zig#L345) 与 [parser.zig](../packages/compiler/build/parser.zig#L403) 仍在分区模式下为 `main` 和 `execution` 挂载 `zxc_comptime -> original/root.zig`，维持双份生成路径负担。

### 2.4 瓶颈 `P4`：整图合表 + 全局同步栅栏 + 缺单函数紧凑后端扫描摘要

1. **全局阶段栅栏与内存尖峰**：[library.zig](../packages/compiler/src/backends/zig/library.zig#L86-L140) 与 [modules.zig](../packages/compiler/src/backends/zig/modules.zig#L77-L148) 将全部 `5,164+` 可达模块合并为单一常驻 `Program`，必须等全图跨越 `04_prepare_done` → `05_genz_analysis_done` 全局栅栏后才能进入渲染输出。这导致阶段尾部多核空等慢模块，且全量 AST/IR/唯一性表同时驻留堆内存（推高 `max_rss` 至 `537–588 MB`）。
2. **缺免解码后端摘要**：增量构建修改少数几个函数时，缺少类似 Blood [unit_ir_cache.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/unit_ir_cache.blood) 的 40 字节级单函数扫描摘要与跨分片热点纯叶镜像（`LeafCandSummary`），导致未改函数无法彻底跳过后端扫描与代码生成，同时一旦拆细分区又担心损失跨文件内联性能。

### 2.5 瓶颈 `P5`：单次写出 `8,000+` 碎片 `.zig` 小文件的磁盘元数据风暴

- 单次构建往 `.zig-cache` 散落写出数千个微小 `.zig` 文件，再由下游多个 `zig build-obj` 进程逐一 `stat`/`open`/`read`。在 macOS APFS 上引发显著的目录锁竞争、元数据刷盘延迟与数十 GB 缓存积压（实证已诱发配置期 `FileSystemFailure` 排查损耗）。

---

## 3. 总体破局架构：借鉴 Blood 的六大第一性原理解决方案（`BS-1..6`）

围绕 zray 不可妥协的核心红线（**Zero Runtime 纯静态链接 `P3`、Zero Copy `P4`、全链路结构化 IR 禁字符串模板 `P5`、全局严格无环 DAG `P1`、单一事实源 `P8`**），无需等待全栈自举后的自研机器码后端（`CB-3`），即可通过以下 **6 项正交架构升级** 分三梯队彻底打通 `zxc` 构建速度：

```mermaid
flowchart TD
    P["当前瓶颈: smoke 11.97s (贴线 0.03s) / 自举全冷 99.5s (锁 4 分区) / 用户冷编 4-7s"]
    subgraph TierA["第一梯队：立即可做（紧随 MVS 24B 统一布局稳定后，救 smoke 红线 + 解放 12 核）"]
        BS1["BS-1: 剥离单次预编译 RtShard (std+memory+固定容器底座)<br/>+ 按 TypeHash 全局去重 GlueShard (砍 4.9万行现拼 AST 税)"]
        BS2["BS-2: 单分片合并单文件 shard_XX.zig 内存直写<br/>+ 清除 original/ 双树落盘 (8000+ 小文件 -> <=80 文件)"]
        BS3["BS-3: 32-64 定容稳定名字哈希分片 + 主调用方 75% 共置<br/>+ 胖桶局部裂变 + ShardHistory Moved/Edited 监控"]
    end
    subgraph TierB["第二梯队：中期架构合流（协同 BIR-3 / BT-13 / SH-4..6，增量压入亚秒级）"]
        BS4["BS-4: 40B 单函数后端扫描摘要缓存 (CachedUnitScan)<br/>+ 跨分片循环热点纯叶镜像 (免解码跳过生成 & 免 LTO 保内联)"]
        BS5["BS-5: 利用 zray 天然无环 DAG 的重叠纪元波前流水线<br/>+ 模块级 AST/IR 即用即释 (峰值 RSS 588MB -> <=220MB)"]
        BS6["BS-6: 自举 4 套重叠清单合流为 1 次全图闭合<br/>+ 带严格空闲自毁租约的可选 zxc daemon 热内存会话"]
    end
    CB3["衔接第三梯队 CB-3a..g (FS-5 后):<br/>原生快通道 3-6s 全冷 + <20ms 槽位热补丁 + 可选进程内 libLLVM"]

    P --> BS1
    P --> BS2
    BS1 --> BS3
    BS2 --> BS3
    BS3 --> BS4
    BS3 --> BS5
    BS4 --> BS6
    BS5 --> BS6
    BS6 --> CB3
```

---

## 4. 分项详细工程设计与并发执行规范（`BS-1`–`BS-6`）

> **执行铁律**：遵循 [WAY.md](../WAY.md) 与根 [AGENTS.md](../AGENTS.md)——（1）所有性能架构改造与 `SH-*` 删 Zig 业务迁移分波独立提交，严禁混编；（2）每项必须先在单清单/小切片上做空闲隔离 A/B 实测（对比墙钟、CPU 时间、峰值 RSS、产物体积与逐字节输出等价），若引发 `RSS > 1.5x` 或墙钟退化立即回退重设计；（3）实施前先建 `docs/自举执行计划/plans/plan-NNN.md`，多轨严格按互斥 `--owns` 并发派发子代理，全部 `zig build` 与基准测量由主控经 `scripts/run_bounded.py` 串行执行。

---

### 4.1 `BS-1`：剥离单次预编译 `RtShard` 底座与按类型结构哈希去重 `GlueShard`（治 `P1` + `P2`）

- **借鉴原型**：Blood [object_receipt.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/object_receipt.blood#L62-L108)（`RtShard` + 内容寻址 `.k2g` `ObjShardGlue` / `GlueShard`）与 [compiler/llvm/AGENTS.md](file:///Users/xwd/Documents/MatrixAges/blood/compiler/llvm/AGENTS.md)（`RtClaims` 全局认领一次，业务单元仅发所需符号 `declare`）。
- **前置条件**：可与 `MVS-5`/`MVS-6`（统一 `24B` 单一所有者容器布局、消双套 `val_*`/`viw_*`）无缝衔接；其中子步骤 `BS-1a`（剥离 `zxc_standard` 与 `memory` 源码重编）**零语言依赖，可立即先行试点**。
- **技术方案**：
    1. **`BS-1a` — 终结分区重编 `zxc_standard` 与 `memory` 源码**：
        - 在 [packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig) 与 [packages/cli/src/cli/build/](../packages/cli/src/cli/build/) 中，将 `zxc_standard`（`packages/std/src/root.zig`）、`memory`（`packages/core/src/memory/root.zig`）、`sha256_backend`、`bytes_backend` 按 `(target, optimize, strip)` **单独预编译为 1 份静态归档 `libzxc_rt_base.a`（即 `RtShard`）**；
        - 为业务分区 `.o` 仅注入一份极薄的纯外部函数/类型签名声明模块（零函数体实现、零 `gateway`/`sys`/上游 Zig `std` 传递展开），从物理上切断“`N` 个分区编译 `N` 遍标准库与内存库”的乘法放大器。
    2. **`BS-1b` — 沉降固定运行时并按 `TypeHash` 全局去重 `GlueShard`**：
        - 盘点 `packages/genz/src/analysis/` 下 `49,460L` 运行时 AST 构建目录：凡与具体业务类型无关的固定逻辑（`Arena`/分级 Slab 分配回收、持久工作窃取池调度、SwissTable 控制字节 SIMD 探测内核、原始字节切片扩容 `reserveExclusiveRaw`、`PageRegion` 系统映射）一律沉入单次编译的 `RtShard`，**彻底停止在每次代码生成时用 `AstState` 逐节点重复拼装它们的 Zig AST**；
        - 凡依赖具体类型的胶水操作（结构化 `copy_value_<TypeHash>`、`drop_<TypeHash>`、`eq_<TypeHash>`、`hash_<TypeHash>`），统一以规范化结构 `TypeHash`（结合 `BT-26` `LayoutAbiTable`）命名，跨全程序去重后归入固定 **8 个 `GlueShard`（`glue_0..7.zig`）**，业务函数分片只通过轻量 `extern` / 模块签名引用，同时彻底清理未被引用的 `pub fn call` 死入口包装。
- **并发 `--owns` 拆分建议**：
    - 轨道 A（`--owns packages/compiler/build packages/cli/build`）：`libzxc_rt_base.a` 单次静态归档构建与分区薄声明头替换；
    - 轨道 B（`--owns packages/genz/src/analysis`）：固定运行时 AST 合成剥离与 `TypeHash` 去重 `GlueShard` 归并；
    - 轨道 C（`--owns packages/compiler/src/backends/zig`）：分区导出表与 `GlueShard` 引用接线及未用 `pub fn call` 裁剪。
- **量化达标线（Go/No-Go）**：
    - 空闲隔离 3× `smoke_stage1.py` 墙钟从 `11.97s` 压降至 **`<= 8.0s`**（恢复 `>= 4s` 安全余量）；
    - 开启 `N = 16` 分区对比 `N = 4` 分区时，`zxc-bootstrap` 二进制体积增幅 **`<= 2%`**（彻底破除分区体积膨胀诅咒），且全套所有权与行为测试 100% 通过。

---

### 4.2 `BS-2`：单分片合并单文件直出（`shard_XX.zig`）与清除 `original/` 双树写盘（治 `P5` + `P3`）

- **借鉴原型**：Blood `FnShard` / `ConstShard` / `GlueShard` 按分片整体内存缓冲生成、哈希未变不落盘机制。
- **前置条件**：无新语法依赖，可与 `BS-1` 并行或紧接推进。
- **技术方案**：
    1. **单分片单文件聚合写出**：
        - 改造 `packages/compiler/src/backends/zig/output/` 与 `packages/genz/src/analysis/partition/`：不再把 `3,700–8,000` 个函数模块拆成几千个独立 `mod_*.zig` 小文件写盘后再由 `part_k/functions.zig` `@import`；
        - 每个分片在工作线程内存缓冲中直接按确定性符号顺序拼接为单一受命名空间隔离的 **`shard_XX.zig`**（例如 32 个函数分片 + 4 个 `ConstShard` + 8 个 `GlueShard` + 1 个入口 = **总计约 45 个文件**，替代原先 `8,050` 个文件）；
        - 写出前先在内存计算 `SimdBlake3` 摘要并与 `.zxc-files` 上次摘要比对：**摘要一致的分片零磁盘写入（保持 `mtime` 与 inode 完全不变）**，变更分片通过临时文件原子替换。
    2. **解除 `original/root.zig` 全量双树依赖**：
        - 核查 [packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig#L345)（及第 `403` 行）挂载的 `zxc_comptime` 实际消费者，改为仅对确需编译期求值的极小可达闭包生成 `comptime_shim.zig`（或直接引用分片导出表），彻底取消全量 `original/` 目录双份生成。
- **并发 `--owns` 拆分建议**：
    - 轨道 A（`--owns packages/compiler/src/backends/zig/output`）：分片内存聚合写出与 `SimdBlake3` 零改动免写；
    - 轨道 B（`--owns packages/genz/src/analysis/partition packages/compiler/build`）：移除全量 `original/` 镜像挂载与构建脚本适配。
- **量化达标线（Go/No-Go）**：
    - 单次 `main` 生成落盘文件数从 `8,000+` 降至 **`<= 80` 个**（减少 **`>= 98%`** 小文件创建/打开系统调用）；
    - 生成器 `write` 阶段耗时压至 **`< 40 ms`**，且三阶段自编译生成物 100% 确定性一致。

---

### 4.3 `BS-3`：32–64 定容稳定名字哈希分片 + 主调用方共置 + 胖桶局部裂变 + 搬家监控（治 `P1`）

- **借鉴原型**：Blood [compiler/emit/shard/plan.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/shard/plan.blood#L6-L158) 与 [compiler/emit/shard/history.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/shard/history.blood#L15-L143)。
- **前置条件**：`BS-1`（消除每分区重复编 `std`/`memory` 与运行时体积膨胀）+ `BS-2`（单分片单文件）完成；与 `BT-28`（`Const / Cold / Hot` 三档优化分层）直接合流。
- **核心算法设计（四重机制缺一不可）**：
    1. **按项目规模自适应分片数（解除 `CAP = 4` 硬锁）**：
        - 小型应用/单测（函数单元数 `<= 256` 且加权 IR 指令数 `wops <= 6,000`）：自动合并为 **`k = 1` 单一分片**，零多进程启动开销且最大化单单元内联；
        - 中大型工程与编译器自举：按总 `wops`（目标每分片 `~4,000 wops` 或 `~96` 个函数）在 `{8, 16, 32, 64}` 档位自动定档（12 核 M6 自举默认落在 **`32` 或 `64` 分片**，配合 `BT-28` 切分独立 `k_cold` 冷桶与 `k_hot` 热桶）。
    2. **按规范符号名稳定哈希定桶 + 胖桶局部确定性裂变（零级联失效）**：
        - **严禁使用全局数组下标均分或全局贪心 LPT 重装箱**（全局重排在任意模块新增 1 个函数时会导致大量未改函数跨桶洗牌，引发全量 `.o` 缓存雪崩）；
        - 每个锚点函数的基准桶号严格由 **`SimdBlake3(canonical_module_and_fn_key) % k_tier`** 决定；
        - 当单个稠密桶累积体积超过上限（`> 320 KB` 或 `> 6,144 wops`）时，**仅将该胖桶内部成员按次级哈希确定性裂变为 `2..16` 个子分片（`shard_12_p0..p3`）**，其余 `k - 1` 个未超限分片的成员与摘要 **100% 保持不变**。
    3. **循环加权主调用方就近共置（保跨函数内联）**：
        - 对体积 `<= 64 KB` 的私有/内部被调函数统计直接调用边权重（位于 `loop`/`walk` 体内的调用点权重乘 **`8x`**，对齐 Blood `EMIT_FN_LOOP_CALL_WEIGHT = 8`）；
        - 若单一主调用方贡献了 **`>= 75%`**（`dom_w * 4 >= total_w * 3`）的调用权重，则沿主调用链向上追踪最多 `8` 跳，将该辅助函数锚定进主调用方所在分片，使其在单 `.o` 内直接被 LLVM 内联。
    4. **每分片最小按需类型投影 + `ShardHistory` 未命中归因自检**：
        - 每个 `shard_XX_abi.zig` 仅导出**该分片成员函数签名与函数体实际可达的类型子集**（拒绝导入全仓 2.7 万类型的全集 `types.zig`，确保单文件新增私有类型绝不污染其他 63 个分片）；
        - 落地对标 `shard/history.blood` 的 `.zxc-shard-history` 快照（记录 `(bucket_id, spec_digest, sorted_member_names_digest)`），在 `zxc build --self-profile`（`BT-2`）中精确输出未命中分片归因：**`Edited`（真编辑）/ `Moved`（分片搬家退化）/ `New`（新增桶）/ `Evicted`（缓存淘汰）**。
- **并发 `--owns` 拆分建议**：
    - 轨道 A（`--owns packages/genz/src/analysis/partition`）：稳定名字哈希、75% 循环加权主调用方锚定、胖桶局部裂变与分片最小可达类型裁剪；
    - 轨道 B（`--owns packages/compiler/src/backends/zig packages/cli/src/cli/build`）：`ShardHistory` 未命中归因记录、`--self-profile` 指标输出与 `build.zig` 分片上限放开。
- **量化达标线（Go/No-Go）**：
    - 在工作区任意单模块修改 1 行函数体后增量构建，**仅重编 1 个分片（耗时 `< 1.5s`）且 `Moved == 0`**；新增 1 个独立叶子函数时，未触及分片 **`Moved == 0`**；
    - M6 12 核上 `zxc-bootstrap` 全冷构建总墙钟从 `99.5s` 压降至 **`35s–48s`**（在未启自研原生后端前先砍半以上）。

---

### 4.4 `BS-4`：40B 单函数后端扫描摘要缓存（`CachedUnitScan`）与跨分片热点纯叶镜像（治 `P4`）

- **借鉴原型**：Blood [compiler/emit/unit_ir_cache.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/unit_ir_cache.blood#L16-L120) 与 [compiler/emit/direct.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/direct.blood#L7-L98)。
- **前置条件**：与 `BIR-0..3`（[zx_bir_summary_fastpath_plan.md](zx_bir_summary_fastpath_plan.md) `BirSummary` 早截断缓存）及 `BS-3` 协同落地。
- **技术方案**：
    1. **紧凑列式 `UnitScanRow`（每函数 ~40–64 字节）**：
        - 与 `BirSummary` 同帧持久化每个函数的后端代码生成摘要（键为 ` Blake3(UnitId, body_ir_digest, callee_sig_digests, layout_abi_version)`）：记录 `uses_arena: bool`、`local_may_alloc: bool`、`is_cold_cone: bool`、加权指令数 `wops: u32`、直接调用边 `(callee_id, total_sites, loop_sites)[]`、`FnAbi` 传参标记，以及 **`leaf_cand: bool`**（无 I/O 与状态副作用、无堆分配、无复杂失败分支且 `wops <= 24` 的微型纯叶函数）。
    2. **未命中分片按需解码与生成（`DirectFnUnit` 懒供给）**：
        - 增量构建时，先仅加载紧凑 `UnitScanRow` 表（几毫秒内完成 `BS-3` 分片规划与 `ObjReceipt` 命中判定）；
        - **对 `.o` 已命中的 98%+ 分片，既不解码其函数体 IR，也不运行 `genz` AST 下降和代码打印**；仅向未命中的脏分片供给 `DirectFnUnit` 函数体执行代码生成（连 `RtShard` 与命中的 `ConstShard`/`GlueShard` 都挂入 `PendingShards` 跳过渲染）。
    3. **跨分片循环热点纯叶镜像（免 ThinLTO 拿满内联性能）**：
        - 当脏分片 `A` 在循环热路径内调用了归属另一分片 `B` 的 `leaf_cand` 微型纯函数时（包括 `BT-27` 已归档的 `std` 微型纯叶函数，如字节/位运算/短数学辅助），自动将该微型叶函数的内联副本（Zig 通道发 `inline fn` 内部镜像；未来 `CB-3f` `libLLVM` 通道发 `available_externally`）镜像进分片 `A`（并把被镜像叶函数的 `body_ir_digest` 折入分片 `A` 的 `spec_digest` 保证缓存绝对健全），无需开启昂贵的全局 LTO 即可获得跨分片循环内联吞吐。
- **量化达标线（Go/No-Go）**：
    - 5,000+ 模块工程修改单个叶子函数时，`zray -> .zig` 增量阶段跳过 **`>= 98%`** 函数体解码与 `genz` 生成，生成器墙钟 **`< 150 ms`**；
    - `32–64` 分片构建跑 `Blood as teacher` 41+5 基准套件，运行吞吐与单编译单元（`N=1`）差距 **`<= 1%`**。

---

### 4.5 `BS-5`：无全局栅栏的重叠纪元 DAG 拓扑波前流水线与模块级即用即释（治 `P4` 内存尖峰与多核空等）

- **借鉴原型**：Blood [compiler/query/dag_wave.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/query/dag_wave.blood#L3-L160)（`DagPacket` / `DAG_SIG_POOL_BATCH = 256` 重叠纪元无栅栏调度）与 [compiler/store_v2/demand.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/store_v2/demand.blood)（按需缺页切片），并利用 **zray 语言宪法级无环 DAG 性质** 省去解环回退复杂度。
- **前置条件**：`BIR-2` / `BS-4` 单函数摘要边界清晰后推进，协同 `BT-13`（64×64 稀疏基数森林 + 256 MiB O(1) LRU）。
- **技术方案**：
    1. **拆除“全解析 → 全推断 → 全生成”三大全局同步栅栏**：
        - 基于模块导入有向无环图维护原子入度计数；任何入度归零的就绪模块按 `64..128` 个为一包（`DagPacket`）立即投入 `BT-24` 持久工作窃取池；
        - 工作线程在单一热缓存局部性窗口内对该模块连续完成 **`parse -> type/effect analyze -> BIR/uniqueness -> UnitScan & 分片字节缓冲生成`**；
    2. **批次只读封存与 AST/IR 立即释放（流式 `O(D_width)` 工作集）**：
        - 模块一旦产出对外只读契约（`interface_digest`、`LayoutAbi` 条目、`BirSummary`、`UnitScanRow`）与分片代码片段，协调器按 `256` 个签名一批封存进只读共享纪元块供上游调用方零拷贝借用，**当场销毁/重置该模块的源码缓冲、AST、局部表达式表与唯一性临时工作区**，绝不把 5,164 个模块的完整内部 IR 同时留到构建末尾；
        - 热缓存命中的未改模块直接从 `BT-13` 64×64 稀疏基数森林按偏移零拷贝映射其 `interface + UnitScan` 切片，**零源码读取、零 AST 构建**。
- **量化达标线（Go/No-Go）**：
    - 全冷 `main`（5,164+ 模块）峰值 RSS 从 `537–588 MB` 压降至 **`<= 220 MB`**（削减 `>= 60%`）；
    - 全冷 `main` `zray -> .zig` 墙钟在 12 核 M6 上压降至 **`<= 3.5s`**，多核平均并行利用率 `>= 80%`。

---

### 4.6 `BS-6`：自举 4 套重叠清单合流单图闭合与带严格空闲自毁租约的可选 `zxc daemon`（治 `P3` + 日常交互延迟）

- **借鉴原型**：Blood 单一 `compiler/package.blood` 全图一次闭合 + `blood daemon` 热内存增量服务（结合本仓防僵尸进程硬护栏改造）。
- **前置条件**：
    - 子轨道 `BS-6a`（4 清单合流）：随 `SH-3`、`SH-4`、`SH-5` 消除手写 Zig↔RX/ZX 双向回调过渡桥及 `EU-3/4` 清单统一同步收口；
    - 子轨道 `BS-6b`（受控热内存守护）：`BT-13`（256 MiB 有界 LRU）+ `BS-4` 完成后可独立交付。
- **技术方案**：
    1. **`BS-6a` — 自举 4 套重叠清单合并为单次全图闭合**：
        - 当 `compiler` / `genz` / `core` 手写 Zig 回调外壳在 `SH-5/6` 收口后，彻底移除 [packages/compiler/build/parser.zig](../packages/compiler/build/parser.zig) 中 `.main` / `.execution` / `.io` / `.host` 4 次重叠生成器调用与 3 套分离 `types.zig` 桥接；
        - 整个 `zxc` 自举仅运行 **1 次全图闭合**，产出一套全局去重的 `RtShard` + `ConstShard` + `GlueShard` + `32..64` `FnShard`，彻底消灭 469+ 个共享模块的双份/多份重复分析与重复 `.o` 编译（预计直接再砍掉 **`30%–45%`** 自举总编译量）。
    2. **`BS-6b` — 带强制空闲自毁租约的开发者可选 `zxc daemon`**：
        - **严守自动化安全护栏**：所有 CI、自举构建与自动化脚本继续保持 `ZXC_RESIDENT_GENERATOR=0` 单次确定性无驻留运行，绝不自动后台残留进程；
        - **本地交互极速体验**：面向开发者与 AI Agent 高频连续调用 `zxc check` / `zxc lint` / `zxc map` / `zxc test` / `zxc build`，提供显式 `zxc daemon start|stop|status`——进程内常驻只读 `std.zxcir`、`BT-13` `256 MiB` 硬上限 O(1) LRU 查询表与 `UnitScan` 索引，绑定工作区锁文件并强制内置 **空闲超时自动退出租约（默认 `15 分钟` 无请求或工作区二进制升级即干净自毁退出，严禁无限挂起）**。
- **量化达标线（Go/No-Go）**：
    - `BS-6a` 完成后，自举冷构建总编译单元与总 CPU 时间较 4 清单时期净降 **`>= 30%`**；
    - `BS-6b` 热会话下，5,000+ 模块工作区无改动 `zxc check` **`<= 40 ms`**、单文件修改增量 `zxc check` **`<= 150 ms`**，且空闲超时后进程与句柄 100% 零残留退出。

---

## 5. 三阶段里程碑收益总表与防退化约束

| 里程碑阶段                       | 包含事项                                                         | `smoke`（主图生成）目标                                   | `zxc-bootstrap` 全冷目标（12 核）          | 单函数修改增量重编目标                              | 用户 `calc.zx` 冷构建目标 |
| :------------------------------- | :--------------------------------------------------------------- | :-------------------------------------------------------- | :----------------------------------------- | :-------------------------------------------------- | :------------------------ |
| **当前基线**（2026-12-24）       | `N=4` + 每分区重编 `std` + 4.9万行现拼 AST                       | `11.97s` / `588 MB`                                       | `99.50s` / `1,175 MiB`                     | 重编 1/4 编译器（`~15–25s`）                        | `4.04s–7.11s`             |
| **第一跳（立即可做）**           | **`BS-1` + `BS-2` + `BS-3`**（协同 `MVS-5/6` + `BT-26..28`）     | **`5.5s–7.5s`** / `<= 420 MB`                             | **`32s–45s`**（32–64 分片满核）            | **仅重编 1/64 分片（`< 1.5s`），`Moved=0`**         | **暖工具链 `< 0.5s`**     |
| **第二跳（中期合流）**           | **`BS-4` + `BS-5` + `BS-6`**（协同 `BIR-3` + `BT-13` + `SH-6`）  | **全冷 `<= 3.5s` / `<= 220 MB`**<br>（热增量 `< 150 ms`） | **`16s–24s`**（单图闭合 + 冷热分层）       | **增量 `check` `< 150 ms` · 增量 `build` `< 0.8s`** | **热会话 `< 0.3s`**       |
| **第三跳（全栈自举 `FS-5` 后）** | **`CB-3a..g`**（原生快通道 + 槽位热补丁 + 可选进程内 `libLLVM`） | **直出机器码 `< 2.5s`**                                   | **Fast Native 全冷 `3s–6s` / `< 400 MiB`** | **槽位原地热补丁 `< 20 ms`**                        | **全冷 `< 150 ms`**       |

### 硬红线核查清单（每次实施必检）

1. **Zero Runtime 与静态链接不妥协**：`BS-1` 抽出的 `RtShard` / `libzxc_rt_base.a` 与 `GlueShard` 均为编译期静态归档/静态模块，最终用户与编译器可执行文件保持 100% 纯静态链接、零解释器、零 GC。
2. **全链路结构化 IR 禁模板**：`BS-1`、`BS-2`、`BS-4` 聚合写出 `shard_XX.zig` 与 `GlueShard` 必须继续走 `genz` 结构化 AST + 统一 `printer`，严禁退化为字符串拼接模板或 `RawCode`。
3. **缓存健全性优先于激进跳过**：`BS-3` 的 `ObjReceipt` 与 `BS-4` 的 `UnitScanRow`（含跨分片镜像叶函数的 `body_ir_digest`）必须将编译器自身摘要、目标三元组、优化档位、布局版本与直接依赖摘要全部纳入 BLAKE3 键，任何字段失配一律视为未命中重算，严禁带病复用陈旧 `.o`。
4. **单点试点防性能盲盒**：`BS-1a` → `BS-2` → `BS-1b` → `BS-3` 严格逐项独立测量，每完成一步验证三阶段不动点（或 6 清单等价性）及 `Moved == 0` 后再进入下一步。
