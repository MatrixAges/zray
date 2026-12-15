# zray 终局自举迁移任务清单（`todos_self_hosted.md`）

> **上位规范**：[自举完成标准](../rules/自举完成标准.md) · [工程执行与自举迁移方法](../WAY.md) · [分包自举计划总览](自举执行计划/README.md) · [越界写法治理清单](自举执行计划/越界写法治理清单.md)
> **使用说明**：本清单仅记录终局自举的整体任务、前置依赖、保留边界与任务状态（`[ ]` / `[x]`），不记录波次编号、执行流水账或验收日志（执行档案见 [自举执行计划](自举执行计划/README.md)）；发现任务不合理或边界调整时直接修改对应条目，完成后勾选 `[x]`。
> **终局薄宿主边界实证结论**：经对 `cli`（5.7kL）、`genz` 非 `uniqueness` 子目录（6.1kL）、`zx/modules` + `zx/ir`（8.5kL）、`rx/analysis/project/{mixed,history,constraints,source_graph}`（3.1kL）、`backends/zig` + `library` + `hardware`（3.9kL）及 `zx/frontend` + `zx/analysis`（2.8kL）合计 ~30,000L 现存生产 `.zig` 的实证盘点，上述域中 **97%+ 纯业务逻辑已全部自举至 RX/ZX**，余留代码主要为 FFI 列借用、`ArenaAllocator`/线程调度/`comptime` 类型反射及 OS/I/O 薄宿主接口。后续推进应聚焦架构级 `<Store>`/宿主收口、可整文件物理删除的高内聚切口及端到端 `zray -> bin` 100x 冷耗时与峰值 RSS 优化（门禁实证门槛 `PROD_ZIG_NET <= -150` + `DELETED_PROD_ZIG >= 2`）。

---

## 全仓盘点基线与平台边界白名单

### 1. 全仓自有生产 `.zig` 盘点基线（不含第三方 `cli/zig-pkg/`）

| 目标包         | 基线生产 `.zig` 文件 / 行数 | 核心待迁子系统（按行数降序）                                                                                                                                                                                                                                                               | 非平台 `.d.zx` / 治理现状                                                            |
| :------------- | --------------------------: | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------- |
| **`compiler`** |              176f / 42,660L | `rx/analysis`(15,280L)、`zx/modules`(9,826L)、`zx/frontend`(3,313L)、`backends/zig`(2,916L)、`zx/analysis`(2,376L)、`build`(2,042L)、`rx` 顶层(1,600L)、`resident`(1,154L)、`verification`(646L)、`library`(528L)、`inputs`(523L)、`zx/ir`(522L)、`hardware`(333L)、`syntax_adapter`(334L) | `.store.rx = 0`、`entries.zig = 26`、`*seed*.zig = 0`                                |
| **`genz`**     |               85f / 12,159L | `zx/uniqueness`(3,347L)、`zx` 核心(2,941L)、`node`(1,206L)、`zx/functions`(539L)、`zx/expressions`(502L)、`src` 根(489L)、`zx/state_value`(447L)、`zx/module`(361L)、`zx/invocation`(287L)、`zx/construction`(277L)、`zx/tasks`(232L)、其余(1,531L)                                        | `mutable_opaque = 2`、`.d.zx` 声明 `4`、`.store.rx = 0`                              |
| **`cli`**      |                48f / 8,207L | `cli/rx`(1,644L)、`cli/watch`(1,077L)、`cli/compilation`(816L)、`build`(657L)、`cli/library`(538L)、`package`(470L)、`cli/lint`(384L)、`cli/build/native`(331L)、`cli` 顶层/其他(~2,290L)                                                                                                  | `.store.rx = 29`、`.d.zx` 声明 `12`（第三方 `aro`/`translate_c` 65,230L 另列白名单） |
| **`core`**     |                38f / 6,611L | `src` 根(`columns`/`ir`/`syntax` 等 1,884L)、`memory`(1,465L)、`expression_table`(832L)、`control_table`(543L)、`function_table`(465L)、`type_table`(437L)、`error_effects`(324L)、其余小表(638L)                                                                                          | `core/interfaces/memory/*.d.zx` `37` 声明（终局随表迁入 RX/ZX 清零）                 |
| **`dsl`**      |                13f / 1,470L | `src/{grammar,children,attributes,...}`(805L)、`src/xml`(494L)、`examples/build`(171L)                                                                                                                                                                                                     | 纯规则与 XML 库，零外部平台依赖                                                      |
| **`lint`**     |                   3f / 145L | `src/{root.zig,source.zig}`(118L)、`build.zig`(27L)                                                                                                                                                                                                                                        | 仅余极薄入口与 89L `source.zig` 格式化适配器待收口                                   |
| **`pkgs`**     |                   3f / 307L | `src/{root.zig,workspace.zig}`(243L)、`build.zig`(64L)                                                                                                                                                                                                                                     | `.store.rx = 1`、`.d.zx = 0`                                                         |
| **合计**       |          **366f / 72,048L** | 自有编译器与工具链全部待自举/收口范围                                                                                                                                                                                                                                                      | 非 `std` `.d.zx = 53`、`zig:* = 0`                                                   |

### 2. 编译器本体自举（`SH-Phase 0`–`SH-Phase 6`）阶段的保留白名单

> **阶段区分说明**：以下白名单仅适用于阶段一（编译器本体自举 `SH-Phase 0`–`SH-Phase 6`）；在 `SH-6` 完成后，新增排在最后的**全栈自举阶段（`FS-1`–`FS-5`）**会将 `packages/std`、`packages/napi`、`packages/core/src/{memory/arena.zig,parallel.zig,utf8.zig}` 及工作区 `build.zig` 编排迁入 RX/ZX，全栈终局仅保留外部 Zig 工具链依赖（`zig` 编译器/链接器、通过特权包类型化绑定调用的 Zig `std.*`、第三方 `packages/cli/zig-pkg/{aro,translate_c}`、最小冷启动引导入口）与外围非编译器包 `packages/{test,skills,website}`。

- `packages/std`（应用标准库及 OS/TLS/HTTP/POSIX 绑定，21,549L；`FS-1`/`FS-3` 迁入 RX/ZX）
- `packages/napi`（Node N-API C-ABI 宿主胶水，463L；`FS-4` 迁入 RX/ZX）
- `packages/cli/zig-pkg/{aro,translate_c}`（第三方 C 解析/翻译依赖库，终局继续保留）
- `packages/core/src/{memory/arena.zig,parallel.zig,utf8.zig}`（最小 Zig 分配器/原子并发工作窃取/SIMD UTF-8 原语；`FS-4` 迁入 RX/ZX）
- 极薄 OS/文件系统/子进程/Zig 编译器进程调用与各包 `build.zig` 引导外壳（仅做 I/O 与进程边界，严禁夹带编译器语义；`FS-5` 将构建编排迁入 `zxc`，仅留最小冷启动引导入口）
- 外围非编译器包：`packages/{test,skills,website}`（终局继续保留）

---

## 全局依赖拓扑与阶段总览

```mermaid
flowchart TD
    SH0["SH-0: genz 存量越界清零"]
    SH0 --> SH1["SH-1 (3轨完全并行): pkgs + lint + dsl 整包清零"]
    SH0 --> SH21["SH-2.1: genz node/expressions/state_value"]
    SH1 --> SH41["SH-4.1: compiler/rx 顶层 + syntax_adapter 统一"]
    SH21 --> SH22["SH-2.2: genz uniqueness + zx核心 + frame"]
    SH22 --> SH23["SH-2.3: genz gateway/host/worker 收口"]
    SH23 --> SH31["SH-3.1 (3轨并行): zx/frontend + zx/analysis + verification/hardware/library"]
    SH31 --> SH32["SH-3.2: zx/modules cache + load"]
    SH32 --> SH33["SH-3.3: zx/modules execution + delivery + project"]
    SH41 --> SH42["SH-4.2: rx/analysis/inference 核心"]
    SH42 --> SH43["SH-4.3: rx constraints + mixed 调度"]
    SH23 --> SH44
    SH33 --> SH44["SH-4.4: backends/zig 收口"]
    SH43 --> SH51
    SH44 --> SH51["SH-5.1: core IR表全迁 + 37个 memory .d.zx 清零"]
    SH31 --> SH52["SH-5.2 (可并行): cli/rx + cli/watch + cli/compilation"]
    SH52 --> SH53["SH-5.3: cli/library/lint/package 收口"]
    SH51 --> SH6["SH-6: build精简 + 依赖闭包终审 + 三阶段不动点"]
    SH53 --> SH6
    SH6 --> FS1["FS-1: std 纯值算法全迁 RX/ZX"]
    SH6 --> FS2["FS-2: 系统级内存/原子/SIMD + C-ABI 正式语言特性 + Zig 绑定"]
    FS1 --> FS3["FS-3: std OS/IO/密码学全迁 RX/ZX"]
    FS2 --> FS3
    FS2 --> FS4["FS-4: core 底座原语 + napi 全迁 RX/ZX"]
    FS3 --> FS5["FS-5: 构建自举(zxc 编 zxc) + 全栈终局不动点"]
    FS4 --> FS5
    FS5 --> CB3["CB-3: 双层原生后端(TPDE/Copy-and-Patch, 冷构建<10s)"]
```

| 阶段       | 分组     | 涉及包/目录                                                                                        |         预计待消 Zig | 前置条件                         | 可并行轨数     | 状态  |
| :--------- | :------- | :------------------------------------------------------------------------------------------------- | -------------------: | :------------------------------- | :------------- | :---- |
| **SH-0**   | `SH-0`   | `genz` 越界清零                                                                                    |             边界收口 | 无                               | 1 轨           | `[ ]` |
| **SH-1**   | `SH-1`   | `pkgs` + `lint` + `dsl` + `syntax_adapter`                                                         |              ~2,500L | `SH-0`（小包可提前试点）         | **3 轨并行**   | `[ ]` |
| **SH-2**   | `SH-2.1` | `genz/{node,src,zx/{expressions,functions,state_value,...}}`                                       |              ~4,500L | `SH-0`                           | **3 轨并行**   | `[ ]` |
| **SH-2**   | `SH-2.2` | `genz/zx/uniqueness` + `genz/zx` 核心 + `module/frame`                                             |              ~6,700L | `SH-2.1`                         | **3 轨并行**   | `[ ]` |
| **SH-2**   | `SH-2.3` | `genz/{gateway,host,zx/tasks/worker}`                                                              |                ~530L | `SH-2.2`                         | 1–2 轨         | `[ ]` |
| **SH-3**   | `SH-3.1` | `compiler/zx/{frontend,analysis,ir}` + `verification` + `hardware` + `library` + `inputs`          |              ~8,300L | `SH-2.3`                         | **3 轨并行**   | `[ ]` |
| **SH-3**   | `SH-3.2` | `compiler/zx/modules/{parse_cache,semantic_cache,project/load}`                                    |              ~5,000L | `SH-3.1`                         | **3 轨并行**   | `[ ]` |
| **SH-3**   | `SH-3.3` | `compiler/zx/modules/{project/execution,delivery,project.zig}`                                     |              ~4,800L | `SH-3.2`                         | 2 轨并行       | `[ ]` |
| **SH-4**   | `SH-4.1` | `compiler/rx` 顶层 + `flow_compile` + `project/{prepare,flow}`                                     |              ~4,050L | `SH-1` (`dsl`) + `SH-2`          | 2–3 轨并行     | `[ ]` |
| **SH-4**   | `SH-4.2` | `compiler/rx/analysis/inference`                                                                   |              ~6,500L | `SH-4.1`                         | 2–3 轨并行     | `[ ]` |
| **SH-4**   | `SH-4.3` | `compiler/rx/analysis/project/{constraints,mixed}` 其余                                            |              ~6,700L | `SH-4.2`                         | 2 轨并行       | `[ ]` |
| **SH-4**   | `SH-4.4` | `compiler/backends/zig/{modules,library,cache,output}`                                             |              ~2,916L | `SH-2.3` + `SH-3.3`              | 2 轨并行       | `[ ]` |
| **SH-5**   | `SH-5.1` | `core` 10 张 IR 表 + 37 个 `memory/*.d.zx` 清零                                                    |              ~5,500L | `SH-2 + SH-3 + SH-4`             | **3 轨并行**   | `[ ]` |
| **SH-5**   | `SH-5.2` | `cli/{rx,watch,compilation,build/native}`                                                          |              ~3,868L | `SH-3.1`（可并行 `SH-4`）        | **3 轨并行**   | `[ ]` |
| **SH-5**   | `SH-5.3` | `cli/{library,lint,package,backend,publication,main}`                                              |              ~2,800L | `SH-5.2`                         | **3 轨并行**   | `[ ]` |
| **SH-6**   | `SH-6`   | `build/` 精简 + 依赖闭包审计 + 终局三阶段不动点                                                    |        ~3,000L+ 归档 | `SH-5.1` + `SH-5.3`              | 串行收口       | `[ ]` |
| **FS-1**   | `FS-1`   | `packages/std` 纯值算法（`json`/`url`/`path`/`querystring`/`encoding`/`math`/`bytes`/`string` 等） |       `std` 纯值全清 | `SH-6`（排在最后）               | **3 轨并行**   | `[ ]` |
| **FS-2**   | `FS-2`   | 系统级内存/原子/SIMD 原语与 C-ABI 导出正式语言特性 + 类型化 Zig 标准库绑定                         |  语言特性 + `stage0` | `SH-6` + `State & Hooks (S2/S3)` | 1–2 轨         | `[ ]` |
| **FS-3**   | `FS-3`   | `packages/std` 系统/IO/密码学（`fs`/`http`/`process`/`child_process`/`time`/`os`/`crypto`/`zlib`） |       `std` 剩余全清 | `FS-1` + `FS-2`                  | **3 轨并行**   | `[ ]` |
| **FS-4**   | `FS-4`   | `core/src/{utf8,memory/arena,parallel}.zig` + `packages/napi`                                      |    底座 + N-API 全清 | `FS-2`（建议 `FS-3` 后）         | 2 轨并行       | `[ ]` |
| **FS-5**   | `FS-5`   | 构建自举（`zxc` 编 `zxc`）+ 全栈依赖闭包终审 + 三阶段不动点                                        |         构建编排全清 | `FS-3` + `FS-4`                  | 串行收口       | `[ ]` |
| **CB-1/2** | `CB-1/2` | 冷构建并行化、开发态 Zig `-fno-llvm` 借力与 `packages/simd`                                        |   性能专项（独立波） | 无（与功能/删 Zig 波分离）       | **2–3 轨并行** | `[ ]` |
| **CB-3**   | `CB-3`   | 双层原生后端（TPDE / Copy-and-Patch，快冷通道 `< 10s`）                                            | 原生后端（纯 RX/ZX） | `FS-5` `[x]`（排在完全自举之后） | 2–3 轨并行     | `[ ]` |

