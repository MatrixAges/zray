# zray 编译器峰值内存（RSS）两阶段最优压降执行方案（`RSS-1..2`）

> **目标读者**：`/goal` 主控与编译器内存/性能架构执行者
> **创建日期**：2026-12-24
> **状态**：已确认并排入高优待办（紧随当前在途 `BS-2` 单文件分片完成后按**两大阶段**推进，全程不删减任何语言功能、不降低静态检查精度、**严禁牺牲编译墙钟耗时**）
> **核心硬约束（变慢即淘汰）**：**任何通过“缩小多核并发度或过窄并发批次窗口”换取低内存但导致编译耗时变慢的手段一律不适用**（仅限 2–4 核窄窗口的 `55–65 MB` 纯物理底线明确排除不采用）。每一子项实施前必须做空闲隔离单切片 A/B 实测：**峰值 RSS 必须净下降，且编译墙钟耗时必须持平或更快**；若缩窄某处批次窗口或保留缓冲引发编译变慢，立即回退或调至零降速甜点档位。
> **关联方案**：[终局自举任务清单](todos_self_hosted.md) · [构建速度五大瓶颈与分片提速方案（`BS-1..6`）](zx_build_speed_architecture_plan.md) · [BIR 借用摘要与快慢双路径方案（`BIR-0..4`）](zx_bir_summary_fastpath_plan.md) · [`mut` 可变值语义与统一 24B ABI 方案（`MVS-0..7`）](zx_mut_mutable_value_semantics_plan.md) · [生成 Zig 九大冗余与极简代码生成方案（`CZ-1..6`）](zx_compact_zig_codegen_plan.md)

---

## 1. 分阶段实测剖析与物理底账：为什么 1.15 万模块能无损压到 `85–110 MB`？

### 1.1 当前 `main.pkg.yaml`（11,558 模块 / 6,224 函数）实时内存剖析实证

通过内置 `ZXC_PROFILE=1`（[profile.zig](../packages/core/src/profile.zig) `mach_task_basic_info.resident_size` 与 `getrusage.ru_maxrss`）对 `zxc-bootstrap` 编译自身主清单做全链路采样，实测各阶段**当场真实在用内存（`cur_rss`）**与**被瞬时尖峰顶高的历史最高水位（`max_rss`）**如下：

| 阶段检查点             | 累计耗时 (`t`) | 阶段耗时 (`dt`) | 当场在用 `cur_rss` | 历史峰值 `max_rss` | 关键内部池容量 / 现象诊断                                       |
| :--------------------- | -------------: | --------------: | -----------------: | -----------------: | :-------------------------------------------------------------- |
| `00_start`             |        `+0 ms` |         `+0 ms` |         **`3 MB`** |             `3 MB` | 进程启动初态                                                    |
| `01_inputs_done`       |      `+188 ms` |       `+188 ms` |        **`76 MB`** |           `117 MB` | 读入源码与清单                                                  |
| `02a_prefetch_done`    |      `+397 ms` |       `+209 ms` |       **`279 MB`** |           `281 MB` | `ParseCache` 一口气塞入 **`208 MB`** 全量函数体语法树           |
| `03b_sigs_done`        |    `+1,049 ms` |       `+650 ms` |       **`310 MB`** |           `314 MB` | 提取模块导出签名（`208 MB` 语法树仍驻留未放）                   |
| `03d_solver_done`      |    `+1,201 ms` |       `+138 ms` |       **`327 MB`** |       **`388 MB`** | 顶着 `208 MB` ZX 函数体语法树叠跑 RX 约束求解                   |
| `03e_compile_done`     |    `+3,206 ms` |     `+2,004 ms` |       **`243 MB`** |       **`407 MB`** | 跨层 12 模块捆绑 `SyntaxChunk` + `172 MB` 未压缩表重叠          |
| **`03f_compact_done`** |    `+3,217 ms` |        `+10 ms` |       **`145 MB`** |           `407 MB` | **全程序 1.15 万模块压缩后完整 IR 仅 `59 MB`！**                |
| `04_prepare_done`      |    `+3,271 ms` |        `+53 ms` |       **`167 MB`** |           `407 MB` | 中端内联 / SROA 完成，常驻底盘依然很轻                          |
| **`05a_facts_done`**   |    `+3,746 ms` |       `+475 ms` |       **`298 MB`** |       **`617 MB`** | **最大元凶：0.48s 内暴冲 `+450 MB` 瞬时洪峰！**                 |
| **`05b_basis_joined`** |    `+3,791 ms` |        `+44 ms` |       **`192 MB`** |           `617 MB` | **仅隔 44 ms 即跌回 `192 MB`（`425 MB` 纯属未回卷瞬时尖峰）**   |
| `05c3_plan_done`       |    `+5,464 ms` |     `+1,673 ms` |       **`310 MB`** |           `617 MB` | 唯一性求解 `prepare_scratch` 整轮不回卷鼓包（持久数据 `62 MB`） |
| `05c_uniqueness_done`  |    `+5,465 ms` |         `+1 ms` |       **`237 MB`** |           `617 MB` | 唯一性工作池释放后立刻回落至 `237 MB`                           |
| `06_types_done`        |    `+5,918 ms` |       `+453 ms` |       **`212 MB`** |           `617 MB` | 类型分片声明提取完成                                            |
| `06b_funcs_done`       |   `+11,032 ms` |     `+5,113 ms` |       **`259 MB`** |           `617 MB` | 全部 6,371 个函数单元生成完成时在用内存仅 `259 MB`              |
| `07_write_done`        |   `+11,477 ms` |       `+445 ms` |       **`171 MB`** |           `617 MB` | 写出磁盘后回落（结束 `09_after_persist` 为 `156 MB`）           |

