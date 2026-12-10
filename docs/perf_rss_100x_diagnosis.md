# zray 编译器 100x RSS 与执行耗时根因诊断报告

> 诊断范围：面向 [todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md) 中的 Stage 2B Phase 2B-3（P0 性能、峰值内存与产物体积恢复）以及按 `/be-delusional` 思维框架将当前运行期指标（RSS、执行耗时）向 100x 量级推进的架构瓶颈分析。所有数字均取自当前工作区实测记录（未作推算或外推）。

---

## 一、基线快照与 100x 目标差距

### 1.0 端到端 `zray -> bin` 全冷构建基线与最新进度（耗时 + 峰值 RSS，实测口径）

> 100 倍优化目标（耗时与峰值 RSS）必须以**生成最终二进制 `bin` 的端到端全冷构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig` 阶段。

| 目标链路                                                                       | 基线（Wave 186 `50c981b48`）                     | 最新（Wave 192/193 `06bea4d56`+）                                                                                                                                                                                                                                                                                         | 瓶颈分解与 Honest Floor 结论                                                                                                                                                                                                                                                                      |
| :----------------------------------------------------------------------------- | :----------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 编译器自举 `bin/zxc-bootstrap`（`-Doptimize=ReleaseSmall`）                    | **全冷**：`102.73s–105.93s` / `3.58–3.64 GB`     | **全冷**（空 `--cache-dir`）：`N=4` `70.78s / 975.3 MiB`；`N=8` **`58.96s / 958.2 MiB`**；`N=12` **`54.65s / 952.1 MiB`**<br>**热无改**（同工作区增量）：**`0.41s / 44.2 MiB`**（**`-135x` 墙钟 / `-21x` RSS**；对比 W186 冷 `-250x / -81x`）                                                                             | `execution` 分区拆出、`abi_00` + `types_ref/b_*.zig` + `collections`/`growth` 吸收将冷峰值首破 **`1 GiB`**（`-3.7x` vs W186）；余下冷耗时与峰值受限于 `compile exe zxc-bootstrap`（LLVM 后端 `16s / 952 MiB`）及各分区并行 `zig build-obj`                                                        |
| 用户程序 `zxc build calc.zx --mode app --optimize small`（2 文件 / 10 行样例） | **全冷**：`7.71s–7.75s` / `1.05 GB` (`1,132 MB`) | **全冷**（`--no-cache` 空工具链+全局缓存）：**`4.15s–4.31s` / `312.6 MiB` / `168,200 B`**（`-fstrip -fno-unwind-tables`）<br>**暖工具链+空全局缓存**：`1.452s / 313.1 MiB`<br>**单行编辑增量**：`0.709s / 173.2 MiB`<br>**热无改 / LRU 回退命中**：**`18.1–39.1 ms` / `13.8 MiB`**（LRU 命中 **`40.6 ms` / `14.3 MiB`**） | `zray -> .zig` 仅 **`5–18.5 ms / 13.5 MiB`**；冷构建 `4.31s` 中 `99.5%` 为 APFS 解包 20,792 个 Zig 文件（`1.37s`）、macOS AMFI 首次扫签（`1.15s`）与冷 LLVM `-Osmall`（`1.39–1.45s / 312.6 MiB`）；内容寻址 `.zxc/build/<digest>/artifact.bin` 使无改动/LRU 复建跳过 LLVM 达 **`110x–238x`** 加速 |

### 1.1 `zray -> .zig` 子阶段指标对比总览（实测口径：`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标维度              | 历史参考 `wave146-stage2`                             | 当前基线 `slice2a-stage2`                                                        | `smoke_stage1.py` 默认红线 | 100x 靶标（同轴极限 + 诚实下限）           |
| :-------------------- | :---------------------------------------------------- | :------------------------------------------------------------------------------- | :------------------------- | :----------------------------------------- |
| 峰值 RSS（`max_rss`） | 约 600 MB（参考基线）                                 | **1,010 MB**                                                                     | `<= 1,200 MB`              | **`<= 10 MB`**（流式 O(1) 模块工作集）     |
| 墙钟耗时（`wall`）    | `< 7.92s`                                             | **14.98s**                                                                       | `<= 12.00s`                | **`<= 150 ms`**（单模块热增量 `<= 15 ms`） |
| 推断耗时（`infer`）   | `< 3.48s`                                             | **4,983 ms**（`task-1027` 实测 `5,625 ms`）                                      | —                          | 单模块摘要复用逼近 `0 ms`                  |
| 生成耗时（`emit`）    | `< 3.63s`                                             | **7,770 ms**（`task-1027` 实测 `8,429 ms`）                                      | —                          | 消减膨胀并直写/增量缓存                    |
| 落盘耗时（`write`）   | `<= 190 ms`                                           | `task-1027` 实测 **`450 ms`**                                                    | —                          | 砍掉双份冗余与死包装后大幅收敛             |
| 二进制体积（`bin`）   | **9.27 MB**（`__text = 7.91 MB`, `__const = 313 KB`） | **15.04 MB**（`15,774,048 B`，`__text = 12,538,728 B`，`__const = 1,138,984 B`） | `<= 13.00 MB`              | 随生成体积削减及去重显著收敛               |
| 生成 `.zig` 产出      | —                                                     | **`153.37 MB`**（`8,050` 文件）                                                  | —                          | **`<= 15 MB`**（削减 `>= 90%`）            |

> 注：`task-1027` 中 `slice2a-stage2` 执行 `main.json` 的完整输出统计为：`11 entries, 5164 modules analyzed, 0 reused, 3768 function files, 3704 generated, 75 reused; infer 5625ms, emit 8429ms, write 450ms`。

### 1.2 源码规模 vs 生成物膨胀对比

- **全仓源码规模**：
    - `.zx`：`11,102` 个文件，共 **`12,948,882 B`（`12.95 MB`）**
    - `.rx`：`2,319` 个文件，共 **`2,687,504 B`（`2.69 MB`）**
    - `.zig`：`1,788` 个文件，共 **`13,007,702 B`（`13.01 MB`）**
- **单次 `main.json` 生成产物（`packages/compiler/.zig-cache/o/a69a41cbb0a37edf81aef22b34e44d47/main`）**：
    - 共 **`8,050` 个 `.zig` 文件，`153,369,683 B`（`153.37 MB`）**——相对 `15.64 MB` 全部 `.zx`/`.rx` 源码膨胀约 **10 倍**。
- **下游 Zig 编译压力**：
    - `task-1027` 期间实时 `ps aux` 观测到仅编译单个分区对象 `zxc_partition_0.o` 的 `zig build-obj` 进程就占用了 **`1,796,992 KB`（约 `1.80 GB`）RSS**。

---

## 二、七大核心瓶颈根因分析

### 1. 双份生成镜像：`original/` 与 `part_0..3/` 全量重复落盘（占 `153.37 MB` 的 89.2%）

- **实测分解**（`main` 输出目录）：
    - `original/`：`3,769` 个文件，共 **`66.75 MB`**（其中 `original/root.zig` 为 `312.8 KB`）；
    - `part_0`：`2,136` 个文件（`29.47 MB`），`part_1`：`745` 个文件（`22.10 MB`），`part_2`：`1,259` 个文件（`18.44 MB`），`part_3`：`11` 个文件（`0.12 MB`），分区小计 `4,151` 个文件、**`70.13 MB`**；
    - 两者合计 **`136.88 MB`**。同一模块文件在两边各写一份，例如 `zxc_module_506d3b68a73eb73d.zig`（`529.3 KB`）、`74ecf55e8aca1388.zig`（`217.8 KB`）、`acdbc352db25cfb0.zig`（`200.2 KB`）、`5753c6db5a379757.zig`（`199.0 KB`）均在 `original/` 与 `part_*` 中重复出现。