---

## P0 优先专项：严格无标注生命周期模型（默认借用 + 显式 `copy` + 中间态编译报错 + `<Store>` 共享）

- [x] **严格无标注生命周期与防崩机制落地（分 Step A → Step B 先小切片试点实测再扩面，保持零 `'a` 标注、零运行时 GC 原则，与独立删 Zig 自举波次分离推进）**
    - [x] **机制 1（Step A 消除伪共享前置）：函数执行期只读临时借用不弱化 + `last-use` 字段自动剥离与移动（OWNS: `packages/genz/src/analysis/{uniqueness,state/ownership,access,expressions}`, `packages/compiler/src/rx/`）**
        - [x] 对纯只读且不将引用逃逸到返回值的入参或结构体字段，在函数执行期按 `*const` 临时借用且不发射 `zx_weaken`，返回后调用方保持 `.cap > 0` 独占权（避免大结构体跨调用污染无关兄弟字段）
        - [x] 在 `last-use`（源绑定后续不再使用）场景下对解构、对象展开与 RX `.omit([...])` 自动执行字段级 Move / Detach，消除手工“单 ZX 剥离”胶水与 RX `.omit()` 别名导致的内存暴涨
    - [x] **机制 2（Step B 终局严格禁中间态）：显式复制语法 `copy(expr)` + 隐式 COW 共享中间态编译期硬报错（OWNS: `packages/compiler/src/{zx/frontend,zx/analysis,rx}`, `packages/genz/src/analysis/`）**
        - [x] 引入显式复制语法 `copy(expr)`（标量继续自动按值传递，聚合值需要独立副本时必须显式写 `copy(...)`；跨调用内存级共享统一走 `<Store>`）
        - [x] 先清零全仓伪共享并将极少数真实快照点显式标出为 `copy(...)`，随后**将任何隐式 COW 共享中间态升级为编译器硬报错**并彻底退役 `zx_weaken` 与隐式 COW 路径（已完成全仓 6 清单 `total=0`、默认编译硬报错、`zx_weaken` 全面退役归零及固定点 `stage0` 晋升，并已补齐 `qualify.zx` `out_held` 跨调用借用返回跟踪与 `loop_copy` 跨调用/同字面量多字段别名 `{ a: x, b: x }` 静态拦截）
    - [x] **机制 3：循环迭代级未逃逸临时 `scratch` Arena 自动 `rewind` 回收（OWNS: `packages/genz/src/analysis/{iteration,statements,expressions}`, `packages/core/src/memory/arena.zig`）**
        - [x] 结合逃逸分析识别未逃逸出单次 `loop` / `<Loop>` 迭代的临时数组、字符串拼接与中间集合（含循环内显式 `copy` 产生的临时值，以及 `ListOperation` `Push`/`Concat`/`Sort`/`Reverse`/`Splice` 与 `TransformKind.Filter`/SIMD 等集合操作，统一路由至循环局部 `scratch` Arena 并在每轮迭代末尾调用 `rewindRetainingCapacity` 复用内存，同时以 `.cap = 0` 守卫隔离持久分配器与 `ZxArena`）
    - [x] **机制 4：精准编译期冲突错误诊断（OWNS: `packages/genz/src/analysis/loop_copy`, `packages/compiler/src/`, `packages/cli/src/cli/lint`）**
        - [x] 当消费/修改触发中间态冲突被编译器拒收时，直接给出精准诊断（指出阻止独占转移的后续存活引用位置，并提示改写消除引用、显式 `copy(...)` 或改用 `<Store>`），已通过 `compiler.loop_copy.analyzeOwnershipConflicts` / `formatConflict` 与 `zxc check --check-ownership` 覆盖直线/分支/可变被调/ZX `loop` 与 RX `<Loop>`（编译器默认硬报错拦截随机制 2 清零快照与退役 `zx_weaken` 一并切换）

## P0 后续性能专项：uniqueness `Settle` 单函数体瞬时 RSS 尖峰（[诊断](uniqueness_settle_rss_spike_diagnosis.md)）

- [x] **消除 `genz` uniqueness `Settle` 对“多臂分支 × 多列表循环状态下标写入”的超线性瞬时工作集（`main.json` 峰值 RSS `~300 → ≤ 250 MB`；独立性能/回退修复波，严禁夹带功能轨道；已完成）**
    - [x] 埋点试点：`ZXC_PROFILE=1` 下输出 `Prebuild` / `Settle` / `Demand` 每个函数体 `scratch` 峰值 Top-N（函数名 + 字节），确认 `lint/layout/scan.zx` 为 Top-1（`126,432 KB`）并定位膨胀源自 `sites/trace.zx` DFS 路径组合爆炸与 `sites/reduce/` 重复分配
    - [x] `packages/test` 最小复现夹具（多列表状态 `loop` + 多臂分支写不同列表）与 `Peak` 分配器单函数体 `scratch` 峰值有界断言（`12,513,178 B < 16 MB`）
    - [x] 修复分析器（拓扑堆减枝 + 区间合并 + 完整分叉折叠 + 跨 root 缓冲区复用与零分配快路径，零改动 `scan.zx`），`smoke_stage1.py` `main.json` 3 轮峰值 `249 / 249 / 250 MB`（`10.04–10.08s`）、6 清单 `[ownership-audit] total=0`、4 清单生成物逐字节一致，补测 `calc` 端到端冷构建（`1.43s / 309.7 MiB`）
    - [x] 修复顺序 `if` 改写触发的 `ownership-conflict` `loop_capture`（`iteration_value` `Conditional` 剥离）误报并补正反例（`ownership-contracts` `142/142` 全绿）

---

## 语言能力补齐专项：ZX / RX 表达力优化与零成本内建快捷属性（[方案](zx_ergonomics_and_builtin_properties_plan.md)）

- [x] **ZX / RX 表达力优化、零成本内建快捷属性、灵活换行与快捷属性 lint 全仓落地（前置：P0 Step B 收口；功能实现波，与 Ownership / ABI / 性能波分离；与 [整数拓宽方案](zx_integer_widening_plan.md) 重叠条目已按其 §7 修订，`.toU32`/`.toU64`/`.toI64` 与 `IntWiden*` 归并至整数拓宽）**
    - [x] Wave A：E1 二元组 `.value`/`.part`、E2 `T[]`/`string`/`Tuple` 序号属性 `.first`~`.sixth`/`.last`/`.last(n)`（单次求值保护）、E3 `pick`/`omit` 连续参数兼容期（ZX + RX 同时支持新旧写法）、E4 零新 IR 核心快捷属性（`T?` `.isNull`/`.isNotNull` 流敏感收窄含 RX `<If>`、数值谓词、`u8` ASCII、`bool.not`、集合 `.isEmpty`/`.tail`/`.init` 等、`Tuple.length`、类型级常量与 `Enum.count`）+ `test-ergonomics` 套件（自举源码零使用）
    - [x] Wave A：E5 函数参数/对象/数组灵活换行（单项不换行、`≤3` 项且不超 90 列不换行、`≥4` 项纵向多行；`tag_input.zx` 多行标记迁移；格式化幂等测试；本波不做全仓 `zxc fmt --write`）
    - [x] Wave B：统一内建一元原语（扩展 `UnaryOperator`）补齐整数/浮点/布尔/字符串/枚举/联合/错误集零成本属性（`.tryU32`/位指令/浮点数学/`.bytes`/`.trimmed`/`.isBlank`/`.ordinal`/`.name`/`.tagName` 等）+ 运行时、代码生成与反例测试（自举源码零使用）
    - [x] Wave B 收口：Tier 2 三阶段逐比特不动点并晋升新 `stage0`（与整数拓宽、联合分派 C1–C3、私有函数 A-1 / `walk` B-1 合并为同一次 Tier 2）
    - [x] Wave C：基于新 `stage0` 全仓 `.pick([...])`/`.omit([...])` 切换为连续参数并移除旧数组兼容路径；E6 语法级 + 语义级快捷属性 lint 规则（零误报，暂不默认开启）；同步更新 `packages/skills/rx/编码约定.md`、`rules/RX开发约定.md`、`rules/代码规范.md`
    - [x] Wave D1：底层包（`core` → `lint` → `genz`）改用快捷属性、清理多余 `std:*` 导入、`zxc fmt --write` 统一 E5 换行（`integers.widen*` 随整数拓宽 `redundant-widen` 同步清理）
    - [x] Wave D2：上层包（`compiler` → `cli` → `pkgs` → `test`）改造完成，快捷属性 lint 升为 `zxc lint` 默认硬门禁并全仓零告警

---

## 语言能力补齐专项：整数无损隐式拓宽（[方案](zx_integer_widening_plan.md)）

- [x] **ZX 整数无损隐式拓宽落地并退役 `std:integer` 拓宽函数（前置：P0 Step B 收口；功能实现波，与 Ownership / ABI / 性能波分离；排期与 `zx_ergonomics_and_builtin_properties_plan.md` 衔接见方案 §7，启动前先修订该方案重叠条目）**
    - [x] Phase 1 试点：共享判定 `core/type_table/widens.zx` + `UnaryOperator.Widen` + `coerce` 单向拓宽 + genz 结构化 `@as` 生成 + 语义缓存/指纹版本升级 + `packages/test` `integer-widening` 正反例套件（自举源码零使用）
    - [x] Phase 2：二元算术/比较对称上确界统一（未定型字面量行为不变）+ 有损方向可操作诊断
    - [x] Tier 2 三阶段逐比特不动点并晋升新 `stage0`（优先与 ergonomics 方案引导器晋升合并为同一次 Tier 2）
    - [x] 类型驱动 `redundant-widen` 语义 lint 上线（warning），非自举包冗余调用清零
    - [x] 自举包（`core` → `lint` → `genz` → `compiler` → `cli`）冗余调用分包清零，物理删除 `std:integer` 的 `widen`/`widenShort`/`widenByte`/`widenSigned`，lint 升默认硬门禁，更新 `packages/skills/rx/编码约定.md`