### 1.2 物理底盘硬账拆解

实测仓库与二进制产物的真实物理体量证明，编译器不存在无法压破 `250 MB` 乃至 `110 MB` 的硬性障碍：

1. **全仓 `.zx` / `.rx` 源码总体积**：`compiler + genz + core + lint + std` 共 `13,685` 个源码文件合计仅 **`22.73 MB`**（`main` 实际可达的 `11,558` 个模块源码约 **`19 MB`**）。
2. **编译器二进制映射与线程栈底盘**：`zxc-bootstrap`（当前 `16.69 MB`：`__TEXT` `16.31 MB`、`__DATA*` `0.97 MB`）按需缺页加载的热代码页 + 数据段 + 12 个工作线程已触碰栈页约 **`14–16 MB`**（随 `MVS-5/6` 与 `BS-1` 消除双套结构体与重复运行时后进一步缩至 **`10–12 MB`**）。
3. **全程序语义表（`59 MB`）的内部拆解**：
    - **真正需要跨模块全局常驻的信息**：全局类型表 + 1.15 万模块路径索引 + `6,224` 个函数的签名与 `40–64 B` 单函数紧凑摘要（借用/`mut`/逃逸/错误集/内联权重 + 微型热纯叶内联镜像），合计仅 **`16–22 MB`**；
    - **无需全局同时常驻的函数体细节**：其余 **`~40 MB`** 全是各个函数的局部表达式表、控制流表与局部符号表——一旦该函数自身完成检查与代码生成，上游调用方根本无需读取其内部指令。
4. **隐藏的 `~70 MB` 通用堆扣留空壳页**：`03f_compact_done` 时 `compact_arena` 仅 `59 MB`、二进制底盘约 `16 MB`，但 `cur_rss` 却高达 `145 MB`。多出的 **`~70 MB`** 源于前端在一次性编译（`resident.request == null`）中将大量短命索引、哈希桶和签名元数据分配在通用多线程分配器（`c_allocator` / `smp_allocator`）上——调用 `free` 后分配器将空闲小块页扣留在线程本地缓存池中**未 `munmap` 退回内核**。

### 1.3 三档极限对比与选型决策