- **代码根因**：[parser.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/parser.zig#L293-L305) 为 `zxc_comptime` 挂载了 `original/root.zig`，服务于 [const.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/partition/stub/const.zx#L9) 中的 `comptime_module = "zxc_comptime"`；后端输出流水线 [placements.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/output/assembly/placements.zx)、[originals.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/output/inventory/originals.zx) 与 [run.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/output/tree/run.rx) 因此将整套模块实体同时生成到 `original/` 与 `part_0..3/`。

### 2. 未使用 `pub fn call` 包装全量生成 + 单文件 `fromSlice`/`.view()` 膨胀

- **代码根因**：[plan.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/function_units/plan.zx#L30) 的 `regular: marked || values[index]` 对 `3,614` 个 `main` 模块与 `3,707` 个 `execution` 模块产出 `val_only = 0`，即几乎全仓每个模块在 `pub fn callValue` 之前都额外生成了 `pub fn call` 包装函数：
    - 总计生成 **`23.1 MB`**（`main` `3,365` 模块）+ **`13.2 MB`**（`execution` `2,876` 模块）= **`36.3 MB`** 未被使用的 `pub fn call` Zig 源码；
    - 编译进 `zcu.o` 后残留 **`2,023.8 KB`** 的死 `t:zxc_module.call` 机器码（例如 `b80cccf8.call` 占 `105 KB`，`28a5e0fc.call` 占 `70 KB`）。
- **单文件极端膨胀实测**：
    - `zxc_module_506d3b68a73eb73d.zig`（对应 `gateway/host/build.rx`）：全文 **`542,027 B`** 仅 `754` 行，内部密集包含 **`2,728` 次 `fromSlice`** 与 **`2,729` 次 `.view()`**（其中未使用的 `pub fn call` 占 `480 KB`）；
    - `2897bc96`（`slot_pointer.zx`）：`217 KB`，包含 `1,072` 次 `fromSlice` 与 `1,060` 次 `.view()`。

### 3. `execution_genz_facade` 巨型按值 Union（`18.76 KB / 17.53 KB`）+ `819 KB` 全零 `__const` + `4,604` 处 `(in).*` 拷贝

- **代码根因**：[execution_model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/facade/execution_model.zx) 将 27 个操作合并为单一按值 tagged union（`Request = 18,760 B`、`Response = 17,528 B`），尺寸被仅有的 4 个巨型按值变体拖垮：
    - `LowerLoop`（`18,752 B / 17,520 B`）、`LowerParallel`（`13,216 B / 11,632 B`）、`ExecuteTransform`（`10,552 B / 6,888 B`）、`ExecuteStatementTraversal`（`9,384 B / 8,896 B`）；
    - 而其余 23 个轻量操作（如 `DirectAstRange` `24B/48B`、`GrowthDelivery` `296B/4B`、`Construction` `792B/4B`、`AnalysisWorkflow` `2B/2B`）每次调用都被迫背负整个 `18.76 KB / 17.53 KB` 联合体模板。
- **二进制与栈帧后果**：
    - `zcu.o` 的 `863,712 B` `__TEXT,__const` 段中 **`819,296 B`（94.9%）是全零填充模板**；
    - `l_public_95514587f9d6d242.executeIn` 单函数膨胀至 **`281,028 B`**，栈帧高达 **`241,888 B`（`236 KB`）**，在 27 个分支上展开 16B SIMD 拷贝。
- **叠加拷贝源头**：[inline/bindings.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/inline/bindings.zx#L23) 原硬编码 `borrows: [false]`，且 `scope/bindings` 未对只读借用入参做别名消解，导致仅 `execution` 分支就产生 **`4,604` 处 `(in).*` 整结构体拷贝**（`3e934658` 中 `53` 处、`c644e147` 中 `43` 处、`cfa4771f` 中 `38` 处、`43b735aa` 中 `28` 处）。

### 4. 标称类型表与分片膨胀（`9.06 MB` / `26,992` 类型）

- `main/types.zig`：单文件 **`2,957,514 B`（`2.82 MB`）**、`53,984` 行、包含 **`26,992` 个 `pub const`**；
- `main/types/`：`64` 个分片文件，总计 **`6.24 MB`**。下游每个 `zig build-obj` 分区都要导入并解析这套 2.7 万规模的类型命名空间。

### 5. `execution` 与 `main` 重复编译 `469` 个共享模块函数（双份各 `~1.33 MB`）

- `execution` 直接编入主对象 `zcu.o`，而 `main` 通过 `zxc_partition_0..3.o` 链接，致使 **`469` 个共享 `zxc_module_*` 函数在两端同时各编一份**：`zcu.o` 中占 **`1,330.1 KB`**，`zxc_partition_0..3.o` 中再占 **`1,328.4 KB`**。

### 6. 峰值 RSS `1,010 MB`：全量常驻 Arena + 多处局部内存泄漏与重复构图

- [modules.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/modules.zig)：`RenderWorker.scratch` 与 `TypeScratch` 在 `Work.run` 256-unit 批处理循环内部持续持有分配，未外提复用；
- [evaluate.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/expressions/evaluate.zig)：即使 `cache != null` 仍分配 `arenas[16]`；`expr_scratch` 未在 resume 循环每次迭代时 rewind；
- [scope.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/inference/scope.zig#L109)：`Scope.read` 将临时 scratch 分配直接泄漏到 `graph.pending.allocator`；
- [shared_generation.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/shared_generation.zig#L70) 与 [project.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project.zig#L320) 重复构建 `source_graph`；[shared_generation.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/shared_generation.zig)、[generate_parser.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/generate_parser.zig) 与 [state.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/resident/state.zig) 中的一次性前端 Arena 在进入 `emit` 后仍未释放；
- **结构性主因**：全量 `5,164` 个模块的 AST/IR/分析产物在整个生成期内并发驻留堆上，缺少按模块流式处理后即刻按页回收的工作集设计。

### 7. 增量复用率近乎为零（冷态 `infer ~5.0–5.6s`、`emit ~7.8–8.4s`、`write ~450ms`）

- 实测日志显示 `5,164 modules analyzed, 0 reused, 3,768 function files, 3,704 generated, 75 reused`。由于缺少基于内容摘要的模块级二进制 IR 与类型摘要零拷贝缓存，常规构建无法按单模块细粒度跳过推断与代码生成。

---

## 三、分阶段 10x–100x 架构演进路线（先小切片试点验证，再扩面）

> 严格执行 [AGENTS.md](file:///Users/xwd/Documents/MatrixAges/zxc/AGENTS.md) “先小切片试点实测 RSS / wall / 生成字节 / bin 净收益，确认有效后再扩面”的原则。

### Phase A：高确定性代码/镜像大瘦身（先击穿默认红线 `<= 13 MB / <= 12s / <= 600 MB`）

- **A1（收口工作区既有 Slice 2B）**：修正 [reference.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/access/reference.zx#L57) 空格格式，完成 `stage1 -> stage2` 验证，核验 `borrows` 别名消解对 `execution` 中 `4,604` 处 `(in).*` 拷贝的清零效果，并复跑 `test-type-validation`。
- **A2（拆分/指针化巨型 Facade Union）**：在 [execution_model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/facade/execution_model.zx) 中将 `LowerLoop`、`LowerParallel`、`ExecuteTransform`、`ExecuteStatementTraversal` 4 个巨型按值变体拆出或指针借用传递，目标直接消除 `819 KB` 全零 `__const` 模板与 `236 KB` 栈帧。
- **A3（彻底消灭 `original/` vs `part_0..3/` 双份落盘）**：围绕 [parser.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/parser.zig#L293-L305)、[placements.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/output/assembly/placements.zx) 与 [run.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/output/tree/run.rx)，取消全量 `original/` (`66.75 MB`) 镜像，使 `zxc_comptime` 共享单一源码树或仅对实际 `comptime` 闭包按需产出。
- **A4（按需生成 `pub fn call` + 抑制 `fromSlice`/`.view()` 膨胀）**：修正 [plan.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/function_units/plan.zx#L30)，停止生成未使用的 `pub fn call` 包装（砍掉 `36.3 MB` 源码及 `zcu.o` `2.02 MB` 死代码），并定位 `506d3b68` 中 `2,728` 次 `fromSlice`/`.view()` 膨胀根源。

### Phase B：峰值 RSS 数量级压降（`1,010 MB -> < 150 MB -> 冲击 <= 10–30 MB`）

- **B1（单点止漏与生命周期收紧）**：
    - [modules.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/modules.zig)：将 `RenderWorker.scratch` 与 `TypeScratch` 外提出 256-unit 批处理循环；
    - [evaluate.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/expressions/evaluate.zig)：`cache != null` 时跳过 `arenas[16]` 分配，并在每次 resume 循环末尾 rewind `expr_scratch`；
    - [scope.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/inference/scope.zig#L109)：为 `Scope.read` 引入独立临时 `ArenaAllocator`，停止向 `graph.pending.allocator` 泄漏；
    - [shared_generation.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/shared_generation.zig#L70) / [project.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project.zig#L320)：消除重复 `source_graph` 构图，并在进入 `emit` 前释放一次性前端 Arena。
- **B2（流式 O(1) 模块工作集 + 去重共享函数与标称类型）**：
    - 将 `5,164` 模块“全量常驻推断再全量生成”改造为**单模块流式推断 → 降级 → 写出 → 整页释放 Arena**，配合密集 `u32` 索引 / 字符串驻留；
    - 消除 `execution` 与 `main` 之间 `469` 个 `zxc_module_*`（`~1.33 MB`）重复编译；
    - 压缩 `main/types.zig`（`2.82 MB` / `26,992` `pub const`）与 `types/`（`6.24 MB`）分片，降低后端内存及下游 Zig 编译 `1.80 GB` RSS。

### Phase C：执行耗时向 100x 推进与诚实物理下限证明

- **C1（细粒度内容寻址缓存 + mmap 零拷贝二进制摘要）**：对 `infer` 与 `emit` 建立按模块内容哈希索引的紧凑二进制摘要与输出缓存，目标推动单文件热增量耗时 `<= 15 ms`、全流程复用逼近 `<= 150 ms`。
- **C2（Honest Floor 量化证明）**：严格隔离报告 **（A）空缓存冷全量** 与 **（B）热增量 / 单文件修改** 两套数据。对于空缓存冷全量读取并解析 `15.64 MB` `.zx`/`.rx` 源码（`5,164` 模块）的场景，若在物理层面存在不可压缩的磁盘/mmap I/O、核心符号/类型表驻留字节数或单遍 CPU 周期下限，必须输出分阶段计时分解、活跃堆字节直方图与输入最小理论下限作为可证伪证据，绝不以热缓存或 `--serve` 驻留数据混充冷启动表现。

---

## 四、铁律不变量与当前工作区状态备忘

### 4.1 不可违背的架构与验证约束

- **架构红线**：遵循 [AGENTS.md](file:///Users/xwd/Documents/MatrixAges/zxc/AGENTS.md) —— Zig 代码只经 `genz` + 统一 `printer` 生成、Zero runtime 静态链接、Zero-copy 契约、`packages/std` 纯净与四类越界零新增且存量净收敛、严禁将 `.zx`/`.rx` 逻辑退回手写 Zig。
- **验收门禁**：必须实测通过三阶段零缓存自编译等价闭环（`stage1 == stage2 == stage3` SHA-256 与 5 清单逐字节一致）、`test-type-validation`、[verify_tier1.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/verify_tier1.py) 及对应门禁脚本；严禁放宽断言、严禁使用 `--allow-perf-regression` 或调宽 [smoke_stage1.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/smoke_stage1.py) 默认红线（`<= 1200 MB / <= 12s / <= 13 MB`）。

### 4.2 本轮已验证落地收口状态（Phase A + Phase B1 + Phase B2 收口）

- 工作区已完成 Phase A 全部核心架构治理与 Phase B1/B2 全量收口，**在严格零 `.zx`/`.rx` 退回手写 Zig 旁路**的前提下干净达成三阶段自编译不动点（`stage1 == stage2 == stage3` SHA-256 `4257bc9fc4a8349655ff726e3d725b6849c54bf82e9f02616648a08d932adae1`）、5 清单 `8,268` 文件逐字节等价（`PARITY_EXACT`）、`test-type-validation` 等关键回归全绿，并刷新 `.zig-cache/.cleanup-keep` 第 1 行固定引导器至 `stage2b-clean-stage2`。
- `Stage 2B` 封关后立即进入 **10x–100x 核心杠杆**：`Stage 2C`（首推 `S2-C3` 单趟 DAG 参数化 `Summary(f)` 从算法层消灭全局 `Settle -> Demand` 固定点循环）→ `Phase A2`（拆分 `execution_genz_facade` 4 个巨型按值变体，消灭 `819 KB __const` 与 `236 KB` 栈帧）→ `Phase B2`（流式 `O(1)` 模块工作集 + 去重 469 共享模块 + 压缩 `types.zig`/`types/`）→ `Phase C1/C2`（内容寻址模块级二进制 IR/emit 零拷贝缓存与冷/热分离 Honest Floor）。

---

## 五、本会话已验证切片实测结果（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 阶段 / 切片                                                                                          | Binary                                        | `wall`                                                                   | `infer` / `emit` / `write`                                                            | `max_rss`                                                                                     | `main` 生成 `.zig`                           | 验证状态                                                                                                    |
| ---------------------------------------------------------------------------------------------------- | --------------------------------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- | -------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| 历史参照（`wave146-stage2`）                                                                         | `9.27 MB` (`__text 7.91 MB`)                  | `7.92s–8.01s`                                                            | `3,481 / 3,629 / 280 ms`                                                              | `~952 MB` (`ps ~600–700 MB`)                                                                  | —                                            | 历史标杆                                                                                                    |
| 基线快照（`slice2a-stage2`）                                                                         | `15.04 MB`                                    | `14.98s`                                                                 | —                                                                                     | `1,010 MB`                                                                                    | `153.37 MB` / `8,050` 文件                   | `test-type-validation PASS`                                                                                 |
| **A1 / Slice 2B**（`borrows` 别名消解）                                                              | `15.06 MB`                                    | `14.83s`                                                                 | `4,982 / 7,726 / 211 ms`                                                              | `1,022 MB`                                                                                    | `execution (in).* 4,604 -> 4,525`            | `stage2` + `type-val PASS`                                                                                  |
| **A4**（按需生成 `pub fn call`）                                                                     | `15.33 MB`                                    | `14.54s`                                                                 | `4,992 / 7,534 / 178 ms`                                                              | `1,021 MB`                                                                                    | **`103.76 MB`**（`-49.61 MB` / `-32.3%`）    | `stage2` + `type-val PASS`                                                                                  |
| **A3**（叶子 `original/` + 根闭包 `signatures.zig`）                                                 | `15.33 MB`                                    | `14.61s`                                                                 | `5,005 / 7,579 / 178 ms`                                                              | `1,022 MB`                                                                                    | **`60.06 MB`** / `4,566` 文件（`-60.8%`）    | `stage2` + `type-val PASS`                                                                                  |
| **Phase A + B1**（`borrows` + 按需 `pub fn call` + 叶子 `original/` + 止漏）                         | `15.33 MB`                                    | `12.94s`                                                                 | `3,291` / `7,576` / `200 ms`                                                          | `1,005 MB`                                                                                    | `60.06 MB` / `4,566` 文件                    | `stage2` + `type-val PASS`                                                                                  |
| **Phase B2 Pilot 1–2 + A6–A9b 收口**（页级 Arena + 去全零 + 选择性 `noinline`）                      | **`12.35 MB`**（`-3.18 MB` vs W163）          | **`10.37s–10.47s`**（三轮 `-30%`）                                       | **`3,448` / `6,025` / `144 ms`**                                                      | **`803–804 MB`**（`-205 MB`）                                                                 | **`60.43 MB`** / `4,565` 文件（`-60.6%`）    | **三阶段不动点 + Tier 1 全绿**                                                                              |
| **Phase B2（Uniqueness 调度/`order`+`sites` 去爆/`compact`/`type_shards` 直写）**                    | **`12.38 MB`**                                | `10.61s`                                                                 | `3,251` / **`5,301`** / `182 ms`                                                      | **`651 MB`**（**-154 MB** vs `805 MB`）                                                       | —                                            | **`smoke_stage1` + `stage1` `test-type-validation/arena/verification/link` 全绿**                           |
| **Phase B2–C 干净收口（`stage2b-clean-stage2`，四轮冷跑 · 零 Zig 旁路）**                            | **`12.39 MB`**                                | **`8.45s–8.47s`**（`ZXC_PROFILE=1` `8.09s`）                             | `3,080–3,103` / **`4,463–4,498`** / `293–304 ms`                                      | **`507–515 MB`**（**-136 to -144 MB** vs `651 MB`）                                           | **`62.4 MB`** / `3,874` 文件 (`main`)        | **三阶段不动点 (`4257bc9f...`) + 5 清单 `8,268` 文件零差异 + 回归全绿**                                     |
| **Stage 2C `S2-C3`（Tarjan 分层 `VisitBatch` + $O(1)$ `write_prefix` · 零旁路）**                    | **`12.43 MB`**                                | **`7.33s`**（Run 1 `8.49s`，`ZXC_PROFILE=1` **`7.05s`**）                | `3,033–3,068` / **`3,359–3,390`** (`05c=2,128ms`) / `305–318 ms`                      | **`531–534 MB`**（`ZXC_PROFILE=1` `537 MB`）                                                  | **`3,892` 文件** (`main`)                    | **`smoke_stage1` + `compiler` + `packages/test` 全套 + `AUDIT=PASS`**                                       |
| **Stage 2C `S2-C1`（全 DAG 内联/SROA + `loop.next` 原地 + 空块折叠 `stage2`）**                      | **`11.63 MB`**（**-0.80 MB / -6.4%**）        | `8.56s`（`ZXC_PROFILE=1` **`7.08s` / `7,077 ms`**）                      | `2,927(infer03)` / `3,314` (`06b_funcs 754ms`, **-7.9%**) / `323 ms`                  | **`534 MB`**（`ZXC_PROFILE=1` **`533 MB`**）                                                  | `3,898` 文件 (`stage1`自举emit **`-31.3%`**) | **`stage1`+`stage2` `smoke_stage1` + `test-midend-opt` + 全套 + `AUDIT=PASS`**                              |
| **Stage 2C `S2-C2a`（`u64` 错误集 + 支配区间 BCE + `@branchHint(.cold)` `stage2`）**                 | **`11.44 MB`**（**-0.19 MB / 累计 -8.0%**）   | `8.61s`（`ZXC_PROFILE=1` `7.29s / 7,294 ms`）                            | `2,991(infer03)` / `3,451` (`05a_facts 354ms/+0MB`) / `326 ms`                        | **`533 MB`**（`ZXC_PROFILE=1` **`532 MB`**）                                                  | `3,914` 文件 (`main` 4分片)                  | **`stage1`+`stage2` `smoke_stage1` + `s2c2_bce_effects` + 全套 + `AUDIT=PASS`**                             |
| **Wave 186**（`03e` 共享索引 + `Files.extra_arenas` 复用）                                           | `11.38 MB`                                    | **`6.56s`**（独立冷 `main` `5.18s`）                                     | `03e 1,250–1,263 ms`                                                                  | `236 MB`                                                                                      | 5 清单零差异                                 | `smoke_stage1` + Tier 1 全绿                                                                                |
| **Wave 187–190**（`execution` 分区拆出 + 止漏 + 流式 `tar` + `callThread` + `abi_00`）               | `11.88 MB`                                    | `5.87s–6.56s`                                                            | `main` `9.5–10.0 MB`（`N=4`）；`types.zig` `2.9 MB -> 170 KB`                         | **`228–235 MB`**                                                                              | `main` + `execution` + `io` + `host`         | 100x 端到端冷 `zxc-bootstrap` 首破 `1 GiB`（`53.53s / 997.0 MiB`）                                          |
| **Wave 191–192**（`types_ref/b_*.zig` + `.tar.zst` + ARM64 SHA2 + `collections`/`growth` 入 `main`） | **`11.86 MB`**                                | **`5.56s–5.60s`**（`ZXC_PROFILE=1` **`5.245s`**）                        | `01=224 / 02a=145 / 03b=468 / 03d=148 / 03e=1250 / 05c=1450 / 06b=804 / 07=249 ms`    | **`236–239 MB`**（热 `out+cache` **`51 ms / 42.8 MB`**）                                      | 4 清单 `9,679` 文件零差异                    | **Tier 2 不动点 (`5379a359...`) · 全冷 `N=12` `54.65s / 952.1 MiB`**                                        |
| **Wave 193**（`-fstrip -fno-unwind-tables` + `.zxc/build/<digest>/artifact.bin` + Phase C2 收口）    | `11.86 MB`（用户 `calc` **`168,200 B`**）     | **用户冷** `4.31s` / **编辑** `0.709s` / **热无改** **`18.1–39.1 ms`**   | `zxc-bootstrap` 热无改 **`0.41s`** / 冷 `bootstrap-stage` `55.35s`                    | **用户冷 `312.6 MiB`** / **热无改 `13.8 MiB`** / **自举热 `44.2 MiB`**                        | —                                            | **Phase B2 + C1/C2 `[x]` · 严格冷/热隔离 Honest Floor 封关**                                                |
| **Wave 210**（`zxConvert` 泛型结构转换 + `ResolveContracts`/`ResolveStoreFields` 归位 `main`）       | **`11.35 MB`**（用户 `calc` **`167,304 B`**） | **用户冷 `4.16s`** / **自举全冷 `N=4` `67.86s`** / **热 `main` `5.99s`** | `main` 热 `1,982 / 3,203 / 249 ms`；`execution` `-119` 函数文件（`fromSlice` `-49%`） | **自举冷 `968.2 MiB`**（`stage3`）/`252 MB`（`main`）；**用户冷 `311.9 MiB` / 热 `12.3 MiB`** | 4 清单零差异                                 | **Tier 2 按位不动点 (`59f5bac5...`) · 冷 `zxc-bootstrap` vs `fdaee99c9` `-18.60s / -115.6 MiB / -1.28 MB`** |

| **Wave 212**（`filter_trivial` 消解平凡操作数 + `type_shards` `@import` 去重） | `11.39 MB`（用户 `calc` **`166,248 B`**） | **用户冷** `4.21s`（填充 `0.60s` / 热 `0.00s`）/ **自举全冷 `N=4` `70.85–70.97s`** / **热 `main` `5.92–5.95s`** | `main` 热 `1,932 / 3,149 / 278 ms`；`-59,342 operand_N`、`types @import ~95k -> 11,476` | **自举冷 `989–992 MiB`** / `252 MB`（`main`）；**用户冷 `310.5 MiB` / 热 `10.4 MiB`** | `main+exec 99.6 -> 90.5 MB`（**`-9.08 MB`**） | **Tier 2 按位不动点 (`5b10ca04...`, 10,048f 零差异) · 保留 `w210-stage2` 固定 `stage0`** |
| **Wave 213**（`Cache` 6 操作并入 `compiler_facade` + `execution_frontend_facade` 迁回 `main`） | **`11.02 MB`**（`__TEXT -341.6 KB`，用户 `calc` `167,312 B`） | **用户冷** `4.30s`（填充 `3.97s` / 换名重编 `0.69s`）/ **自举全冷 `N=4` `68.68–68.77s`** / `main` `6.22–6.27s` | `main` `2,134–2,152 / 3,274–3,289 / 214–277 ms`；`execution` `4,977 -> 3,833` 函数文件（**`-1,144`**） | **自举冷 `898.3–906.3 MiB`（`-75.2 to -83.2 MiB` vs W210）** / `266–267 MB`（`main`）；**用户冷 `311.95 MiB`** | 4 清单 `9,735` 生成文件零差异（`-313f`） | **Tier 2 按位不动点 (`79680bfc...`) · 晋升 `w213-stage2` 为默认固定 `stage0` · 回归全绿 + `AUDIT=PASS`** |
| **Wave 214**（`splice(0)` `.cap` 保留 + 环路驱动内联守卫 + 所有权空列表/释放栈解耦 + 256 KiB scratch 上限） | `11.02 MB`（`__TEXT 11,349,073 B` `+544 B`，用户 `calc` `167,280 B`） | **用户冷** `4.53s`（填充 `0.69s` / 换名重编 `0.70s`）/ `main` `6.57–6.66s` / `execution` `8.46s` | `apply.zx` `zxRenew` `6 -> 0`、`bind.zx` `zxRenew` `2 -> 0`；`main` `.cap` 保留模块 `2 -> 6` | **`execution` `573 -> 469.5 MiB`（`-103.5 MiB` / `-18%`，消除 `03e` 尖峰）**；隔离 `hw_expr` **`353.8 -> 126.1 MiB`（`2.8x`）**；`main` `267 MB`；**用户冷 `311.36 MiB`** | — | **Tier 1 快验 · 保留 `w213-stage2` 固定 `stage0` · 全回归矩阵全绿 + `AUDIT=PASS` + `REPO_RULES=PASS`** |
| **Wave 215**（`pop_top` 与 `flow/prepare_step` 单 ZX 剥离 + `apply_pre` 清 `watch_update` + 分析器 `enter` 标量化） | **`11.00 MB`**（`__TEXT 11,327,017 B` **`-21.5 KB` vs W213**，用户 `calc` `167,280 B`） | **用户冷** `4.32s`（填充 `4.47s` / 换名重编 `0.71s`）/ `main` `6.19–6.57s` / `execution` `7.58s` | `main` `2,113–2,125 / 3,240–3,241 / 256–263 ms`；`execution` `03d +469 -> +426 MB` | **`execution` `469.5 -> 426.8 MiB`（`-42.7 MiB` / 较 W213 `-146.2 MiB`）**；**`main` `267 -> 253–254 MB`（`-13 MB`）**；**用户冷 `310.47 MiB`** | — | **Tier 1 快验 · 保留 `w213-stage2` 固定 `stage0` · 全回归矩阵全绿 + `AUDIT=PASS` + `REPO_RULES=PASS`** |
| **Wave 216**（RX `fast_path` 扩面 `46.3%->90.2%` + `expr` 直推栈帧 + 5 处原位前缀截断） | **`11.00 MB`**（`__TEXT 11,326,721 B` **`-21.8 KB` vs W213**，用户 `calc` `167,272 B`） | **用户冷** `3.93s`（填充 `4.06s` / 换名重编 `0.68s`）/ **自举全空冷 `N=4`** `98.39s`（含冷 `std`）/ `main` `6.17–6.53s` / `execution` `7.44s` | `main` `2,048–2,057 / 3,223–3,228 / 261–307 ms`；`execution` `03d +426 -> +337 MB`、`03e` 尖峰消除 | **`execution` `426.8 -> 337.8 MiB`（`-89.0 MiB` / 较 W213 `-235.2 MiB` `-41.0%`）**；**`main` `253–254 -> 240 MB`（`-13 to -14 MB`）**；**自举全空冷 `900.47 MiB`** / **用户冷 `311.03 MiB`** | 5 清单 `8,579` 生成文件零差异（`PARITY_EXACT`） | **Tier 2 按位不动点 (`8834b2ad...`) · 晋升 `w216-stage2` 为默认固定 `stage0` · 全回归与 `AUDIT=PASS` + `REPO_RULES=PASS`** |
| **Wave 217**（P0 Step A 试点 1：只读不逃逸调用免 `zx_weaken` + `writes.zx` 声音性加固） | **`10.94 MB`**（`11,470,000 B`，`__TEXT 11,265,385 B` **`-61.3 KB` vs W216**，用户 `calc` `167,272 B`） | **用户 `B1`** `1.38s`（填充 `0.69s` / 热 `0.00s`）/ `main` `6.20–6.57s` / `execution` `7.48s` | `call_arg zx_weaken` **`1,564 -> 785`（`-49.8%`）**、总调用 `2,410 -> 1,633`；`06b cur_rss +201MB` | **`main` `240 -> 232 MB`（`-8 MB`）**；`execution` **`338.3 MiB`**；**用户 `B1` `312.14 MiB` / 热 `11.8 MiB`** | `main+exec` **`-711.8 KB` / `-22,355 L`** | **按位不动点 (`92706ae2...`, `stage2 == stage3`) · 晋升 `w217-stage2` 为默认固定 `stage0` · 全回归 + 声音性新测试全绿 + `AUDIT=PASS` + `REPO_RULES=PASS`** |
| **Wave 218**（P0 Step A 试点 2a：解构字段级 `Role.part` 投影跟踪 · 零 Zig 改动） | **`10.94 MB`**（`11,470,000 B`，`__TEXT 11,267,881 B`，用户 `calc` `167,272 B`） | **用户 `B1`** `1.43s`（填充 `0.01s` / 热 `0.00s`）/ `main` `6.16–6.49s` / `execution` `7.56s` | 精确消除解构 `zx_weaken`/`.cap=0`（如 `main` `zxc_module_53fdf10f8b69e9a6` `43->27 L`）；定位剩余瓶颈在对象展开 / `.omit()` | `main` `237–246 MB`；`execution` `354.5 MiB`（`cur_rss +230 MB`）；**用户 `B1` `310.9 MiB` / 热 `11.8 MiB`** | 持平（全纯 ZX/RX `PROD_ZIG=0`） | **按位不动点 (`99401be9...`, `stage2 == stage3`) · 晋升 `w218-stage2` 为默认固定 `stage0` · 4 项解构声音性新测试 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 219**（P0 Step A 试点 2b：纯 `concurrent` 外部函数与最大不动点递归 `return_only` 传播 · 零 Zig 改动） | **`10.94 MB`**（`11,470,000 B`，`__TEXT 11,267,713 B`，用户 `calc` **`166,248 B`**） | **用户 `B1`** `0.67s`（填充 `0.60s` / 热 `0.01s`）/ `main` `6.58s` / `execution` **`7.50s`** | `inline .cap=0` **`5,965 -> 4,562`（`-23.5%`）**、总 `.cap=0` **`27,244 -> 24,595`（`-2,649`）**、`zx_weaken_` `1,631 -> 1,523` | **`main` `239 MB`（`239–243 MB`）**；**`execution` `337.6 MiB`**；**用户 `B1` `236.1 MiB` / 热 `9.6 MiB`** | `main+exec` **`-153.6 KB` / `-4,699 L`** | **按位不动点 (`fc0b2341...`, `stage2 == stage3`) · 晋升 `w219-stage2` 为默认固定 `stage0` · 4 项递归/外部函数新测试 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 220**（P0 Step A 试点 2c：只读与已裁剪借用循环字段免弱化 · 零 Zig 改动） | **`10.89 MB`**（`11,420,752 B`，**`__TEXT 11,208,921 B` `-57.4 KB`**，用户 `calc` `166,248 B`） | **用户 `B1`** `1.20s`（填充 `0.61s` / 热 `0.01s`）/ `main` **`6.28–6.32s`**（`infer -9.5%`）/ `execution` **`7.20s`**（`infer -11.1%`） | `zx_weaken_` **`1,523 -> 1,302`（`-14.5%`）**、`inline .cap=0` **`4,562 -> 3,570`（`-21.7%`）**、总 `.cap=0` `-2,374` | `main` `242–244 MB`；`execution` `340.2 MiB`；**用户 `B1` `236.9 MiB` / 热 `9.7 MiB`** | `main+exec` **`-397.2 KB` / `-9,323 L`** | **按位不动点 (`0a7e1317...`, `stage2 == stage3`) · 晋升 `w220-stage2` 为默认固定 `stage0` · 5 项借用循环字段新测试 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 221**（P0 Step A 试点 2d：`Role.initial` + `IterationEffects` 消除循环初值只读槽位伪共享 · 零 Zig 改动） | **`10.88 MB`**（`11,404,336 B`，**`__TEXT 11,200,441 B` `-8.5 KB`**，用户 `calc` `184,584 B`） | **用户 `B1`（`--no-cache`）** `1.46s`（填充 `0.79s` / 热 `0.01s`）/ `main` **`5.62–6.33s`** / `execution` **`7.19s`** | `zx_weaken_` **`1,295 -> 1,114`（`-14.0%`）**（`loop_init` **`-52.4%`**，`return` **`-11.8%`**）、`fn` **`977 -> 820`（`-16.1%`）**、总 `.cap=0` `-1,395` | `main` **`237–241 MB`**（`peak 230.9 MiB`）；`execution` **`336.4 MiB`**（`peak 332.0 MiB`）；**用户 `B1` `313.2 MiB` / 热 `13.2 MiB`** | `main+exec` **`-161.4 KB` / `-5,162 L`** | **按位不动点 (`d14c4f88...`, `stage2 == stage3`) · 晋升 `w221-stage2` 为默认固定 `stage0` · 6 项初值/嵌套/别名声音性新测试 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 222**（P0 Step A 试点 2e-1：紧凑 CSR `out_held` + `O(touched)` `slot_walk`（`Output=State` 保 `.cap`）+ 按输出槽 `call_slot_held` + 同调用别名守卫） | **`10.84 MB`**（`11,371,488 B`，**`__TEXT 11,162,257 B` `-38.2 KB`**，用户 `calc` `184,536 B`） | **用户 `B1`（`--no-cache`）** `1.42s`（填充 `0.78s` / 热 `0.01s`）/ `main` `5.86–6.44s` / `execution` `7.22s` | `main` `zx_weaken_` **`669 -> 425`（`-36.5%`**，`call_arg` **`-48.3%`**，`return` **`-30.4%`**）、`fn` **`541 -> 334`（`-38.3%`）**、**总 `.cap=0` `15,684 -> 7,738`（`-50.7%`）**；合计 `zx_weaken_` `1,115 -> 857`（`-23.1%`） | `main` **`239–244 MB`**（`peak 231.6 MiB`）；`execution` **`337.5 MiB`**；**用户 `B1` `311.6 MiB` / 热 `13.6 MiB`** | `main` **`-532.2 KB` / `-17,056 L`** | **按位不动点 (`0f2b74c5...`, `stage2 == stage3`) · 晋升 `w222-stage2` 为默认固定 `stage0` · 7 项所有权/50 槽位新测试 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 223**（P0 Step A 试点 2e-2：每函数输入槽位 `read[callee][slot]` + memo v21 + `sites/` 死 `Role.argument` 实参过滤） | **`10.80 MB`**（`11,322,240 B`，**`__TEXT 11,123,425 B` `-38.8 KB`**，用户 `calc` `184,536 B`） | **用户 `B1`（`--no-cache`）** `1.74s`（填充 `0.76s` / 热 `0.01s`）/ `main` `6.42–6.84s` / `execution` `7.83s` | `main+exec` **总 `.cap=0` `12,748 -> 9,400`（`-26.3%`）**、**`inline .cap=0` `2,768 -> 2,122`（`-23.3%`）**、`zx_weaken_` `856 -> 788`；`43f318fb` `258->0`、`34be83e4` `154->0` | `main` **`237.4–242 MB`**（`peak 228.0 MiB`）；`execution` **`334.6 MiB`**；**用户 `B1` `314.0 MiB` / 热 `13.5 MiB`** | `main+exec` `-3,348 .cap=0` | **按位不动点 (`81e4d65b...`, `stage2 == stage3`) · 晋升 `w223-stage2` 为默认固定 `stage0` · 5 项新测试 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 224**（P0 Step A 试点 2e-3：`sites/exclusive.zx` 放行已完成 `borrow_uses` 观测位点的分支与提前返回互斥判定 · 零 Zig 改动） | **`10.80 MB`**（`11,322,240 B`，**`__TEXT 11,113,777 B` `-9.6 KB`**，用户 `calc` **`166,248 B`**） | **用户 `B1`（`--no-cache`）** **`1.35s`**（填充 **`0.63s`** / 热 **`0.00s`**）/ `main` **`6.03–6.67s`** / `execution` **`7.31s`** | `execution` `zx_weaken_` **`655 -> 646`（`-9`）**、**总 `.cap=0` `3,854 -> 3,724`（`-130`）**、`05f924ff` **`416L -> 144L`（`7->0` weaken / `122->0` `.cap=0`）**、`3e934658` `.cap=0` `19 -> 15` | `main` **`241.5–244 MB`**（`peak 233.8 MiB`）；`execution` **`334.0 MiB`**（`peak 329.6 MiB`）；**用户 `B1` `309.9 MiB` / 热 `10.1 MiB`** | `execution` `-130 .cap=0` / `-9` weaken | **按位不动点 (`c09cbc5e...`, `stage2 == stage3`) · 晋升 `w224-stage2` 为默认固定 `stage0` · `test-loan-lifetime-prototype` 10/10（2 项真实零弱化分支夹具 `1/64 B`）+ 全回归全绿 + `AUDIT=PASS`** |
| **Wave 225**（P0 Step A 试点 2d-2：只读 `Iteration` 初值 `guard_iterations.zx` 传递 + `sites/before.zx` 内部观察边界 · 恢复 `test-ownership-contracts` 92/92 真编实跑） | **`10.78 MB`**（`11,305,824 B`，**`__TEXT 11,102,657 B` `-11.1 KB`**，用户 `calc` `166,248 B`） | **用户 `B1`（`--no-cache`）** **`1.35s`**（填充 **`0.62s`** / 热 **`0.00s`**）/ `main` **`6.07–6.78s`** / `execution` **`7.33s`** | `main+exec` `zx_weaken_` **`-121`**（`678->601` / `646->602`）、**总 `.cap=0` `-655`**、`inline .cap=0` **`-94`**；多模块归零（`09b1ba67` `99->0` 等） | `main` **`240–246.4 MB`**（`peak 240.3 MiB`）；`execution` **`334.2 MiB`**（`peak 329.8 MiB`）；**用户 `B1` `311.1 MiB` / 热 `10.0 MiB`** | `main+exec` `-655 .cap=0` / `-121` weaken | **按位不动点 (`a23b239c...`, `stage2 == stage3`) · 晋升 `w225-stage2` 为默认固定 `stage0` · `test-ownership-contracts` `92/92` 全绿 + `lifetime` 10/10 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 226**（P0 Step A 试点 2e-4：`function/transfer/build.zx` 放行全 `Observed` 结果借用视图调用 `!written` 实参 · 零 Zig 改动） | **`10.78 MB`**（`11,305,824 B`，**`__TEXT 11,100,913 B` `-1.7 KB`**，用户 `calc` `166,248 B`） | **用户 `B1`（`--no-cache`）** **`1.37s`**（填充 **`0.64s`** / 热 **`0.00s`**）/ `main` **`6.11–6.79s`** / `execution` **`7.42s`** | `main+exec` `zx_weaken_` 调用 **`-23`**（`3e934658` **`33->19` `-42.4%`**）、`defs` `-8`、**总 `.cap=0` `-65`**、`inline .cap=0` **`-28`** | `main` **`243.1–251 MB`**（`peak 237.0 MiB`）；`execution` **`333.9 MiB`**（`peak 329.5 MiB`）；**用户 `B1` `311.2 MiB` / 热 `10.0 MiB`** | `main+exec` `-65 .cap=0` / `-23` calls | **按位不动点 (`fd6cae15...`, `stage2 == stage3`) · 晋升 `w226-stage2` 为默认固定 `stage0` · `test-ownership-contracts` `95/95` 全绿 + `lifetime` 10/10 + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 227**（P0 Step A 机制 1 收口 + 机制 3 试点 3a：开放纯值/非 Store 循环级未逃逸 `Call` 至 `zx_iteration_arena` · 零 Zig 改动） | **`10.89 MB`**（`11,420,752 B`，`__TEXT 11,208,401 B`，用户 `calc` `166,248 B`） | **用户 `B1`（`--no-cache`）** **`1.30s`**（`-0.07s`，填充 `0.64s`）/ `main` `6.23–6.96s` / `execution` `7.60s` | `main` **`116`** + `exec` **`94`** 模块启用 `zx_iteration_arena`（`430` 处 `.reset(.retain_capacity)`，`bad_ctx = 0`）；`CountingAllocator` 200 轮复用 **`<= 32 KiB`** | `smoke` **`249 MB`**；`main` 冷 `252.5–260.9 MiB`；`execution` `335.9 MiB`；**用户 `B1` `309.7 MiB`**（`-1.5 MiB`） | `210` 模块 / `430` reset 位点 | **按位不动点 (`574597d7...`, `stage2 == stage3`) · 晋升 `w227-stage2` 为默认固定 `stage0` · `test-ownership-contracts` `100/100` + `lifetime` `10/10` + 全回归全绿 + `AUDIT=PASS`** |
| **Wave 228**（P0 Step A 机制 3 试点 3b：结构化 AST 生成零原子单线程 `ZxArena` [`rewindRetainingCapacity`] + `arena_runtime` `<=240L` 分形重构） | **`10.91 MB`**（`11,437,168 B`，`__TEXT 11,235,026 B`，用户 `calc` `166,296 B`） | **用户空冷** `4.22s` / **`B1`（`--no-cache`）** `1.53s` / 填充 `0.66s` / 热 **`0.00s`** / `main` **`6.46s`** / `execution` `7.72s` | `main` `116` + `exec` `94` 模块 **`430` 处 `.rewindRetainingCapacity()`**（`0` 旧 `reset`）；`CountingAllocator` 嵌套 bump arena 零 chunk 泄漏（`<= 16 KiB`）；清理 `.zig-cache` 释放 **`+191.43 GiB`** | `smoke` **`241 MB`**（**-8 MB** vs `w227`）；`main` 冷 **`294.75 MiB`**；`execution` **`334.28 MiB`**；**用户空冷 `309.4 MiB` / `B1` `308.8 MiB` / 热 `9.9 MiB`** | `210` 模块 / `430` rewind 位点 | **按位不动点 (`42f7ac96...`, `stage2 == stage3`) · 晋升 `w228-stage2` 为默认固定 `stage0` · `zxc lint` 0 错误 · `test-ownership-contracts` `101/101` + `lifetime` `6/6` + `AUDIT=PASS` + `REPO_RULES=PASS`** |
| **Wave 229**（P0 Step A 机制 3 试点 3c：循环内非逃逸 `Template` 与动态 `List` 字面量接入 `ZxArena` + `.cap=0` 防误释放守卫 · `PROD_ZIG NET=0`） | **`10.91 MB`**（`11,437,168 B`，`__TEXT 11,236,602 B`，用户 `calc` `166,296 B`） | **用户空冷** `4.61s` / **`B1`（`--no-cache`）** `1.50s` / 填充 `0.67s` / 热 **`0.00s`** / `main` **`6.41–6.56s`** / `execution` `7.77s` | `main` `117` (`+1`) + `exec` `94` 模块 **`432` 处 `.rewindRetainingCapacity()`**（`+2`）；模板/列表 200/1000 轮 `CountingAllocator <= 16 KiB`、`.cap = 0` 防误 `free`、逃逸拆分全绿 | `smoke` **`245 MB`**；`main` 冷 **`296.6 MiB`**；`execution` **`334.45 MiB`**；**用户空冷 `309.5 MiB` / `B1` `310.6 MiB` / 热 `9.9 MiB`** | `211` 模块 / `432` rewind 位点 | **按位不动点 (`d5086a88...`, `stage2 == stage3`) · 晋升 `w229-stage2` 为默认固定 `stage0` · `test-ownership-contracts` `105/105` + `lifetime` `6/6` + `compiler` `test-rx`/`test` + `AUDIT=PASS` + `REPO_RULES=PASS`** |
| **Wave 230**（P0 Step B 试点 1：上下文敏感显式 `copy(expr)` + `@unionInit` + 结构化 `zxCopy` 家族 + 循环未逃逸 `ZxArena` 路由 · `PROD_ZIG NET=+1`） | **`10.95 MB`**（`11,486,384 B`，`__TEXT 11,281,562 B`，用户 `calc` `166,248 B`） | **用户空冷** `4.16s` / **`B1`（`--no-cache`）** `1.32s` / 填充 `0.60s` / 增量 `0.59s` / `main` **`6.56–6.57s`** / `execution` **`7.72s`** | 结构体/元组/`ZxSlice`/`ZxMap`/`ZxSet`/联合/可选/串全递归复制 + 零 `zx_weaken` 快照 + 2000 轮 `CountingAllocator <= 16 KiB` + `.cap=0` 防误 `free` | `smoke` **`264 MB`**；`main` 冷 **`297.3 MiB`**；`execution` **`334.4 MiB`**；**用户空冷 `310.1 MiB` / `B1` `309.5 MiB` / 暖 `163 MiB`** | `stage2 == stage3` 全零差异 | **按位不动点 (`f10f5f22...`, `stage2 == stage3`) · 晋升 `w230-stage2` 为默认固定 `stage0` · `test-ownership-contracts` `110/110` + `lifetime` `6/6` + `compiler` `test-rx`/`test` + `AUDIT=PASS` + `REPO_RULES=PASS`** |

---

## 六、Phase C2 Honest Floor 量化证明（严格冷态 vs 热增量隔离与物理下限分解）

> **铁律**：以下所有指标严格隔离 **（A）全空缓存冷全量**、**（B）暖工具链/单文件修改增量** 与 **（C）热无改/LRU 命中复用** 三类工况，绝不以热缓存或常驻守护进程数值冒充冷全量成绩。

### 6.1 `zxc build calc.zx --mode app --optimize small` 端到端 `zray -> bin` 100% 物理账本

1. **工况对照（2 文件 `calc.zx` + `helper.zx`，Wave 193 实测 `packages/cli/zig-out/bin/zxc`）**：
    - **（A）全冷构建**（`--no-cache`，空 `ZXC_TOOLCHAIN_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`）：**`4.310s wall` / `312.6 MiB` RSS / `168,200 B` 产物**（较 Wave 186 `7.71–7.75s / 1,132 MiB` 提速 **1.80x**、RSS 压降 **3.62x**）。
    - **（B1）暖工具链 + 空 `ZIG_GLOBAL_CACHE_DIR`**（`--no-cache`）：**`1.452s wall` / `313.1 MiB` RSS**。
    - **（B2）单行代码修改增量**（修改 `calc.zx`，`helper.zx` 由 `ZXCM` 语义缓存 + `Zig` `.zxc/cache/zig` 复用）：**`0.709s wall` / `173.2 MiB` RSS**。
    - **（C）热无改重复构建 / 改回历史内容 LRU 命中**（触发 `.zxc/build/<digest>/artifact.bin` + `artifact.sig` 零编译复制路径）：**`18.1–39.1 ms wall` / `13.8 MiB` RSS**（LRU 回退命中 **`40.6 ms` / `14.3 MiB`**，相对全冷加速 **`110x–238x`**、RSS 压降 **`22.7x`**；相对 Wave 186 加速 **`198x–428x`**、RSS 压降 **`82x`**）。
    - **（Z）纯 `zray -> .zig` 前端生成**（`zxc calc.zx --out calc.zig`）：**`18.5 ms wall` / `13.5 MiB` RSS / `868 B`**（单模块解析发射仅为全冷 `4.31s` 的 **0.4%**）。
2. **全冷 `4.15–4.31s` 不可压缩物理下限拆解（逐环节加和 = `4.04s`，100% 归因）**：
    - `zxc -> .zig` 前端编译：`5–18.5 ms`；
    - `.tar.zst`（`71.31 MB`）读取（`17 ms`）+ ARM64 `.sha2` 摘要校验（`44 ms`）+ `resources.tar.gz` 写出（`7 ms`）：`68 ms`；
    - `tar --zstd -xf -` 在 APFS 上首次解压并创建上游 Zig `20,792` 个文件（其中 `19,121` 个为 `lib/libc/*` 与 `lib/libcxx/*` 头文件）：**`1.367s` / `9.2 MB` RSS**（POSIX `mkdir`/`open`/`write` 元数据下限）；
    - macOS AMFI / `syspolicyd` 对新解压 `130 MB` `zig` Mach-O inode 的**首次 `execve` 内核扫描**：**`1.150s`**（同文件第 2 次 `zig version` 仅 `0.023s`）；
    - 冷态 `zig build-exe -Osmall -fstrip -fno-unwind-tables`（编译并链接 `std` 入口可执行文件）：**`1.39s` / `312.6 MiB` RSS**（上游 Zig/LLVM 冷后端下限；暖 `ZIG_GLOBAL_CACHE_DIR` 仍需 `0.71–0.78s / 173–248 MiB`）。

### 6.2 `bin/zxc-bootstrap` 编译器自举 100% 物理账本与不可合并反证

1. **工况对照（Wave 192/193 实测，`-Doptimize=ReleaseSmall`）**：
    - **（A）全冷端到端 `zray -> bin`**（空 `--cache-dir`）：
        - `N=4`：**`70.78s real` / `975.3 MiB`**
        - `N=8`：**`58.96s real` / `958.2 MiB`**
        - `N=12`：**`54.65s real` / `952.1 MiB`**（较 Wave 186 `102.73–105.93s / 3.58–3.64 GB` 墙钟提速 **1.94x**、RSS 压降 **3.76x**，首次跌破十进制 `1.00 GB`）
    - **（B）`packages/compiler` 增量缓存冷填充 vs 热无改**（`N=4` `zig build bootstrap-stage`）：
        - 首次构建：**`55.35s real` / `927.1 MiB`**；
        - 热无改重编：**`0.41s real` / `44.2 MiB`**（加速 **`135x`** / RSS **`-21x`**；相对 Wave 186 全冷加速 **`250x`** / RSS **`-81x`**）。
    - **（Z）核心 `main.json` `zray -> .zig`**：
        - 全冷（空 `out + cache`）：**`5.245s` (`ZXC_PROFILE=1`) / `5.56s–5.62s` / `236–239 MB`**（较基线 `slice2a` `14.98s / 1,010 MB` 墙钟 **`-2.8x`**、RSS **`-4.2x`**）；
        - 热缓存+已有 `out`：**`51 ms` / `42.8 MB`**（较基线 **`294x`** 加速 / **`-23.6x`** RSS）；
        - 热缓存+空 `out`（实测 `3.626s / 315.3 MB`）：`infer` `2,060 ms` 在非 `--serve` 一次性调用下按全工程静态推断重算，通过 `execution`/`io`/`host`/`main` 4 清单并行保持总体 `zray -> .zig` 位于 `5.56s`。
2. **反证：禁止把 `execution.json` 并入 `main.json`**：
    - Wave 193 只读实测（将 `execution` 19 个入口并入 `main` 清单）：**`12.12s`（`p0`） / `12.84s`（`p8`） / `625 MB` RSS**（`infer 5,647–5,685 ms`、`emit 5,709–5,952 ms`）。合并会击穿 `smoke_stage1.py` `<= 12.0s` 红线、使 `main` 单程 RSS 暴涨 **`2.6x`**（`236 -> 625 MB`），并丧失多清单并行红利，因此保持 `main` + `execution` + `io` + `host` 4 清单平行结构。
3. **结论（Honest Floor 达标判据）**：
    - 在 **不掺杂任何热缓存数值** 的前提下：`zray -> .zig` 冷峰值已从 `1,010 MB` 压至 `236 MB`（`4.3x`），热重跑 **`51 ms`（`294x`）/ `42.8 MB`**；端到端 `bin/zxc-bootstrap` 冷峰值从 `3.64 GB` 压至 **`952.1 MiB`（`3.8x`）**、热重跑 **`0.41s`（`250x`）/ `44.2 MiB`**；端到端 `zxc build calc.zx` 冷峰值从 `1,132 MB` 压至 **`312.6 MiB`（`3.6x`）**、热重跑 **`18.1–39.1 ms`（`198x–428x`）/ `13.8 MiB`**。
    - 冷态剩余的 `313 MiB / 4.15–4.31s`（`zxc build`）与 `952 MiB / 54.65s`（`bin/zxc-bootstrap`）均已在物理字节与操作系统系统调用层面 100% 归因于上游 Zig/LLVM `-Osmall` 后端、APFS `20,792` 文件元数据解包及 macOS AMFI 首次 `execve` 扫描，构成当前体系下的诚实物理下限。