- [x] **ZX 文件内私有纯函数 + 内建结构化遍历原语 `walk`（[方案](zx_private_helpers_and_walk_plan.md)；前置：P0 Step B 收口；功能实现波，A/B 分波且与 Ownership / ABI / 性能波分离；保留零递归宪法，“一文件一函数”修订为“一文件一公开函数”）**
    - [x] 私有函数语言能力：解析/分析/文件内无环检测/genz 非 `pub fn` 生成/实现指纹与公开签名指纹隔离 + `packages/test` `private-functions` 正反例套件（自举源码零使用）
    - [x] `walk` 语言能力：分析器合成等价 Iteration IR（扁平值栈 + 帧 `base` 偏移零拷贝切片，零新 `ExpressionKind`）+ `packages/test` `walk` 正反例与手写栈等价性套件（自举源码零使用）
    - [x] Tier 2 三阶段逐比特不动点并晋升新 `stage0`（优先与 ergonomics / 整数拓宽合并为同一次 Tier 2）
    - [x] 私有函数单目录试点吸收（仅模块图入度 = 1 单一消费者 helper，物理删除被吸收文件，指标无回退）
    - [x] `walk` 单状态机目录试点端到端迁移（删除 `Action`/`Phase`/帧类型与对应文件，`ZXC_CHECK_OWNERSHIP` 不增，指标无回退）
    - [x] 主要手写帧栈状态机目录逐个迁移完成，同步修订 `zx_design_doc.md`、`deepthink_optimization.md` 宪法措辞、`rules/代码规范.md`、`rules/RX开发约定.md` 与 `packages/skills/rx/编码约定.md`
- [x] **RX 联合分派 + 字符/字节串字面量 + 集合查找原语（[方案](zx_union_switch_literals_find_plan.md)；前置：P0 Step B 收口；三项各为独立功能实现波，不新增 RX 标签/属性）**
    - [x] RX `Switch on` 标签联合：沿用 `Case value={联合.变体}` + 穷尽检查 + `<主体>.<变体名>` 流敏感收窄访问载荷 + RX 值白名单放行 `联合.变体(值)` 构造（降级复用 `UnionMatch`/`UnionValue`，零新 IR）+ `rx/union-switch` 正反例
    - [x] 字符字面量 `'a'`（`u8`）+ 字节串字面量 `b"..."` + 包含式区间模式 + `switch case` 常量模式 + string → `u8[]` 零拷贝视图 + 测试（语义 lint 随新 `stage0` 晋升波收口）
    - [x] `find`/`findIndex`/`indexOf`/`includes`（包括 `string` 字节查找；在分析器中降级为带提前终止条件的 `Scope` + `Iteration` 循环，零分配、零新增 `core` 枚举）+ `test-collections-find-append` 测试
    - [x] `xs.append(v)` → `[T[], u32]`（仿 `Push` 路径，溢出抛 `TableFull`，严禁宿主重映射为 OOM）+ 测试
    - [x] 新 `stage0` 晋升（并入合并 Tier 2）
    - [x] facade 胶水端到端迁移清零（`unwrap_*`/`wrap_*`/`request_op`/`Op` 物理删除）
    - [x] 字节魔数、`bytes.fromText("字面量")`、分散 ASCII 常量与纯线性查找 `loop` 存量清零，“`integers.narrow(xs.length)` + 追加”配对改写为 `append`，lint 升默认硬门禁
    - [x] 推广已有能力：点路径展开替换 ≥2 层嵌套展开、string `==` 替换 `bytes.equals(fromText…)`、`scalar_*` 常量替换类型 ID 魔数；同步修订 `rx_design_doc.md`、`zx_design_doc.md`、`zx_match设计.md`、`rules/RX开发约定.md` 与 `packages/skills/rx/编码约定.md`
- [x] **低垂果实清理（[方案](zx_low_hanging_cleanup_plan.md)；不需要新 `stage0`，可在任意两波之间插入；与 P0 / ABI / 性能波分离）**
    - [x] 内容完全相同的重复文件清零（25 组 / 26 个，刻意保留项标注）
    - [x] 无意义转换清理（`integers.narrow(0)` 等字面量转换、窄宽来回转换）
    - [x] 用已有的 `.with(i, v)` 替换 `splice(i, 1, [v])[0]` 单元素替换
    - [x] `std:bytes` 新增 `readU16` 与原生端序读取，改写 6 个列/行读取热点，去掉运行时 `os.endianness() == "LE"` 字符串比较
    - [x] 内建 `Map`/`Set` 替换手写线性探测哈希表：`hardware/construction/dag` 与 `pkgs/workspace/edges` 试点无回退
    - [x] 其余模块私有探测表替换完成（保留 `core` 共享驻留池；热路径保留项写明理由）
    - [x] 冗余布尔写法 lint 上线并清零（只针对非可选 `bool`）
    - [x] 模块说明符注册表改为“前缀约定 + 例外表”：`source_packages.zig` 与 `cli`/`pkgs` 的 `source.json` 删除恒等映射，生成物零差异（如需生成器前缀回退解析，删除条目要等新 `stage0`）
    - [x] 宿主 57 处 `IntegerOverflow → OutOfMemory` 改为独立错误，`check_repo_rules.py` 禁止新增
    - [x] 基于编译器模块图的存量未引用文件/导出符号报告上线，清零后 `unref` 扩展为全量硬门禁
- [x] **包根别名 `@/` 替代深层相对导入（[方案](zx_package_root_imports_plan.md)；排在私有函数吸收、`walk` 迁移、重复文件合并之前；与 P0 / ABI / 性能波分离）**
    - [x] 确认或补齐多包自举构建中 `@/` = 当前包源码根的语义（已完成 ZX/RX `@/` 与多根前缀解析，并随合并三阶段固定点晋升新 `stage0`）
    - [x] `genz` → `compiler` → `cli` → `lint` 中 ≥3 层相对导入机械改写为 `@/`，生成物逐字节不变（Wave 281 + Wave 300 全量清零包内 `>=3` 层相对导入；跨包导入保留）
    - [x] `rules/代码规范.md`、`zxc lint` 规则与 `packages/skills/rx/编码约定.md` 同步
- [x] **ZX 生成器 `Seq<T>` / `yield`（[方案](zx_generators_plan.md)；G1 前置：P0 生命周期模型收口 + C3 `find`/`indexOf` 落地；G2 前置：`walk` B-1 + G2 评估通过；G1 排在 State 与 Hooks 方案 S0 之前；每阶段独立功能波；新 `stage0` 晋升前自举源码严禁使用）**
    - [x] G0：基于编译器语义信息输出候选报告（只为一次遍历而构建的局部数组、增量产出型手写游标/状态机），warning 不阻断，不需要新 `stage0`
    - [x] G1：融合式生成器——普通 `function` 返回 `Seq<T>`（含 `export type Output = Seq<T>` + `: Output`） / `yield` / `yield ...expr`（明确拒绝 `function*` 与 `yield*`）、内建二等类型 `Seq<T>`、中间操作 `map`/`filter`/`take`/`takeWhile`/`enumerate` 与终止操作 `reduce`/`every`/`some`/`find`/`findIndex`/`collect()`；推式融合内联为现有 Iteration IR（零新 `ExpressionKind`、零分配），提前终止复用 C3 带 `break` 循环；`packages/test/tests/generators/**` 等价性、零分配、提前终止与反例套件（自举源码零使用）
    - [x] G1 晋升与迁移：并入合并 Tier 2 晋升新 `stage0`；将 G1 组 5 条语义 lint 规则（`prefer-generator-single-pass` / `prefer-generator-producer` / `prefer-yield-spread` / `generator-unnecessary-collect` / `generator-trivial-passthrough`）以 `warning[generator]` 接入常规 `zxc lint`；按报告单目录试点后逐目录扩面，语义 lint + 结构化改写（严禁正则），指标无回退；同步 `rules/代码规范.md` 与 `packages/skills/rx/编码约定.md`
    - [x] G2 评估：依据 G0 与 G1 迁移后的剩余候选数据，把实施 / 暂缓 / 放弃结论写回方案 §4（2026-12-12 结论：**暂缓** G2 `Cursor<T>`，详见方案 §4.1）
    - [ ] G2（暂缓，仅评估通过后实施）：拉取式生成器 `Cursor<T>`（仿射值、`next()` 返回 `[Cursor<T>, T?]`、无栈协程变换复用 `walk` B-1 合成状态基础设施），清洗 `cursor-step` 配置初始化对象误报后在常规 `zxc lint` 启用 G2 组规则（`prefer-cursor-step` / `prefer-cursor-machine`），同步文档