| 档位                       | 架构前提与并发策略                                                                   |            自举主清单（1.15 万模块）峰值 RSS | 普通用户工程峰值 RSS | 编译耗时影响与选型结论                                                                      |
| :------------------------- | :----------------------------------------------------------------------------------- | -------------------------------------------: | -------------------: | :------------------------------------------------------------------------------------------ |
| **第一大阶段（`RSS-1`）**  | 保持“全程序 6,224 个函数体整图常驻”架构不变，12 核满速                               | 先破 **`235–250 MB`**，收官 **`165–190 MB`** |       **`45–60 MB`** | **耗时同步缩短**（消除数万次系统页缺页中断）；**作为第一阶段立即执行**                      |
| **第二大阶段（`RSS-2`）**  | **严格无环 DAG 拓扑波前流式即编即放 + 单函数摘要常驻 + 固定运行时预编译**，12 核满速 |                              **`85–110 MB`** |       **`25–35 MB`** | **耗时显著更快**（几十 MB 热页常驻高速缓存 + 免全局栅栏空等）；**作为第二阶段终局最优目标** |
| ~~窄窗口物理底线（排除）~~ | ~~限 2–4 核极窄并发批次窗口流式运行~~                                                |                               ~~`55–65 MB`~~ |       ~~`18–22 MB`~~ | **会损失多核并发吞吐使编译变慢，明确排除不适用**                                            |

---

## 2. 总体两阶段演进路线

```mermaid
flowchart LR
    Base["当前基线: 617–630 MB<br/>(常驻底盘仅 145–259 MB)"]
    subgraph Stage1["第一大阶段 RSS-1: 整图架构不变 · 削平四大洪峰 + 清空壳页 (12 核零降速)"]
        R1A["RSS-1a: 04->05b 中端并发削峰<br/>按函数回卷 prove/heap + 按层回卷 SCC + 分批即释<br/>(617 MB -> ~407 MB, 该段降至 ~230 MB)"]
        R1B["RSS-1b: 02a->03e 前端三层解耦<br/>扫图只留轻签名 + 按拓扑批流式解析/释放/局部紧凑<br/>(407 MB -> ~310 MB, 该段降至 ~235 MB)"]
        R1C["RSS-1c: 05c 唯一性求解削峰<br/>prepare_scratch 单函数 256KB 回卷 + 收拢 55 个页池<br/>(310 MB -> ~259 MB, 该段降至 ~240 MB)"]
        R1D["RSS-1d: 06b 代码生成尾页收紧<br/>线程保留上限 4MB -> 512KB~1MB (零降速甜点) + 分批刷出<br/>(全程跌破 235–250 MB!)"]
        R1E["RSS-1e: 一次性模式清零通用堆扣留页<br/>短命前端表改走阶段页内存池整块 munmap<br/>(消除 ~70 MB 空壳页 -> 165–190 MB!)"]
        R1A --> R1B --> R1C --> R1D --> R1E
    end
    subgraph Stage2["第二大阶段 RSS-2: 无环 DAG 流式即编即放 + 摘要常驻 (12 核更快 · 冲刺 85–110 MB)"]
        R2A["RSS-2a: 源码按需只读映射/分批流读<br/>替代 20+ MB 全仓源码堆拷贝常驻"]
        R2B["RSS-2b: 40–64B 单函数摘要常驻 (协同 BIR/BS-4)<br/>剥离 ~40 MB 函数体内部指令全局常驻"]
        R2C["RSS-2c: 4.9 万行固定运行时预编译剥离 (协同 BS-1/MVS-5)<br/>消除 160 列 AstState 重复拼装 + 编译器本体瘦身"]
        R2D["RSS-2d: 无栅栏 DAG 拓扑波前流式闭环 (协同 BS-5)<br/>12 核满速批处理『解析->检查->生成->流式写分片->整批回卷』<br/>(终局最优: 自举 85–110 MB / 用户项目 25–35 MB)"]
        R2A --> R2B --> R2C --> R2D
    end
    Base --> Stage1 --> Stage2
```

---

## 3. 第一大阶段（`RSS-1`）：整图架构内削平四大瞬时尖峰与通用堆空壳页（`617 MB` → `240 MB` → `165–190 MB`）

> **阶段定位**：不动“全程序压缩 IR 常驻”大框架、零新语法、12 核并行度只优不降；先通过 `RSS-1a..1d` 把峰值稳稳压回最初的 **`235–250 MB`**，再通过 `RSS-1e` 拿掉通用堆扣留的 `~70 MB` 空壳页，推进至 **`165–190 MB`**。

### 3.1 `RSS-1a`：根治 `04_prepare_done -> 05b_basis_joined` 的 `+450 MB` 最大瞬时洪峰（该段从 `617 MB` 压至 `~225–240 MB`）

- **精确源码病根**：
    1. **8 个大阶段 `page_allocator` Arena 同一时刻并存且延迟到函数出口才释放**：[function_analysis.zig](../packages/genz/src/zx/function_analysis.zig#L140-L157) 后台线程运行 `BasisBuild`（[basis.zig](../packages/genz/src/zx/uniqueness/basis.zig#L31) 独立 `page_allocator` Arena）的同时，主线程在 [function_analysis/generated.zig](../packages/genz/src/zx/function_analysis/generated.zig#L50-L56) 一次性创建 `parts: [7]Part`（7 个独立 `page_allocator` Arena：`Core`/`Static`/`EntryHeap`/`DropSafe`/`Identity`/`Allocates`/`Errors`），顶层 `defer` 导致第 1 批（`Core`/`Static`）已消费完的临时大块在跑第 2 批（`EntryHeap`/`DropSafe`/`Identity`）时一字节未释。
    2. **6,224 次边界与溢出证明在普通只增不减 `ArenaAllocator` 中循环累积不回卷**：[facts/sources/collect.zx](../packages/genz/src/analysis/facts/sources/collect.zx#L68-L96) 在 `0..6,224` 循环内逐函数调用 `prove(...)`（[bounds/prove_engine.zx](../packages/genz/src/analysis/bounds/prove_engine.zx#L105-L180) 构造 `FactIndex`、`facts`、`aliases`、`frames` 搜索栈）；因 `Part.arena` 是不支持循环迭代回卷的 `std.heap.ArenaAllocator`，**6,224 个函数各自用完即弃的几十 KB 证明工作集全数堆死在 `parts[6].arena` 中**（单处制造上百 MB 垃圾页）；同理 [heap/defs.zx](../packages/genz/src/analysis/heap/defs.zx#L39-L47) 对 6,224 个函数一次性全量 `.map` 构造 4 列符号定义表同时常驻于 `parts[2].arena`。
    3. **`BasisWorkflow` 的 `.parallelMap` 每层新起 OS 线程并将所有层 `Visit` 堆入同一不回卷父池**：[flow/solve/run_layer.zx](../packages/genz/src/analysis/uniqueness/flow/solve/run_layer.zx#L44-L51) 与 [apply_layer.zx](../packages/genz/src/analysis/uniqueness/flow/solve/apply_layer.zx#L21-L62) 每层调用 `.parallelMap`（[parallel_map_runtime/emit_run_worker.zx](../packages/genz/src/analysis/parallel_map_runtime/emit_run_worker.zx#L105-L125) 每次 `Thread.spawn` 新建一批 `page_allocator` 池），且各层返回的 `Visit[]` 与旧切片持续追加进 `basis.zig:31` 同一父 `ArenaAllocator` 直至几十层全部结束。
- **第一性原理解决方案**：
    1. **接入单线程可回卷 `zx.Arena` 实现单函数 / 单层迭代级回卷**：将 `Part` 与 `BasisBuild` 的工作分配器切至支持检查点回卷的 `zx.Arena`（[core/src/memory/arena.zig](../packages/core/src/memory/arena.zig)），使 `sources/collect.zx` 每证完 1 个函数仅保留紧凑错误位图 `row`、当场回卷该函数的 `prove_engine` 证明栈（6,224 份累积变为 **1 份几百 KB 原地热页复用**）；`heap/defs.zx` 按需紧凑化或仅对活跃候选函数建表；`apply_layer.zx` 每层合并进 `Rows` 后立即回卷该层临时 `visits` 数组。
    2. **子阶段分批即用即释 + `.parallelMap` 复用全局持久工作窃取池**：在 `collectParts` 中，每批 `Part` 的紧凑布尔/切片结果拷入目标缓冲或下游输入组装完毕后**当场 `deinit()` 释放其临时 Arena**（严禁 7+1 个池子跨批次同场叠峰）；将 `parallel_map_runtime` 底层调度对接全局持久线程池 [core/src/parallel.zig](../packages/core/src/parallel.zig) 并复用线程固定工作池，消除每层 SCC 反复建毁 OS 线程与页池的开销。
- **量化验收线**：`ZXC_PROFILE=1` 下 `04_prepare_done -> 05b_basis_joined` 段 `max_rss` 增量从 `+450 MB`（`617 MB`）压至 **`<= +75 MB`（该段水位 `<= 240 MB`）**，且 `04 -> 05b` 阶段耗时（现 `520 ms`）持平或更快。

### 3.2 `RSS-1b`：根治前端 `02a -> 03d -> 03e` 的“208 MB 语法树死扛 + 求解 + 未压缩表”三层重叠尖峰（从 `407 MB` 压至 `~230–240 MB`）

- **精确源码病根**：
    1. **扫图期过早驻留全量 `208 MB` 函数体语法树并死扛过整个 RX 求解期**：[source_graph.zig](../packages/compiler/src/rx/analysis/project/source_graph.zig#L244-L289) 在依赖发现期把全部可达 ZX 模块的完整函数体语法树一次性解析进 [parse_cache.zig](../packages/compiler/src/zx/modules/parse_cache.zig#L13-L35)（`02a` 即占 `208 MB`，总 RSS `281 MB`）；随后 [constraints.zig](../packages/compiler/src/rx/analysis/project/constraints.zig#L24-L165) 运行 `03d` RX 约束求解时根本不访问 ZX 函数体语法树，却在 `208 MB` 头顶再叠百余 MB 求解临时表冲上 **`388 MB`**。
    2. **跨拓扑层随机 12 模块绑死同一 `SyntaxChunk` + 事后全图一次性压缩**：[parse_cache.zig](../packages/compiler/src/zx/modules/parse_cache.zig#L444) `chunk_limit = 12` 按预取遭遇顺序将不同拓扑深度的 12 个模块绑进同一引用计数 `SyntaxChunk`，只要其中 1 个模块在拓扑尾部未链接，其余 11 个早已编完的模块语法树就无法 `munmap`；同时 `03e` `analyzed.arena` 累积至 **`172 MB`** 后才在 `03f` 压缩为 **`59 MB`**，两者在 `03e` 重叠冲上 **`407 MB`**。
- **第一性原理解决方案**：
    1. **头部导入/签名轻扫描与函数体解析解耦**：`02a` 依赖图发现与 `03b` 签名提取后，在进入 `03d` RX 约束求解前**不驻留 `208 MB` 函数体语法树**（仅保留几 MB 的导出类型/函数签名表；一次性编译模式下要么扫图期只做轻量头部/签名解析，要么在 `03b_sigs_done` 提完签名后立即释放函数体语法块，使 `03d_solver_done` 从 `~110 MB` 底盘起跳而非 `324 MB` 起跳）。
    2. **按 `03e` 拓扑并行窗口对齐 `SyntaxChunk` + 窗口级即时紧凑化（保持满核并行度不缩窄）**：在 [mixed.zig](../packages/compiler/src/rx/analysis/project/mixed.zig#L118-L148) 混合编译阶段，保持足以喂饱 12 核的并行预取窗口（经空闲 A/B 实测选取**零降速**的拓扑批次宽度，严禁设过小窗口拖慢编译），将同一拓扑窗口的模块归入同生命周期语法块——本窗口模块链接写入紧凑 `Program` 列后，**整批语法块与模块局部推导垃圾当场释放**，不再攒出 `172 MB` 未压缩 `analyzed.arena`。
- **量化验收线**：`00_start -> 03f_compact_done` 全程 `max_rss` 从 `407 MB` 压至 **`<= 240 MB`**，且 `infer` 阶段总墙钟（现 `~3.0–3.2s`）不退化。

### 3.3 `RSS-1c`：削平 `05c` 唯一性固定点求解的 `310 MB` 次级鼓包（压至 `~235–245 MB`）

- **精确源码病根**：
    - [uniqueness/root.zig](../packages/genz/src/zx/uniqueness/root.zig#L38-L55) 为 12 个并发 worker 各建 4 个独立 `page_allocator` Arena（48 个）外加 [uniqueness/program/driver.zig](../packages/genz/src/zx/uniqueness/program/driver.zig#L103-L109) 主控 7 个 `page_allocator` Arena（共 **55 个页内存池**）；
    - `Workers.runBatch` 中每个函数跑完只对 `worker.scratch` 做了 `reset(128 KiB)`，而 **`worker.prepare_scratch` 在遇到超大函数体（实测 `parse_json.zx` 单函数 `17.4 MB`、`layout/scan.zx` `12.6 MB`、`scan_function.zx` `6.1 MB`）分配后整轮 6,169 个函数全程不回卷**，导致 12 个线程各自挂着大块高水位物理页多占 `60–75 MB`。
- **第一性原理解决方案**：
    - 在单函数 `prepare` 提取出紧凑 `Bodies.Unit` 后，立即对 `worker.prepare_scratch` 执行与 `worker.scratch` 同级的有界回卷（`retain_with_limit = 256 KiB`，大函数超限页当场归还、常规函数零系统调用复用热页）；同时合并 `driver.zig` 中闲置重叠的 `step_arenas` / `batch_arenas`。
- **量化验收线**：`05c1..05c3` 峰值 `cur_rss`/`max_rss` 从 `310 MB` 压至 **`<= 245 MB`**，`05c` 求解耗时不增加。

### 3.4 `RSS-1d`：收紧 `06b_funcs_done` 代码生成线程闲置保留尾页与批缓冲（压破 `235–250 MB` 关口）

- **精确源码病根**：
    - [backends/zig/modules.zig](../packages/compiler/src/backends/zig/modules.zig#L486-L525) `RenderWorker.step` 对 12 个线程各自设置 `self.scratch.reset(4 << 20)`（光闲置保留上限即可占 `48 MB`，外加 `arenas` `6 MB`），且第 `600` 行 `batch_size = 8192` 将全部 `6,371` 个函数的生成文本与调用边一次性驻留在内存中。
- **第一性原理解决方案（严守零降速 A/B 校验）**：
    - 对 `RenderWorker` 每线程 `scratch.reset` 保留上限做 `{512 KiB, 1 MiB, 2 MiB}` 空闲隔离 A/B 实测（99.9% 普通函数 AST 远小于 `512 KiB`），选取**墙钟耗时零退化且 RSS 最低**的甜点档位（预计省去 `30–36 MB` 闲置尾页）；配合 `BS-2` 分片聚合缓冲按批流式拼入分片缓冲并释放中间切片（批大小同样经 A/B 校验确保 12 核满吞吐零降速）。
- **量化验收线**：合并 `RSS-1a..1d` 后，空闲隔离 `smoke_stage1.py` 全程 `max_rss` **从 `617–630 MB` 正式跌破 `<= 245–250 MB`**，总墙钟耗时较基线净下降或持平。

### 3.5 `RSS-1e`：清零一次性编译模式下通用堆扣留的 `~70 MB` 空壳脏页（从 `~245 MB` 收敛至第 1 档极限 `165–190 MB`）

- **精确源码病根**：
    - [resident/service.zig](../packages/compiler/build/resident/service.zig#L31)、[resident/state.zig](../packages/compiler/build/resident/state.zig#L54-L82) 与 [parse_cache.zig](../packages/compiler/src/zx/modules/parse_cache.zig#L452) 在一次性编译模式（`ZXC_RESIDENT_GENERATOR=0` / `resident.request == null`）下，仍把 `ParseCache` 条目索引、模块表与部分前端结构分配在 `c_allocator` / `smp_allocator` 上；`03f` 调用 `releaseOneShotFrontend()` 逐个 `free` 后，通用分配器将 `~70 MB` 小块页留在进程空闲链表中未退回 OS。
- **第一性原理解决方案**：
    - 保持 `--serve` 驻留守护模式行为不变；在一次性编译模式（`resident.request == null`）下，为前端期（`01 -> 03f`）专设基于 `page_allocator` 的阶段大块池（或线程分片页池），在 `03f_compact_done` 完成 `59 MB` 紧凑 IR 拷贝后**整池一次性 `deinit()` 直接 `munmap` 退回内核**（不仅清掉 `~70 MB` 扣留空壳页，还省去上万次逐对象 `free`/`destroy` 遍历耗时！）。
- **第一大阶段收官验收线**：全冷 `main.pkg.yaml`（`11,558+` 模块）峰值 RSS 压至 **`165–190 MB`**，墙钟耗时较当前基线更快，三阶段自编译逐字节一致。

---

## 4. 第二大阶段（`RSS-2`）：无环图（DAG）流式即编即放 + 单函数摘要常驻（12 核满速冲刺最优极限 `85–110 MB`）

> **阶段定位**：与 [构建提速方案 `BS-1/4/5`](zx_build_speed_architecture_plan.md)、[借用摘要方案 `BIR-0..3`](zx_bir_summary_fastpath_plan.md) 及 [`mut` 统一 24B ABI `MVS-5/6`](zx_mut_mutable_value_semantics_plan.md) 深度合流。利用 zray **模块间严格无环（DAG）** 的语言级先天优势，打破“6,224 个函数体必须全图同时驻留”的传统限制，在 **12 核满载且编译更快** 的前提下把自举峰值 RSS 压入 **`85–110 MB`**（普通用户工程 **`25–35 MB`**）。

### 4.1 `RSS-2a`：源码按需只读映射 / 流式分批读取（省去 `20+ MB` 全仓源码堆拷贝常驻）

- **问题与方案**：当前 `01_inputs_done` 将上万个源码文件读入 `files.text_arena` 堆内存常驻。改为只读虚拟内存映射（`mmap` + `MADV_SEQUENTIAL`/`MADV_FREE` 或按拓扑批次流式缓冲读取）：头部扫描与该拓扑批次编译完成后立即解除映射/复用读缓冲，不再在堆上常驻 `20+ MB` 原始源码副本。

### 4.2 `RSS-2b`：全局仅常驻类型表与 `40–64 B/函数` 紧凑摘要，剥离 `~40 MB` 函数体指令全局常驻（协同 `BIR-0..3` + `BS-4`）

- **问题与方案**：`59 MB` 全程序紧凑 IR 中有 `~40 MB` 是各函数的局部 `ExpressionTable`/`ControlTable`/`SymbolTable`。落地 `BirSummary` + `UnitScanRow`（每函数仅 `40–64 B` 列式摘要：记录参数借用/`mut` 掩码、返回逃逸与堆来源摘要、精确错误集位图、`uses_arena`、`wops` 及 `wops <= 24` 微型纯叶函数的内联镜像）：
    - 跨模块/跨层调用方只需读取被调函数的签名与 `40–64 B` 摘要（`6,224` 个函数合计不足 `1 MB`，连同全局类型表与路径索引共 **`~20–22 MB`**）；
    - 被调函数自身一旦完成检查与代码生成，其局部函数体指令表即可立即释放，彻底解除 `~40 MB` 函数体全局常驻。

### 4.3 `RSS-2c`：4.9 万行固定容器运行时预编译剥离与统一 24B ABI 自瘦身（协同 `BS-1` + `MVS-5/6` + `CZ-4`）

- **问题与方案**：
    1. 将 `packages/genz/src/analysis/` 下与具体业务类型无关的 `49,460L` 固定运行时（`Arena`/分级空闲链表、持久窃取池、SwissTable SIMD 探测内核、切片扩容、`PageRegion`）沉入单次预编译的 `RtShard`，类型相关 `copy/drop/eq/hash` 按 `TypeHash` 去重归入 `GlueShard`——彻底消除每次构建在 160 列 `AstState` 中动态拼装数万个运行时 AST 节点的内存与耗时税；
    2. 结合 `MVS-5/6` 统一 24B 单一所有者容器布局消除双套 `val_*`/`viw_*` 与 `.call`/`.callValue` 转换胶水，将 `zxc-bootstrap` 二进制自身热代码页驻留从 `~15 MB` 压降至 **`~10–12 MB`**。

### 4.4 `RSS-2d`：12 核满速无栅栏 DAG 拓扑波前流式“解析 → 检查 → 生成 → 流式写分片 → 整批回卷”闭环（协同 `BS-5`）

- **问题与方案**：拆除“全图解析完 → 全图分析完 → 全图生成完”三大全局同步栅栏，沿严格无环 DAG 从叶子向根按**零降速高吞吐拓扑批次**（如每批 `256–512` 个就绪函数喂满 12 个持久工作线程，批大小以空闲隔离 A/B 实测**编译耗时最快**为准，绝不采用会导致线程饥饿变慢的窄批次）推进：
    1. 12 个持久 worker 在各自固定复用的 **`2.5–3 MB`** 双缓冲 `zx.Arena`（总计 `~35 MB`）内连续完成本批函数的解析、类型/边界/`mut`/唯一性校验与紧凑 Zig 渲染；
    2. 渲染产出的函数代码直接流式追加写入对应分片 `shard_XX.zig` 的有界写出缓冲（超过阈值即流式刷盘并增量更新 `SimdBlake3`，总写出缓冲封顶 `~15–18 MB`，不再在 `slab_arena` 里同时憋住 `32+ MB` 全程序代码字符串）；
    3. 本批函数的 `40–64 B` 摘要发布至全局只读纪元表后，**本批全部语法树与函数体 IR 当场 `O(1)` 回卷清零**，物理热页直接留给下一拓扑批次复用。
- **第二大阶段终局内存账本与达标线**：
    - 编译器二进制热页 + 12 线程栈：**`~12–14 MB`**
    - 1.15 万模块全局类型表 + 路径索引 + 6,224 函数签名与 `64B` 摘要 + 微型热叶内联表：**`~20–24 MB`**
    - 12 核持久工作线程固定复用流式工作池：**`~32–36 MB`**
    - 分片流式写出有界缓冲与哈希指纹表：**`~15–18 MB`**
    - **终局峰值 RSS 达标线**：12 核满速编译自举主清单（`11,558+` 模块）全冷峰值 RSS **`<= 85–110 MB`**（普通几百模块用户工程 **`<= 25–35 MB`**），且 `zray -> .zig` 全冷墙钟同步压降至 **`<= 3.5s`**！

---

## 5. 执行纪律、并发 `--owns` 切分与防退化校验规范

1. **性能与内存双硬门槛（变慢即否决）**：
    - 每落地一个子项（`RSS-1a`..`RSS-2d`），必须在无后台编译干扰的严格空闲环境下，连续运行 **3 次** `ZXC_PROFILE=1` + `scripts/smoke_stage1.py` 对照基线；
    - **双指标同时达标方可合入**：（a）对应阶段与全局峰值 RSS 实测净下降且历史 RSS 曲线呈下降通道；（b）**编译墙钟耗时持平或净下降**（若任何窗口/缓冲参数调整使编译墙钟变慢，必须立即放弃该缩窄参数并重调，严禁牺牲编译速度换内存）。
2. **与功能波及 `SH-*` 删 Zig 波严格物理隔离**：
    - 所有 `RSS-*` 改造均作为纯粹的独立内存/性能里程碑提交（遵循 `AR-31`），严禁与 `SH-*` 手写 Zig 删除或新语言特性混入同一提交，确保任何耗时/RSS 变化 100% 可精确归因。
3. **并发子执行者严格互斥 `--owns` 建议**：
    - `RSS-1a`：轨道 1 `--owns packages/genz/src/zx/{function_analysis.zig,function_analysis/generated.zig,uniqueness/basis.zig}` + `packages/genz/src/analysis/{facts,bounds,heap}`；轨道 2 `--owns packages/genz/src/analysis/{uniqueness/flow/solve,parallel_map_runtime}`；
    - `RSS-1b` + `RSS-1e`：轨道 1 `--owns packages/compiler/src/zx/{modules/parse_cache.zig,frontend/parse.zig}`；轨道 2 `--owns packages/compiler/src/rx/analysis/project` + `packages/compiler/build/{shared_generation.zig,resident}`；
    - `RSS-1c` + `RSS-1d`：轨道 1 `--owns packages/genz/src/zx/uniqueness/{root.zig,program}`；轨道 2 `--owns packages/compiler/src/backends/zig/modules.zig`；
    - `RSS-2a..2d`：与 `BIR-0..3`、`BS-1/4/5`、`MVS-5/6` 按对应模块互斥轨道合流推进。
4. **零功能与确定性红线**：
    - 全程保证生成产物确定性一致（三阶段 `stage1 == stage2 == stage3` 逐字节相等）、全套所有权/`mut`/边界证明/核心回归套件 100% 通过，且 `scripts/smoke_stage1.py` 历史 RSS 曲线趋势检查长期守住压降成果不回弹。