- [ ] **State 与 Hooks 重设计：Store → State（[方案](zx_state_hooks_plan.md)；前置：P0 生命周期模型收口；排在上述已登记语言能力方案之后、`SH-5.2` 之前；S0–S6 每阶段为独立功能波，与 P0 / ABI / 性能波及其它语言能力方案分离；对应阶段新 `stage0` 晋升前自举源码严禁使用新语法）**
    - [x] S0：`*.state.zx` + `createState` / `createSelector` / `createAction` 解析（与 State hooks 一样从 `std:state` 导入）；`useState` / `setState` / `useSelector` / `useDispatch` 降级到现有 Store 后端；RX `<State from as>` 取代 `<Store>`、`$state` 读取、`<Dispatch>`；`packages/test` 正反例 + `watch/driver` 端到端试点，RSS/墙钟无回退
    - [x] S1：单一根指针 `RootCell` 取代逐 Object 的 `StoreCell.published`，一个事务可原子写多个 slice（解除 `maximum_store_changes = 1`）、`<Transaction>`（私有根草稿 + 提交时日志重放）；updater 去函数化为写集结构 + `apply`，在提交锁内对最新状态求值并直接分配在 State 区域；绝对值写入自动改写为 updater，改写不了时按 slice 版本号检测冲突；FBIP 只原地写未发布节点；`createAdapter`（基于内建 `Map`）；核实初值整体落在 `.rodata`
    - [x] S2：effect 推断与能力线程化（evidence passing，以 `core/src/external_table` 的 `io`/`process` 列为种子）；能力 hooks 一律通过 `import … from` 导入（`std:fs` 的 `useFs`、`std:http` 的 `useHttp` / `useRequest`、`std:process` 的 `useProcess` / `useEnv` / `useSignal`、`std:child_process` 的 `useChildProcess`、`std:time` 的 `useClock` / `useDeadline`、新增模块 `std:random` 的 `useRandom`（`randomBytes`/`randomUuidV4` 从 `std:crypto` 迁入）、新增模块 `std:log` 的 `useLogger`、`std:crypto/blake3` 的 `useBlake3`）；`.d.zx` 的 `export declare hook` / `export declare capability`；能力句柄可作为调用实参对象字段向下传递；RX `<Provider>` + `useContext`；自定义 `use*` hook 内联；Hooks 规则编译期硬错误；effect 行完全由编译器自动推导（取消 `.zx`/`.d.zx` 源码级 `uses { ... }` 语法，分离编译库经 `.zxcir` 传递）；先单链路试点（方案 §15.3 S2）
    - [x] S2-多Root：取消全局单一状态树限制，支持通过多个 `configureState` 与 RX `<Provider state={...} />` 随意创建和挂载多个独立 `RootCell`（各自拥有独立 `commit_mutex`、`regions` 与纪元回收池，`<Parallel>` 写不同 Root 零锁竞争，跨 Root `<Transaction>` 按规范 Root ID 序加锁原子提交；保留未指定 Root 的默认隐式 Root 兼容）
    - [x] S2 收口：分两波完成一次性替换——第一波编译器支持 hook/capability 并晋升 `stage0`（std 仅在该引导窗口内双导出），第二波结构化迁移全仓 45 个有副作用 std 函数的调用（导入方约 `fs` 87 / `process` 47 / `child_process` 19 / `http` 8 个文件）并删除裸函数导出后再晋升；对用户不保留过渡期（无状态能力 `use*` hooks 形态由下方 `S2-rev` 演进为 Effect Module 直调）
    - [x] S3：`ref` 声明（owned/borrowed、dispose、sync）+ `useRef` / `createRef` + 宿主注入 borrowed ref；退役 `opaque` / `mutable_opaque` 关键字（genz `AstSink` / `Lowering` 仍按 `SH0-A` 迁为纯 ZX，不得转成 `ref`）
    - [x] T-clean（全仓 ZX/RX 源码字符串模板清零专项，2026-12-14 置顶于 `S2-rev` 与 `S4–S6` 之前，彻底消除编译器内所有拼源码重解析写法并上硬门禁）：
        - [x] `T-clean-1`：扩展 `zx/analysis/expression_program/` 支持导入函数、原生模块与能力局部绑定，将 `createRef`（`init`/`dispose`）与 local `useRef<T>(initial)` 全部改为直接表达式/块分析与结构化 `zx.ir.Program` 构造，物理删除 `synth_ref_init.zx`、`synth_ref_model.zx`、`RxSynthRefModule`、`std:synthetic`、`use__zx_ref_cap` 与 `__lref_n/v/t`
        - [x] `T-clean-2`：将 `createAdapter`（`initialState`/`extra_type`、9 个 CRUD reducer、5 个 selector）、`<Provider context>` 调用参数包装（`build_wrapped_arg.zx`）与入口 `context` 默认值包装（`build_entry_wrapper.zx`）全部改为结构化 AST/IR 构造，物理删除 `synthesize_reducer.zx`、`synthesize_selector.zx`、`build_wrapped_arg.zx`、`escape_string.zx`、`build_entry_wrapper.zx` 与 `__zx_adapter_entity`
        - [x] `T-clean-3`：消除 `rx/analysis/state_hooks/` 全套 ZX 源码文本改写器（`emit*.zx` / `apply_source*.zx` / `rewrite_*.zx` / `probeTxnType`），改为 `zx/analysis` 原生 AST→IR 语义降级，并在 `scripts/check_repo_rules.py` 启用全仓零源码模板硬门禁
    - [x] `H-clean`（代码卫生与 `b"..."` 退役专项，排在 `S3` / `T-clean` 之后、`S2-rev` 之前，[方案](zx_code_hygiene_retire_b_comments_lines_plan.md)）：
        - [x] `H-C`：在 `zxc lint` 实现可配置的禁止注释规则（`--no-comments` / 项目 lint 配置，覆盖 `.zx`/`.d.zx`/`.rx` 全部 `//`、`/* */`、`<!-- -->`），补齐单测；清零核心包全部 `.zx`/`.d.zx` 存量注释并以清晰命名/结构做到“代码即注释”；在 `scripts/check_repo_rules.py` 启用本仓零注释硬门禁
        - [x] `H-B`：补齐 `string -> u8[]` 零拷贝隐式视图边界并更新 `lint` 规则（移除强制 `b"..."`），全仓结构化清零 2,220 处 `b"..."`；随后从编译器（lexer/parser/analyzer/RX）与 `lint` 彻底移除 `ByteString` 语法、同步文档/测试并随新 `stage0` 晋升收口
        - [x] `H-L`：保持 `.zx` 360 行默认硬上限，按职责拆分清零全仓超 360 行 `.zx` 文件（基线 30 个，禁止机械切片与删空行压缩）；禁止常规验收传 `--max-lines` 绕过，并在 `scripts/check_repo_rules.py` 启用 `.zx ≤ 360` 行硬门禁
    - [x] `H-barrel`（Barrel 导入导出规范与全仓整改，紧接 `H-clean` 之后、`S2-rev` 之前执行，[方案](zx_barrel_lint_and_remediation_plan.md)）：
        - [x] `H-barrel-1`：在 `zxc lint` 落地 6 条 `warning[barrel]` 规则（非当前非祖先同目录 `≥ 2` 项分散导入触发 `prefer-barrel-import`、绕过已有 `index.zx` 报 `no-barrel-bypass`、禁 `/index` 与 `./index`/`index.*` 自引、禁 `index.zx` 重导出非 `./` 外部路径且至少 `≥ 2` 个来源；豁免 `./` 同目录、祖先上溯 `../` 与子目录 barrel），补齐 Zig 单测与 CLI E2E 测试，并在 `genz/src/analysis/{host/json_codec/decode/util,map_runtime/declarations/ast,store/epoch/ast}` 3 个目录试点实测耗时、峰值 RSS 与 `≤ 13.00 MB` 二进制红线
        - [x] `H-barrel-opt`（前置阻塞消除，早于 `H-barrel-2` 剩余目录扩面）：在 `genz` 与编译器后端修复跨清单 barrel 未调用重导出泄漏——在 `uniqueness/topology/active.zx` 与 `TypeDefinitions.build`（`abi_00`）前按入口可达性裁剪未被引用的 barrel 导出成员，防止死结构体膨胀 `Segment __TEXT`（`13.00 MB` 红线）与不可达路径触发多余 `reserve`，完成后 Tier 2 晋升新 `stage0`
        - [x] `H-barrel-2`：扩面清零 `core` / `lint` / `pkgs` / `cli` 与 `genz` 其余目录的 `prefer-barrel-import`、`no-barrel-bypass` 及 ZX `/index`/`./index`（并在完成 `ast/statements/builder` 与 `ast/context` 后分别复测冷构建耗时、峰值 RSS 与增量重建）
        - [x] `H-barrel-3`：清零 `compiler`（240 个目录）导入侧分散导入与绕过问题，并拆解/消除全仓 20 个存在成员反向可达消费者风险目录的循环依赖边
        - [x] `H-barrel-4`：整改现存 42 个重导出外部模块的历史 RX 别名跳板 `index.zx`、清理 20 个 `< 2` 来源 `index.zx` 空壳，并清零 76 处 RX `/index` 与 187 处 RX `index.*` 自引
        - [x] `H-barrel-5`：确认全仓 7 核心包 0 条 `warning[barrel]` 后升级为阻断式 `error[barrel]`，在 `scripts/check_repo_rules.py` 启用静态硬门禁并同步 `rules/代码规范.md` 与用户文档
    - [x] S2-rev（2026-12-13 修订，紧接 S3 / T-clean / H-clean / H-barrel 收口后、早于 S4/S5/S6 执行）：无状态环境能力（`std:fs`/`std:http`/`std:process`/`std:child_process`/`std:time`/`std:random`/`std:log`/`std:crypto/blake3`）由 `useFs` 等无参 hooks 改为 Effect Module 直调（直接 `import fs from "std:fs"` 或具名导入调用 `export declare capability` 操作，复用现有 effect 行推导、`.zxcir` 传播与 RX `<Provider capability=… with=…>` 静态单态化替换，消除辅助函数 `{ fs: Fs }` 透传与 `use*` 染色）；分引导窗口两阶段完成（先编译器支持直调+测试并晋升 `stage0`，再全仓迁移 `cli`/`compiler`/`genz`/`test` 并从 `packages/std` 删除 `useFs`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useClock`/`useRandom`/`useLogger`/`useBlake3` 后再晋升 `stage0`）；保留 `std:random`、`std:log` 与请求上下文 hooks（`useRequest`/`useSignal`/`useDeadline`）及 State/ref/context/lifecycle hooks
    - [ ] S4：在现有三纪元回收（`promote_T` / `evacuate_T`，Carbon S3-A1 已实现）基础上增强：按 slice 独立记账与疏散、可选暂存区整块收编；位置局部状态 `useState(initial)` / `useReducer` / `useMemo`（身份 = RX `<Call>` 位置 + hook 序号，`{ key, capacity }` 基于内建 `Map` 的 LRU）；10⁶ 次更新 RSS 平台测试不高于现有 promote 路径
    - [ ] S5：保留现有无锁快照读，`Parallel` 由“一律禁止 setter”改为按 effect 行判定冲突；flat combining 仅在基准有收益时启用；`createListener` / `useEffect`（提交后执行，编译期检测监听环）/ `Emit` 订阅调度；Gateway `useRequest` / `useSignal` / `useDeadline`；线程数超过 `MAX_READER_SLOTS = 128` 时报错；HTTP Gateway 多线程基准
    - [ ] S6：一次性迁移存量 47 个 `.store.rx`（cli 29 / pkgs 1 / test 17）与全部 `$store` / `setter`，删除旧 Store 语法；同步修订 AGENTS.md 红线、`audit_wave.py` / `check_repo_rules.py` 门禁（`.state.zx` 计入原 `.store.rx` 防退化项）、`rx_design_doc.md`、`zx_design_doc.md`、`rules/RX开发约定.md`、`packages/skills/rx/编码约定.md`，归档 `2026-10-05/Store设计.md`；Tier 2 全量验收一次
- [x] **ZX 管道表达式 lint 推广与基于管道的存量改写（[方案](zx_pipeline_lint_plan.md)；不需要新 `stage0`，可在任意两波之间插入；与 P0 / ABI / 性能波分离）**
    - [x] 取消管道 30 列限制，每步宽度按常规 90 列换行（`rules/代码规范.md` + `packages/lint/src/condition/check.zx` 删除 `wide_pipeline`；“至少 3 步”“每步单行”保留）
    - [x] P0：`packages/test` 管道回归套件（运行时 / 求值顺序 / 错误传播 / 元组 Input / `_` 作用域反例 / `zxc fmt` 幂等 / 现有三条 lint / 所有权与零复制 / 管道版与具名 `const` 版生成 Zig 等价）
    - [x] P1：`packages/lint/src/semantic/pipeline/` 实现 `prefer-pipeline-nested-call`、`prefer-pipeline-const-chain`、`pipeline-redundant-stage`（warning，全仓零误报）
    - [x] P2：cli 摘要计算 2 处剩余 R1 命中（其余 4 处已随 `.bytes` 收敛为 2 步）+ `expansion/replace.zx` R2 改写，生成物等价、全仓 `ZXC_REPORT_PIPELINE_HINTS` 零告警
    - [x] P3-1：`core` + `lint` 基于管道改写（全仓语义普查已达 0 命中，无需额外改写）
    - [x] P3-2：`genz` 基于管道改写（全仓语义普查已达 0 命中，无需额外改写）
    - [x] P3-3：`compiler` 基于管道改写（随 P2 完成 `expansion/replace.zx`，全仓语义普查已达 0 命中）
    - [x] P3-4：`cli` + `pkgs` 基于管道改写（随 P2 完成 `modules_fingerprint.zx` 与 `stamp/finish.zx`，全仓语义普查已达 0 命中）
    - [x] P3-5：`test` 自有源码基于管道改写（核查 `packages/test/src` 无非夹具自有 `.zx` 文件）
    - [x] P3-6：同步修订 `rules/代码规范.md` pipeline 条款（推荐场景与反规则）与 `packages/skills/rx/编码约定.md` 示例（换成 ≥ 3 步合规示例）
- [x] **Lint、未引用分析与格式化单一事实源收敛：`zxc` 本体全面承接并移除对应外部代劳脚本（[方案](zx_lint_single_source_of_truth_plan.md)；无需新 `stage0`，独立清理收敛波，建议紧接当前 `S4a` 之后、`S4b` 之前插入执行，严禁与功能/ABI/性能波混编；后续所有 zray/ZX/RX 语言、lint、未引用分析、格式化与越界能力检查一律在 `zxc` 自身实现，严禁在 Python/Node 脚本中复刻；合理留在外部脚本的进程/构建编排、非 zray 治理、CI/性能脚本与编译器内部离线生成脚本如 `generate_keywords.py` 无需 `zxc` 支持）**
    - [x] `H-lint-ssot-1`：`zxc lint` 规则补齐与全模式统一——抽离 `cli/lint/source.zig` barrel 检查为共享入口接入 `lint/semantic.zig`（覆盖 `--semantic` / `--workspace`）；补齐 `parser/native/header/start.zx` 的 `in.refs.isEmpty` `.d.zx` 声明顺序与 360 行/`--no-comments` 一致性；在 `zxc lint` 原生新增 `.zx`/`.rx` 文件名 `snake_case` + 合法后缀（含 `.state.zx`）、基于 AST 的 `micro-wrapper` 纯转发检测，以及非特权 `from "zig:"` / `memory.*` / `packages/std` 原子越界逃生口子规则（2 处存量 `memory.loadAtomicCell` 临时白名单随 `SH-0` 撤除）并补全测试
    - [x] `H-lint-ssot-2`：跨工作区与多清单未引用检测进 `zxc` 并移除外部脚本——放开 `lint_options.zx` 支持 `zxc lint --workspace --report-unreferenced`，并在 `zxc`/`zxc-bootstrap` 提供原生多清单并集未引用报告（含路径归一化、`--json`、`--fail-on-findings`，复用 `unreferenced.zig` 诊断格式）；物理 `git rm scripts/report_unreferenced.py`，删除 `skills/codex-executor/scripts/audit_wave.py` 的 `check_unreferenced_new_rxzx` 文本猜测与 `check_micro_wrappers`，改由原生命令驱动并补 E2E 回归
    - [x] `H-lint-ssot-3`：格式化统一更名为 `zxc format`（移除 `zxc fmt`）并剥离 `scripts/format.mjs` 对 `.zx`/`.rx` 的代劳——将 `packages/cli/src/arguments/const.zx` 的 `command_format` 改为 `"format"` 并同步更新诊断/帮助文案、全部格式化与语义 lint 测试（新增拒绝旧 `zxc fmt` 断言）、`generate_keywords.py` 调用及全仓用户/内部文档；从 `scripts/format.mjs` 移除 `.zx`/`.rx` 分支（修复静默跳过 `.zx` 与过时路径），仅留 `.zig`/`.zon` 的 `gpu-code-spacer`；更新 `package.json` `lint-staged` 与 `format*` 脚本对 `*.{zx,rx}` 直接调用 `zxc format --write`/`--check` 并验证 `pre-commit` 钩子
    - [x] `H-lint-ssot-4`：清空 `scripts/check_repo_rules.py` 与 `audit_wave.py` 全部平行 Python zray 规则并收敛为薄委托——在 `check_repo_rules.py` 新增 `check_zxc_lint`（默认调用 `packages/cli/zig-out/bin/zxc lint ... --no-comments`，支持 `--zxc-bin`/`--skip-zxc-lint` 且缺二进制显式阻断），物理删除 6 组平行规则（~530L）、将 `check_file_naming` 收窄为仅检 `.zig`、删除两脚本中重复的 `BAD_MEM_RE`/`BAD_ZIG_IMP_RE`/`STD_OPAQUE_RE` 正则；迁移 `scripts/test_repo_rules.py` 至 `zxc` 本体实证与薄委托测试，同步清理 `rules/代码规范.md` 与 `skills/` 过时表述

---

## 性能加速专项：冷构建并行化、开发态 Zig 自托管借力与 packages/simd（[方案](zx_cold_build_10s_simd_backend_plan.md)）

- [ ] **`CB-1`：`zig -> bin` 并行度/长尾治理与开发态 Zig `-fno-llvm` 借力（独立性能波，可立即可做，严禁与功能波或删 Zig 波混编）**
    - [ ] `CB-1a`：自适应核数分区默认值 + LPT 体积加权负载均衡（`build.zig`、`compiler/src/backends/zig/output/`、`genz/src/analysis/partition/`）
    - [ ] `CB-1b`：`bootstrap-stage` 接入平台系统链接器（复用 `cli/build/system_link.zig` Apple `ld` 替代 Zig Mach-O 链接器，验证三阶段确定性）
    - [ ] `CB-1c`：拆分 `zxc-bootstrap` 主 `exe` 单线程 LLVM 长尾（`io`/`host`/手写 Zig 主干拆独立 `.o` 并行编译）并缩小每分区 ABI 导入体量
    - [ ] `CB-1d`：`zxc build --optimize debug` 在 `x86_64` 原生开放 `-fno-llvm` 快速路径 + 新增 `scripts/probe_zig_self_hosted.py` 3 项探针（空 `main()`、`@Vector/@reduce`、`std.hash`），待 Zig `0.18+` 修复 `aarch64-macos` 阻断后放开 `parser.zig`
- [ ] **`CB-2`：`packages/simd` 向量化数据结构包与编译器热路径加速（独立性能波，先小试点 A/B 实测无回退再扩面，须带 `comptime` 标量回退以兼容 `-fno-llvm`，严禁向用户态 `packages/std` 暴露 `mutable_opaque`）**
    - [ ] `CB-2a`：新建 `packages/simd/` 底座与 4 大核心原语（`SimdMap` SwissTable 16B 控制字节探测、`SimdScanner` 16B NEON LUT 扫描、`SimdBitSet` 向量化/Roaring 位集、`SimdBlake3`）及微基准/单测套件（较标量 ≥ 3x）
    - [ ] `CB-2b`：试点 1 — `SimdScanner` 接入 `std/src/bytes/{fast,find}.zig`、`core/src/utf8.zig` 及词法/XML 扫描热路径，实测 `main.json` 前端降耗且全绿
    - [ ] `CB-2c`：试点 2 — `SimdMap` 接入 `BytesIndex`/`U64Map`/`TypeTable` 去重与语义缓存查找，实测 `infer` 降耗且 6 清单逐字节一致
    - [ ] `CB-2d`：试点 3 — `SimdBitSet` 接入 `genz` 唯一性/所有权/借用/DCE 热路径（`05a`/`05c`），实测降耗且 `[ownership-audit] total=0`
    - [ ] `CB-2e`：试点 4 — `SimdBlake3` 接入内容寻址缓存与分区指纹，并沉淀面向 `FS-2` 语言级 SIMD 原语的迁移接口契约

---

## SH-Phase 0：准入核验与存量越界逃生口清零

- [ ] **SH-Phase 0 完成**
    - [ ] **准备与 `genz` 存量越界清零**
        - 执行条件：其中 `evaluate/transform.d.zx`（`Lowering`）与 `ast/rows/expressions.d.zx`（`AstSink`）贯穿 `genz/src/analysis/` 以桥接 `genz/src/zx/*.zig` 与 `genz/src/node/*.zig`，其彻底移除依赖 `SH-2` 完成 `genz/src/zx/` 与 `genz/src/node/` 收口而非独立前置完成。
        - [ ] **轨道 `SH0-A`：清除 `genz` 仅剩 2 处 `mutable_opaque` 与 4 处非平台 `.d.zx` 回调（OWNS: `packages/genz/src`）**
            - [ ] 迁出 `packages/genz/src/analysis/expressions/evaluate/transform.d.zx` 中的 `mutable_opaque`（1 处）至纯 ZX 值转换
            - [ ] 迁出 `packages/genz/src/ast/rows/expressions.d.zx`（`mutable_opaque` 1 处）及 `ast/rows/{write,write_values}.d.zx`、`evaluate/collections.d.zx` 的 4 个 `.d.zx` 原生声明至纯 ZX 表构建
            - [ ] 确认全仓非 `std` `mutable_opaque == 0`、`op_switch` 无回退

---

## SH-Phase 1：三大轻型包整包自举清零（`pkgs` + `lint` + `dsl`）

- [ ] **SH-Phase 1 完成**
    - [ ] **`SH-1`（并行组：3 轨完全并行，前置：Stage 0 `[x]` / 建议在 `SH-0` 后）**
        - 执行条件：3 个包相互独立且体量小（共 ~2,500L Zig）。
        - [ ] **轨道 `SH1-A`：`packages/pkgs` 业务 `.zig` 清零（OWNS: `packages/pkgs`）**
            - [ ] 将 `pkgs/src/root.zig`（194L）与 `pkgs/src/workspace.zig`（49L）中的包清单校验与依赖图调度端到端吸收至 `pkgs/src/*.rx/*.zx`，保留极薄导出入口
            - [x] 物理删除冗余业务 `.zig`（已删除 `packages/pkgs/src/workspace.zig` 并精简 `root.zig` 与 `build/source.json` 入口）
        - [ ] **轨道 `SH1-B`：`packages/lint` 业务 `.zig` 清零（OWNS: `packages/lint`）**
            - [ ] 将 `lint/src/root.zig`（29L）与 `lint/src/source.zig`（89L）中余留规则/格式化适配器迁入 `lint/src/` 纯 RX/ZX
            - [ ] 物理删除 `lint/src/` 下余留业务 `.zig`（或仅留 ≤40 行标准输入输出导出入口），跑通 `zxc lint` 全仓回归
        - [ ] **轨道 `SH1-C`：`packages/dsl` 残留旧解析器退役与 XML 语法适配器自举（OWNS: `packages/dsl`, `packages/compiler/src/{rx/syntax_adapter,zx/frontend/format_xml*}`）**
            - [x] 核实并清理已退役旧解析器遗留的无调用 `dsl/src/grammar.zig`（203L），并以纯 ZX `zx/frontend/format_xml/` 与 `xml_adapter` 替换 `zx/frontend/format_xml.zig` 中的 Zig `XmlFormatter` 与唯一 `dsl.parseXmlWith` 回退，整文件删除 `dsl/src/xml/{parser,attribute_location,expression}.zig`（保留 `XmlResult` 类型定义及被 `rx` 使用的 Zig `comptime` DSL 结构构建器至 `SH4-A`）
            - [ ] 合并消除 `compiler/src/rx/syntax_adapter/root.zig`（334L）重复 XML 适配胶水，与 `SH4-A` 衔接并验证通过

---

## SH-Phase 2：`genz` 代码生成器与唯一性分析全面自举（12,159L / 85f）

- [ ] **SH-Phase 2 完成**
    - [ ] **`SH-2.1`：AST 构建与表达式/值转换层迁入 RX/ZX（并行组：3 轨并行，前置：`SH-0` `[x]`）**
        - 执行条件：3 轨按子目录严格互斥拆分，总计约 4,500L，禁止跨轨修改共享 `node.zig` 签名（如需扩展接口，先单步对齐或留待 `SH-2.2`）。
        - [ ] **轨道 `SH2-A`：`genz/src/node/` 与 `render/builder` 收口（OWNS: `packages/genz/src/node`, `packages/genz/src/{render,node,builder}.zig`）**
            - [ ] 将 `node/import_payloads.zig`（363L）、`columns.zig`（153L）等剩余节点模块的数据构造与校验迁入纯 ZX + `ast` 生成模型（`node/import_module.zig` 164L 与 `NodeModuleCommit` 已物理删除，`node/import_payloads.zig` `Plain.{bind,rollback}`、`node.zig` `BinaryOperator.spelling`、`columns.zig` 无调用 append 辅助及 `blocks.zig` 冗余 `parts` 参数已清理）
            - [ ] 收口 `render.zig`、`node.zig`、`builder.zig` 中非 I/O 的声明排序/分批/块折叠逻辑至 RX/ZX，物理删除已空置的 `.zig` 子模块（`render.zig` 已合并共享 `BorrowedAst`/`chunksForSpan` 去重 `-61L`）
        - [ ] **轨道 `SH2-B`：`genz/src/zx/{expressions,functions,statements,invocation,construction}` 迁入（OWNS: `packages/genz/src/zx/{expressions,functions,statements,invocation,construction}`）**
            - [ ] 将 `expressions/{evaluate,requests}.zig`、`functions/{body,scope,context}.zig` 的剩余桥接缩窄至纯 RX/ZX（`statements/traversal/host.zig` 205L、`scope.zig` 217L、`scope/reuse.zig` 96L、`growth.zig` 154L 与 `DirectAstRange`/`MembersGet`/`ExecuteStatementTraversal`/`LowerScopeBindings`/`ExecuteTaskStart`/`GrowthDelivery`/`AppendReferences`/`EntryFlags` 已吸收并物理删除；`shouldBorrowInput` 与 `ValueMode` 已并入 `LowerFunctionBody` 与 `module/workflow/execute/`）
            - [ ] 将 `construction/publication.zig`（277L）端到端吸收进纯 RX/ZX 流水线并整文件 `git rm`（`invocation/execute.zig` 295L 与 `LowerInvocation`/`LowerIterationCall`/`Construction` 已吸收并物理删除）
        - [ ] **轨道 `SH2-C`：`genz/src/zx/{state_value,iteration_value,value_call,transform,collections}` 迁入（OWNS: `packages/genz/src/zx/{state_value,iteration_value,value_call,transform,collections}`）**
            - [ ] 迁出 `state_value/`（6f / 447L）、`iteration_value/`（`Iteration.Literals` 与 `IterationLiterals` 已吸收并瘦身 `root.zig`，`iteration_value/types.zig` 55L 与 `IterationTypesEmit`/`StateEntryEmit` 已吸收并物理删除）、`collections/workflow.zig`（81L）的迭代降级与值转换逻辑至 `analysis/` RX/ZX（`transform/execution.zig` 235L、`value_call/locals.zig` 119L 与 `ExecuteTransform`/`ValueBlockRegister` 已吸收并物理删除）
            - [ ] 物理删除上述子目录全部桥接 `.zig` 文件

    - [ ] **`SH-2.2`：唯一性求解器与 `genz/zx` 核心层自举（并行组：3 轨并行，前置：`SH-2.1` `[x]`）**
        - 执行条件：`SH-2.1` 落地后推进；涉及核心分析器 `uniqueness` 与 `zx/` 主干。
        - [ ] **轨道 `SH2-D`：`genz/src/zx/uniqueness/` 全面自举（OWNS: `packages/genz/src/zx/uniqueness`, `packages/genz/src/analysis/uniqueness`）**
            - [ ] 将 `driver.zig`、`visits.zig` 及摘要调度逻辑继续迁入纯 RX/ZX 拓扑求解流水线（`ahead.zig` 501L、`work.zig` 203L、`identity.zig` 113L 与 `row_output.zig` 56L 已物理删除，`Revisions`/`Work` 调度与 `VisitBatch` 已并入 `UniquenessProgram` RX/ZX，体访问与重用合流为 `UniquenessBodyVisit`/`UniquenessVisitReuse`，`UniquenessTypesIdentity`/`ContentIdentity`/`ReplayCreate`/`TraceAppend`/`TracePublication`/`ShortcutScan`/`ShortcutPublish`/`MemoWrite` 已退役或转为 `generated_genz_exports` 直调）
            - [ ] 仅保留极薄线程派发与原子状态数组读边界（严守保护目录 `analysis/uniqueness/atomic/` 红线），物理删除其余 `uniqueness/*.zig`
        - [ ] **轨道 `SH2-E`：`genz/src/zx/` 核心层清零（OWNS: `packages/genz/src/zx` 排除已分配子目录）**
            - [ ] 将 `expression_map.zig`、`types.zig`、`modules.zig`、`names.zig`、`references.zig`、`function_analysis/`、`render.zig`、`lower.zig` 等的核心映射/类型/导出组装逻辑完全收口至 `genz/src/analysis/`（`iteration.zig` 396L 与 `iteration/execution/frame.zig` 166L 已吸收并物理删除，`LowerLoop`/`LoopFields`/`StoreState`/`ExecuteLoopLayout`/`StableTypeNames`/`PublicExports`/`string_append_program_needs_growth`/`reference_thread`/`scalar_type`/`borrow_eligible_input` 已退役）
            - [x] 迁出 `genz/src/zx/loop_copy.zig`（604L）至纯 `analysis/loop_copy/` RX/ZX 并仅留薄边界适配
            - [x] 迁出 `genz/src/zx/string_append.zig`（1,099L）分析、AST 发射与缓冲区封装至纯 `analysis/string_append/`（复用 `analysis/growth/` 公共声明）并整文件删除 `string_append.zig`
            - [x] 迁出 `genz/src/zx/map_runtime.zig`（2,044L）运行时 `ZxMap`/`ZxSet` AST 声明与操作发射至 `genz/src/analysis/` 并整文件删除 `map_runtime.zig`
            - [ ] 物理删除整批 `zx/*.zig` 过渡宿主文件
        - [ ] **轨道 `SH2-F`：`zx/module/frame.zig` 与剩余 `zx` 外围胶水清零（~750L，OWNS: `packages/genz/src/zx/{module,iteration,function_analysis,modules}`）**
            - [ ] 端到端迁出 `zx/module/frame.zig`（361L）、`zx/iteration/frame.zig`（159L）、`zx/function_analysis/generated.zig`（136L）、`zx/modules/signature.zig`（71L）并 `git rm`

    - [ ] **`SH-2.3`：`genz` 宿主边界与并发工作池收口（前置：`SH-2.2` `[x]`）**
        - 执行条件：作为 `genz` 清零收尾阶段，完成后执行三阶段自编译（`stage2 == stage3`）并刷新固定引导器。
        - [ ] **轨道 `SH2-G`：`gateway/`、`host/` 与 `zx/tasks/worker.zig` 收口（~534L，OWNS: `packages/genz/src/{gateway,host,zx/tasks}`）**
            - [ ] 将 `gateway/{entry,root}.zig`（126L）、`host/root.zig`（176L）、`zx/tasks/worker.zig`（232L）中的代码生成决策与编排逻辑迁入 `analysis/{gateway,host}` RX/ZX
            - [ ] 验证 `genz` 仅保留最小 Zig 并发工作池与核心导出入口，并刷新固定引导器

---

## SH-Phase 3：`compiler` 前端、语义、模块与外围子系统自举（~18,100L）

- [ ] **SH-Phase 3 完成**
    - [ ] **`SH-3.1`：ZX 前端、语义分析、IR 与独立子系统全面自举（并行组：3 轨并行，前置：`SH-2.3` `[x]`）**
        - 执行条件：3 轨 `--owns` 完全互斥，总计约 8,300L；其中 `SH3-C`（`verification` / `hardware` / `library` / `inputs`）若不触及共享签名可提前穿插。
        - [ ] **轨道 `SH3-A`：`compiler/src/zx/frontend/` 彻底自举清零（3,313L / 8f，OWNS: `packages/compiler/src/zx/frontend`, `packages/compiler/src/zx/frontend.zig`）**
            - [ ] 确认 `parser.zig`（1,426L）已在前置阶段物理删除，继续将 `module_result.zig`（574L）、`parse.zig`（482L）及剩余词法/语法包装完全吸收至 `zx/frontend/{lexer,parser,syntax}/` RX/ZX（已物理删除 `zx/frontend/lex.zig`、`compiler/build/lexer.zig`、`zx/analysis/binding_path.zig`、`zx/analysis/types/view.zig` 及无用 `.rx`/`.zx` 包装并将测试夹具词法依赖收口至 `packages/test`）
            - [ ] 物理删除 `zx/frontend/*.zig` 并完成自举词法语法一致性测试
        - [ ] **轨道 `SH3-B`：`compiler/src/zx/{analysis,ir,ownership}` 语义与 IR 校验自举（2,965L / 18f，OWNS: `packages/compiler/src/zx/{analysis,ir,ownership}`）**
            - [ ] 将 `zx/analysis/`（2,376L / 13f，含 `resolve.zig`、`view.zig`、`commit.zig`）的符号解析与视图提交桥全面吸收进 `analyzer/` + `semantic/` RX/ZX（已移除 `zx/analysis/types/resolve.zig` `Batch.resolve` 及冗余入口 `-88L`，仅留 `Batch.viewAliasRows`）
            - [ ] 将 `zx/ir/`（522L / 4f：`validate`/`function`/`input`）与 `zx/ownership/check.zig`（67L）迁入纯 ZX 校验器并 `git rm` 原 `.zig`
        - [ ] **轨道 `SH3-C`：`verification`、`backends/hardware`、`library` 与 `inputs` 业务 `.zig` 清零（2,030L+ / 12f，OWNS: `packages/compiler/src/{verification,backends/hardware,library,inputs,backends/execution_facade}`）**
            - [x] 将 `verification/execution/{terms,extended,iteration,skolem,unions,optional,call/modular}.zig`（7 个 `.zig` / 455L）与 `verification/root.zig`（703L）的 `ContractExecution`/`Expression` 往返协程循环、证据/查询组装迁入 `verification/` RX/ZX（`WalkSymbolicBlock` / `WalkSymbolicExpression` / `CallSymbolicProgram` / `VerifySymbolicProgram`），物理删除 7 个执行层 `.zig` 文件并仅留极薄求解器子进程调用与入口边界（`verification/root.zig` 收口至 161L）
            - [ ] 将 `backends/hardware/root.zig`（333L）、`library/root.zig`（528L）与 `inputs/{generation,resident}.zig`（523L）迁入 RX/ZX 并 `git rm` 原业务 `.zig`（已简化/吸收 `library/root.zig` `-192L` 及 `verification/solver/session.zig` `-26L` 并退役 `file_key.zx`；其中 `inputs` / `library` / `hardware` 分别受 `std.Io` 宿主、`zx/modules` 耦合与旧硬件 `ir.Node` 二进制边界约束，随 `SH-3.2`/`SH-3.3`/`SH-6` 推进）

    - [ ] **`SH-3.2`：`compiler/src/zx/modules/` 缓存与加载子系统自举（并行组：3 轨并行，前置：`SH-3.1` `[x]`）**
        - 执行条件：将 9,826L（53 个 `.zig`）的 `zx/modules/` 拆为上下两组，本组专注缓存与模块加载，总计 ~5,000L。
        - [ ] **轨道 `SH3-D`：`zx/modules/parse_cache/` 自举清零（OWNS: `packages/compiler/src/zx/modules/parse_cache*`）**
            - [ ] 将 `parse_cache.zig`（536L）及子目录序列化/命中判定逻辑迁入纯 ZX/RX（保留极薄磁盘读写），物理删除 `.zig`
        - [ ] **轨道 `SH3-E`：`zx/modules/semantic_cache/` 自举清零（OWNS: `packages/compiler/src/zx/modules/semantic_cache*`）**
            - [ ] 将 `semantic_cache/`（`codec`/`binary`/`restoring` 等，结合 `ZXCM` 8B 二进制块读原语）的规划、摘要校验与元数据重定位迁入 ZX/RX，仅留最小零拷贝字节映射边界
        - [ ] **轨道 `SH3-F`：`zx/modules/project/load/` 与来源发现自举清零（OWNS: `packages/compiler/src/zx/modules/project/load*`）**
            - [ ] 将加载协调、`host.zig` 回调与依赖拓扑构建迁入 RX `<Loop>` / `<Parallel>` + ZX 逻辑，物理删除 `load/*.zig`

    - [ ] **`SH-3.3`：`compiler/src/zx/modules/` 执行、交付与项目根收口（并行组：2 轨并行，前置：`SH-3.2` `[x]`）**
        - 执行条件：承接 `SH-3.2` 完成整个 `zx/modules/` 53 个 `.zig` 的清零收尾，并刷新固定引导器。
        - [ ] **轨道 `SH3-G`：`zx/modules/project/execution/` 与 `delivery/frame.zig` 自举清零（OWNS: `packages/compiler/src/zx/modules/project/execution`）**
            - [ ] 端到端迁出 `execution/delivery/frame.zig`（472L）、`execution/body.zig`、`execution/entry.zig` 等全部桥接 `.zig` 至已有 `execution/*.rx/*.zx`
        - [ ] **轨道 `SH3-H`：`zx/modules/project.zig`（624L）与 `zx/modules/*.zig` 根文件清零（OWNS: `packages/compiler/src/zx/modules` 排除已清零子目录）**
            - [ ] 将 `project.zig` 中的工程装配、库签名汇总、缓存键构建与导出打包全链路吸收至 RX/ZX，物理删除 `zx/modules` 剩余 `.zig`

---

## SH-Phase 4：`compiler` RX 分析核心与 Zig 后端自举（~18,200L）

- [ ] **SH-Phase 4 完成**
    - [ ] **`SH-4.1`：RX 顶层管线、`prepare` 与 `flow` 编译自举（并行组：3 轨并行，前置：`SH1-C` `[x]` + `SH-2.3` `[x]`）**
        - 执行条件：依托 `SH1-C` 统一后的纯 ZX XML 解析与已落地的单次属性缓存，剥离 `rx` 顶层与 `prepare`/`flow` 巨型 `.zig`。
        - [ ] **轨道 `SH4-A`：`compiler/src/rx/` 顶层与 `syntax_adapter` 清零（1,600L+，OWNS: `packages/compiler/src/rx` 顶层排除 `analysis`）**
            - [ ] 将 `rx/modules.zig`（499L）、`rx/root.zig`（421L）、`rx/schema.zig` 迁入 RX/ZX 并 `git rm` 原 `.zig`（`rx/checks.zig` 275L 已整文件物理删除，薄边界收拢至 `rx/{schema,steps}.zig`）
        - [ ] **轨道 `SH4-B`：`rx/analysis/project/prepare.zig`（1,010L）与 `flow.zig`（719L）自举清零（OWNS: `packages/compiler/src/rx/analysis/project/{prepare*,flow*}`）**
            - [ ] 利用 `Map<K,V>` 与平铺列表将属性预解析、作用域图构建与控制流图降级迁入纯 ZX/RX，物理删除 `prepare.zig` 与 `flow.zig`（已将单模块属性解析与快速路径检查统一迁入 `rx/analysis/expression/parse_attr/` (`RxParseExpressionAttr`)，清理 `prepare.zig` `-94L`、`flow.zig` `-16L` 与 `expression.zig` `-104L`）
        - [ ] **轨道 `SH4-C`：`rx/analysis/flow_compile.zig`（716L）与 `rx/analysis/program.zig` 自举清零（OWNS: `packages/compiler/src/rx/analysis/{flow_compile*,program*}`）**
            - [ ] 将 RX 编排节点（`<Call>`/`<Loop>`/`<If>`/`<Switch>`/`<Parallel>`）到 `zx.ir` 的降级规则全面迁入 ZX/RX 并 `git rm`（已合并 `RxExecuteStatements`/`RxInlineExpression`/`RxProgramStoreBind`/`RxControlLayout` 为单一 `RxLowerProgram`，物理删除 `rx/analysis/program/statements.zig` 并瘦身 `program.zig` `-284L`、`store/initializer.zig` `-29L` 与 `expression.zig` `-48L`）

    - [ ] **`SH-4.2`：`compiler/src/rx/analysis/inference/` RX 类型推理核心自举（并行组：2–3 轨并行，前置：`SH-4.1` `[x]`）**
        - 执行条件：`inference/` 含 `types.zig`（1,094L）、`object_closure/replay.zig`、`sequences.zig` 等重型模块；按 `types/unification`、`object_closure/forest`、`solve/construction` 正交拆轨推进。
        - [x] **轨道 `SH4-D`：`inference/types.zig`（1,094L）与 `sequences.zig` 自举清零（OWNS: `packages/compiler/src/rx/analysis/inference/{types*,sequences*,unification}`）**
            - [x] 将路径折半并查集状态（平铺 `UfNode[]`）、表达式/复合构造/作用域/字段/序列/类型图推演全部迁入纯 RX/ZX，整文件物理删除 `inference/{types,expression,nodes,scope,objects,sequences}.zig`（`inference/` 目录下 `.zig` 已 100% 清零）
        - [x] **轨道 `SH4-E`：`inference/object_closure/` 与 `forest/`/`index/`/`solve/` 残留 `.zig` 清零（OWNS: `packages/compiler/src/rx/analysis/inference/{object_closure,forest,index,solve,construction,selection,non_null}`）**
            - [x] 将 `object_closure/replay.zig`（347L）与 `inference/bindings.zig`（75L）等过渡驱动吸收进 `RxExecuteInference` + 统一 `GraphState` 闭包推进闭环并整文件 `git rm`（同步清理 `sequences.zig`/`types.zig`/`constraints.zig`/`signatures.zig`/`scope.zig` 并退役 `RxResolveIndex`/`RxKnownLookup`/`RxObjectView`）

    - [ ] **`SH-4.3`：`rx/analysis/project/{constraints,mixed}` 与 `rx/analysis/` 剩余收口（并行组：2 轨并行，前置：`SH-4.2` `[x]`）**
        - 执行条件：集中消灭千行大文件 `constraints.zig`（1,180L）与混合项目增量调度器 `mixed/`（`ahead`/`reuse` 等）。
        - [ ] **轨道 `SH4-F`：`rx/analysis/project/constraints.zig`（1,180L）全面自举清零（OWNS: `packages/compiler/src/rx/analysis/project/constraints*`）**
            - [x] 将 Ports 初始化、模块流/表达式约束收集、Per-Variable Watchlist 求解循环、类型表发布与状态机收敛端到端迁入 `RxExecuteInference` 纯 RX `<Loop>` + ZX，整文件物理删除 `project/constraints/step_scratch.zig` 并大幅瘦身 `constraints.zig`（`-531L` 至 `525L`）/ `flow.zig`（`-164L`）/ `contracts.zig`（`-68L`）/ `signatures.zig`（`-38L`）
            - [ ] 进一步剥离 `constraints.zig` 剩余属性打包与宿主胶水并视入口收敛情况 `git rm constraints.zig`（已物理删除 `rx/analysis/project/contracts.zig` `-150L`，将合约解析 `contracts/resolve`、Store 字段类型解析 `store/type/resolve_fields` 与推理输入准备 `constraints/infer/prepare/*` 接入 `RxExecuteInference`，退役 `rx/analysis/facade` 11 项死/冗余操作，再减 `constraints.zig` `-134L`）
        - [ ] **轨道 `SH4-G`：`rx/analysis/project/mixed/`（`ahead`/`reuse`）与 `rx/analysis/` 剩余 `.zig` 清零（OWNS: `packages/compiler/src/rx/analysis/project/{mixed,*}`）**
            - [ ] 将红绿早期截断增量复用调度、重定位表构建与并发预取协调迁入 RX/ZX 并删除剩余 `.zig`

    - [ ] **`SH-4.4`：`compiler/src/backends/zig/` 代码生成后端自举（并行组：2 轨并行，前置：`SH-2.3` `[x]` + `SH-3.3` `[x]`）**
        - 执行条件：`genz` 与 `zx/modules` 均已清零，此时后端 2,916L（`modules.zig` 936L、`library.zig` 884L、`cache.zig` 730L、`output.zig` 366L）可端到端退为纯 RX/ZX 编排 + 极薄并发/磁盘原语。
        - [ ] **轨道 `SH4-H`：`backends/zig/{modules,output}.zig` 自举收口（OWNS: `packages/compiler/src/backends/zig/{modules*,output*}`）**
            - [ ] 将多模块生成批次构建、传递依赖闭包收集（`regular_calls`）、64 桶类型分片写出与缓存命中决策全面吸收进 RX/ZX，删除 `modules.zig` / `output.zig` 业务逻辑（已以纯 ZX `backends/zig/{signature_plan,regular_calls}/*` 接管 `library.zig` 签名筛选组装与 `modules.zig` 常规调用分组/扫描、`git rm` 旧版 `regular_calls/{build.zx,index.rx,select.zx}` 并清理 `modules.zig`/`core/{syntax,columns,symbol_table}`/`compiler/root`/`library/root` 死代码）
        - [ ] **轨道 `SH4-I`：`backends/zig/{library,cache}.zig` 自举收口（OWNS: `packages/compiler/src/backends/zig/{library*,cache*,library_publication}`）**
            - [ ] 将多符号原生库规划发布、`library_publication` 与 CAS 摘要路径生成逻辑迁入 RX/ZX，仅留最小并发原子 `rename` 磁盘写边界并刷新固定引导器

---

## SH-Phase 5：`core` IR 状态模型与 `cli` 宿主大清扫（14,818L）

- [ ] **SH-Phase 5 完成**
    - [ ] **`SH-5.1`：`core` IR 表与状态模型全面自举 + 37 个 `memory/*.d.zx` 清零（并行组：3 轨并行，前置：`SH-2 + SH-3 + SH-4` `[x]`）**
        - 执行条件：此时 `genz` 与 `compiler` 已完全消费 ZX 原生值模型，可安全撤除 `core` 中 10 张手写 IR Zig 表与 37 个临时 `.d.zx` 内存视图桥。
        - [ ] **轨道 `SH5-A`：`core` 核心 IR 表迁入纯 ZX（`expression_table` / `control_table` / `function_table` / `type_table`，~2,277L，OWNS: `packages/core/src/{expression_table,control_table,function_table,type_table}`）**
            - [ ] 利用平铺连续 `T[]` 与原地更新语义，将四张主表直接建模为纯 ZX 不可变/独占列结构体（0 手写 Zig 表操作）
        - [ ] **轨道 `SH5-B`：`core` 侧表与错误效应推导迁入纯 ZX（`error_effects`/`native_module`/`signature`/`symbol`/`contract`/`store`，~962L，OWNS: `packages/core/src/{error_effects*,native_module_table,signature_table,symbol_table,contract_table,store_table}`）**
            - [x] 优先淘汰 `core/src/error_effects*.zig`（532L / 3f，经 `core_facade` `.zx` 桶直接导出已自举 `core/error_effects/analyze.zx`，在 `core/src/root.zig` 暴露惰性 `pub fn errorEffects` 供集成测试调用且不破坏 `standalone` 编译）；并迁移 `rx/analysis/inference/objects.zig` 至索引化 `SyntaxObjectSelection` 物理删除 `compiler/src/zx/frontend/object_selection.zig`（120L），清除 `rx/analysis/expression.zig` 死 AST `ValuePolicy.validateValue`
            - [ ] 待 `SH-2`–`SH-4` 清零后再切 `native_module`/`signature`/`symbol`/`contract`/`store` 等侧表至纯 ZX 契约类型并 `git rm` 上述 `.zig` 文件
        - [ ] **轨道 `SH5-C`：`core/src/{ir,syntax,columns}.zig` 与 `memory/*.d.zx`（37 声明）清零（OWNS: `packages/core/src`, `packages/core/interfaces`）**
            - [ ] 迁出 `columns.zig`（506L）、`ir.zig`（278L）、`syntax.zig`（258L）及 `memory/{rows,column_transfer}.zig`（856L）中为跨 Zig/ZX 表格适配而存在的桥接代码
            - [ ] 彻底清零 `core/interfaces/memory/*.d.zx` 全部 37 个临时内存表声明，仅保留白名单极薄原语（`arena.zig` / `parallel.zig` / `utf8.zig`）

    - [ ] **`SH-5.2`：`cli` 核心命令与实时构建宿主自举（并行组：3 轨并行，前置：`SH-3.1` `[x]`；可与 `SH-4` 后期并行）**
        - 执行条件：8,207L 自有 `cli` 代码中优先推进最重的 3 块核心子系统（共 3,868L），严禁触碰第三方 `cli/zig-pkg/{aro,translate_c}`。
        - [ ] **轨道 `SH5-D`：`cli/src/cli/rx/`（1,644L / 5f）与 `compilation/`（816L）自举（OWNS: `packages/cli/src/cli/{rx,compilation}`）**
            - [ ] 将 `zxc build`/`run`/`check-rx` 命令配置装配、目标三元组校验与编译状态流转迁入 RX/ZX/`<Store>`（已物理删除 `cli/src/cli/cache.zig` `-185L` 并迁入 `cli/compilation/cache/` 纯 RX/ZX）
        - [ ] **轨道 `SH5-E`：`cli/src/cli/watch/`（1,077L / 6f）事件驱动会话自举（OWNS: `packages/cli/src/cli/watch`）**
            - [ ] 将增量文件失效、会话缓存复用与重启决策全数迁入 RX/ZX/`<Store>`，仅留最小 `kqueue`/`inotify` 系统事件读取 `.d.zx`（已迁出 `watch_event_paths`、`observation/directory/list.zx`、`digest.zx`/`presence.zx`/`read_receipt.zx` 至 `std:fs` 并清理 `observation/read.zig` `.List`/`.Digest`/`.BoundedText`/`.Access`、移除 `events.zig` 路径表重复、`git rm` `content_request.zx` 与删除死 `Snapshot.find`）
        - [ ] **轨道 `SH5-F`：`cli/src/cli/build/native.zig`（331L）与增量产物指纹自举（OWNS: `packages/cli/src/cli/build`）**
            - [ ] 将 Zig 工具链参数构造、LRU 产物清理、模块指纹计算与 `loop_copy` 源码收集迁入纯 RX/ZX，仅留子进程 `zig build-exe`/链接器与原子文件系统调用原语（已物理删除 `cli/src/cli/build/lru.zig` `-154L` 并迁出 `modules_fingerprint`、`loop_copy_collect` 与 `native_sources` 字符串字面量转义解码，瘦身 `native.zig` `-36L`、`native_sources.zig` `-24L` 与 `loop_copy.zig`）

    - [ ] **`SH-5.3`：`cli` 外围子命令与包管理自举收口（并行组：3 轨并行，前置：`SH-5.2` `[x]`）**
        - 执行条件：清理 `cli` 剩余全部业务 `.zig` 并把 `cli` `.d.zx` 边界压缩至纯 OS/进程/终端原语。
        - [ ] **轨道 `SH5-G`：`cli/src/cli/library/`（538L）与 `cli/src/cli/lint/`（384L）自举清零（OWNS: `packages/cli/src/cli/{library,lint}`）**
            - [ ] 将库发布分析打包与多路径 `fmt`/`lint` 调度器迁入 RX/ZX 并删除对应 `.zig`（已迁出 `cli/lint/batch/collect.rx` 至纯 `std:fs` 并清理 `batch.zig` 目录遍历）
        - [ ] **轨道 `SH5-H`：`cli/src/package/`（470L）包管理命令自举清零（OWNS: `packages/cli/src/package`）**
            - [ ] 迁出 `store.zig`/`manifest.zig`/`project.zig` 业务逻辑至 RX/ZX/`<Store>`，仅留 HTTP 下载与归档解压系统边界（已迁出 `store/cache/stamp/*` 校验戳计算与原子读写、清理 `store.zig` `-165L` 与 `.d.zx` 原生声明）
        - [ ] **轨道 `SH5-I`：`cli/src/cli/{backend,publication}`, `cli/src/host/`, `main.zig` 收口（OWNS: `packages/cli/src/{cli/backend,cli/publication,host,main.zig,arguments}`）**
            - [ ] 最小化 CLI 参数入口与宿主导出，核查 `cli` `.d.zx` 仅余 OS/文件系统/子进程最小原语（已迁出 `publication/stat_probe.zx`、`cli/rx` `reuse_root.zx` 与 `package/command/const.zx` 用法文本并瘦身 `publication/directory.zig`、`cli/rx/load.zig`、`main.zig`）

---

## SH-Phase 6：构建引导器精简、依赖闭包终审与三阶段不动点验收（`rules/自举完成标准.md`）

- [ ] **SH-Phase 6 完成（终局达标）**
    - [ ] **`SH-6`（串行终局收口，前置：`SH-5.1` + `SH-5.3` `[x]`）**
        - 执行条件：全仓业务迁移全部落盘后，集中清理构建引导壳、执行传递依赖闭包审计并跑通三阶段不动点全量验收。
        - [ ] **轨道 `SH6-A`：构建引导层精简与历史过渡桥清理（OWNS: `packages/compiler/build`, `packages/cli/build`, `packages/compiler/src/{root.zig,verified_compile.zig}`）**
            - [ ] 精简 `compiler/build/`（`parser`/`generate_parser`/`shared_generation`/`resident`/`partition`）与 `cli/build/` 中历史双轨适配代码，仅留 Zig `std.Build` 构建图驱动与常驻套接字 I/O 外壳
            - [ ] 审视并精简 `compiler/build/entries.zig` 入口清单至最小正交集
        - [ ] **轨道 `SH6-B`：正式编译器入口传递依赖闭包审计（`rules/自举完成标准.md`）**
            - [ ] 从编译器正式入口逐层遍历传递依赖闭包，验证全部编译器语义、词法/语法、类型、唯一性、优化、验证与代码生成 100% 源自 RX/ZX
            - [ ] 逐项登记剩余原生平台边界白名单文件、行号与平台用途；确认 `mutable_opaque == 0`、`zig:* == 0`、`*seed*.zig == 0`、越界写法 `== 0`
        - [ ] **轨道 `SH6-C`：终局三阶段自编译不动点与全量回归验收 + 文档归档**
            - [ ] 清缓存执行 `seed -> stage1 -> stage2 -> stage3`，验证 `stage2 == stage3` SHA-256 逐字节一致、全部清单 `PARITY_EXACT`
            - [ ] 跑通全仓 `packages/test` 回归矩阵、3 轮交错冷 `main.json` 基准（对比固定基线确认 Wall/CPU/RSS 达标）
            - [ ] 更新 `docs/自举执行计划/README.md`、`越界写法治理清单.md` 与 [HANDOFF.md](自举执行计划/HANDOFF.md) 登记终局自举完结报告并刷新 `.zig-cache/.cleanup-keep`

---

## FS-Phase：全栈自举收口（排在最后，前置：`SH-Phase 6` 完成；保留 Zig 目标后端与工具链依赖）

- [ ] **FS-Phase 完成（全栈自有代码 100% RX/ZX，保留 Zig 后端与工具链依赖）**
    - [ ] **`FS-1`：`packages/std` 纯值算法模块全迁 RX/ZX（3 轨并行，前置：`SH-6` `[x]`，零语言扩张）**
        - [ ] 轨 1（文本与格式）：迁出 `packages/std/src/{json,querystring,encoding.zig,string.zig,bytes}`（非 SIMD 部分）至纯 RX/ZX 并物理删除对应 `.zig`
        - [ ] 轨 2（路径与 URL）：迁出 `packages/std/src/{path,url}`（含 Unicode 映射数据表转为静态常量数组、`idna`/`search_params`/`ipv4`/`ipv6`）至纯 RX/ZX 并物理删除对应 `.zig`
        - [ ] 轨 3（数值与纯压缩帧）：迁出 `packages/std/src/{integer.zig,float.zig,math.zig}` 与 `zlib` 纯帧/校验逻辑至纯 RX/ZX 并物理删除对应 `.zig`
        - [ ] 跑通全量 `packages/test` 标准库回归与 `failing_allocator` 零分配用例，冷态编译指标无回退
    - [ ] **`FS-2`：系统级内存/原子/SIMD 与 C-ABI 导出正式语言特性 + 类型化 Zig 标准库绑定（前置：`SH-6` + `State & Hooks (S2/S3)` `[x]`）**
        - [ ] **系统级内存 / 原子 / SIMD 原语语言特性**：作为 zray 正式语言特性设计并全链路实现（完整前端语法、类型与内存/并发安全语义校验、IR 表达、后端代码生成及正反例测试套件；严禁做成 `genz` 1:1 结构化降级或专用透传），支撑对齐/页分配、原子内存序与 SIMD 向量语义
        - [ ] **C-ABI 导出声明语言特性**：作为 zray 正式语言特性设计并全链路实现（完整导出声明语法、C-ABI 布局与类型校验、结合 `S3` `ref` 的句柄契约、IR 表达、后端代码生成及正反例测试套件，而非临时降级胶水）
        - [ ] **类型化 Zig 标准库绑定**：用于 `packages/std` 保留 Zig 依赖直连 Zig `std.Io`/`std.posix`/`std.http`/`std.crypto`/`std.compress`/`std.process`
        - [ ] 同步更新语言设计文档、规范与边界红线，合并 Tier 2 三阶段不动点晋升新 `stage0`
    - [ ] **`FS-3`：`packages/std` 系统 / I/O / 密码学模块全迁 RX/ZX（3 轨并行，对齐 `use*` hooks，前置：`FS-1` + `FS-2` `[x]`）**
        - [ ] 轨 1（文件系统与进程）：迁出 `packages/std/src/{fs,process.zig,process_stdio.zig,child_process,os.zig,time.zig}` 至 RX/ZX + `FS-2` 绑定并物理删除 `.zig`
        - [ ] 轨 2（网络与 HTTP）：迁出 `packages/std/src/http` 至 RX/ZX + `FS-2` 绑定并物理删除 `.zig`
        - [ ] 轨 3（密码学与流压缩）：迁出 `packages/std/src/{crypto,zlib}` 剩余实现至 RX/ZX + `FS-2` 绑定，物理清零 `packages/std/src/**/*.zig` 并跑通全套 `std` / HTTP Gateway / Watch 回归
    - [ ] **`FS-4`：`packages/core` 底座原语与 `packages/napi` 全迁 RX/ZX（2 轨并行，前置：`FS-2` `[x]`，建议在 `FS-3` 验证后推进）**
        - [ ] 轨 1（`core` 最后 3 个 Zig 文件）：使用 `FS-2` 系统级内存/原子/SIMD 正式语言特性，按 `utf8.zig` → `memory/arena.zig` → `parallel.zig` 顺序逐文件先小范围 A/B 实测 `test-arena`、`ReleaseSafe`、并发压测与冷态 `main.json` 耗时/RSS 零回退后迁入 RX/ZX 并物理删除
        - [ ] 轨 2（`packages/napi`）：使用 `FS-2` C-ABI 导出正式语言特性迁出 `packages/napi/src/*.zig` 至 RX/ZX，跑通 Node N-API 回归测试后物理删除原 `.zig`
    - [ ] **`FS-5`：构建系统自举（`zxc` 编 `zxc`）与全栈终局验收（串行收口，前置：`FS-3` + `FS-4` `[x]`）**
        - [ ] 将根 `build.zig` 与各包 `packages/*/build.zig` 中的依赖图、多分区并发编译与测试调度迁入 `zxc` 自身 RX/ZX 构建定义（仅留最小冷启动引导入口）
        - [ ] 执行全栈依赖闭包审计：确认 `packages/{core,std,dsl,lint,pkgs,genz,compiler,cli,napi}` 自有手写 `.zig == 0`，外部仅保留 `zig` 编译器/链接器、Zig `std.*`（经 `FS-2` 绑定调用）、第三方 `packages/cli/zig-pkg/{aro,translate_c}` 与外围 `packages/{test,skills,website}`
        - [ ] 清缓存执行全栈三阶段自编译 `stage0 -> stage1 -> stage2 -> stage3`，验证 `stage2 == stage3` 逐比特一致、全量回归通过且端到端 `zray -> bin` 耗时/RSS 达标

---

## 终局加速专项（排在完全自举 FS-5 之后）：双层原生后端冲刺 < 10s 冷构建（[方案](zx_cold_build_10s_simd_backend_plan.md)）

- [ ] **`CB-3`：双层原生后端（前置：`FS-5` `[x]`；纯 RX/ZX + `FS-2` 系统原语实现，保留 Zig + LLVM 作为 Release/WASM/FPGA 发布通道）**
    - [ ] `CB-3a`：Copy-and-Patch（OOPSLA 2021）最小可行试点（覆盖 `calc.zx` 与 100 算术/控制流用例，实测 `< 50 ms` 冷编译与语义等价）
    - [ ] `CB-3b`：TPDE 风格（CGO 2026）单趟 SSA 原生后端核心（直接消费 `core` 紧凑拓扑 IR，12 核按函数并行直出 AArch64 / x86-64 机器码）
    - [ ] `CB-3c`：自包含 Mach-O（`aarch64-macos`）与 ELF（`x86_64`/`aarch64-linux`）`.o` 发射器及 Apple `ld` / `mold` 并行链接集成
    - [ ] `CB-3d`：双层后端模式（`--backend fast|llvm`）接入 `zxc build` 与自举构建 + 全量 `packages/test` 差分化等价验证
    - [ ] `CB-3e`：空缓存冷自举 `< 10s`（目标 `3–6s`）与用户冷构建 `< 150 ms` 终局验收（零外部 Zig 解包与 AMFI 扫签开销）及 Honest Floor 归档
