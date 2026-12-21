# zray 终局自举迁移任务清单（`todos_self_hosted.md`）

> **上位规范**：[自举完成标准](../rules/自举完成标准.md) · [工程执行与自举迁移方法](../WAY.md) · [分包自举计划总览](自举执行计划/README.md) · [越界写法治理清单](自举执行计划/越界写法治理清单.md) · [已完成任务归档](archive/todos.md) · [Carbon 诊断清单（已全量归档）](archive/todos_diagnosis.md)
> **使用说明**：本清单仅记录终局自举的待完成任务、前置依赖、保留边界与任务状态（`[ ]`），已完成条目定期归档至 [已完成任务归档](archive/todos.md)，不记录波次编号、执行流水账或验收日志（执行档案见 [自举执行计划](自举执行计划/README.md)）；发现任务不合理或边界调整时直接修改对应条目，完成后勾选 `[x]` 并在整理时移入归档。
> **终局薄宿主边界实证结论**：经对 `cli`（5.7kL）、`genz` 非 `uniqueness` 子目录（6.1kL）、`zx/modules` + `zx/ir`（8.5kL）、`rx/analysis/project/{mixed,history,constraints,source_graph}`（3.1kL）、`backends/zig` + `library` + `hardware`（3.9kL）及 `zx/frontend` + `zx/analysis`（2.8kL）合计 ~30,000L 现存生产 `.zig` 的实证盘点，上述域中 **97%+ 纯业务逻辑已全部自举至 RX/ZX**，余留代码主要为 FFI 列借用、`ArenaAllocator`/线程调度/`comptime` 类型反射及 OS/I/O 薄宿主接口。后续推进应聚焦架构级 `<Store>`/宿主收口、可整文件物理删除的高内聚切口及端到端 `zray -> bin` 100x 冷耗时与峰值 RSS 优化（已启用计划模式，先做计划再做事情：每次准备实施前须先建 `docs/自举执行计划/plans/` 独立待办计划文件，并发 worker 按计划执行并可根据实际反馈动态调整计划，严禁提交前倒补计划；生产 `.rx`/`.zx` 新增行数须 `≥ 3,000` 行才允许提交 Git；严禁任何为了凑行数而注水、重复样板、机械拆碎片/纯转发壳、搬移重命名刷新增或写死代码等作弊行为；已移除机械 Zig 删行数与删文件数硬门槛，验收强制要求提交实质性“工作量证明”并明确确认按完整模块/子系统端到端推进与验证，严禁靠 Zig 内部去重凑行数）。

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
    SJ["SJ-1..5 (置顶优先): ZX 正式 SIMD/位运算/可写缓冲 + 纯 RX/ZX 高性能 std:json"]
    BP["BP-1..5 (置顶优先): 内建/扩展属性全面下划线风格迁移 (67项, 5.4k文件)"]
    ST["ST-1..12: 高性能 SIMD 工具链与标准库全链路（分三批纯 RX/ZX 接入）"]
    SH0["SH-0: genz 存量越界清零"]
    SJ --> SH0
    BP --> SH0
    SJ --> ST
    SJ -.->|"提前收编 SIMD/位运算切面"| FS2
    ST -.->|"复用/并入标准库与编译器前端"| FS1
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

| 阶段         | 分组      | 涉及包/目录                                                                                                                                                                                                                        |                                     预计待消 Zig | 前置条件                                                                                                       | 可并行轨数     | 状态  |
| :----------- | :-------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -----------------------------------------------: | :------------------------------------------------------------------------------------------------------------- | :------------- | :---- |
| **SJ-1..5**  | `SJ`      | ZX 正式 `Vec<T, N>` SIMD/原生位运算/可写缓冲语言能力 + 纯 RX/ZX 高性能 `std:json`（`simdjson` 级）                                                                                                                                 | **置顶优先**（语言能力 + `stage0` + `std:json`） | **紧随当前在途任务，先于剩余 `SH-0`..`SH-6` / `FS-1`..`FS-5`**                                                 | 1–2 轨         | `[x]` |
| **STD-PA**   | `STD-PA`  | 标准库平台无关统一：移除 `std:path/posix`、`std:path/win32` 与 `std:url` 对外 `Platform` 枚举/入参，底层自动按编译目标平台处理（保留 `std:os` 只读查询）                                                                           |           **置顶优先**（紧随 `ST-2` 后立即清理） | 无（紧随当前在途 `ST-2` 提交后优先插队，先于 `ST-3..12`）                                                      | 1–2 轨         | `[x]` |
| **ST-1..12** | `ST`      | `std:utf/encoding/bytes/hash/float/rand/csv/compress/regex` + 编译器 `LineMap`/SWAR 关键字/Compaction 词法/Roaring 位图/内建 `memcpy`/`memcmp` 降级                                                                                |            三批分期（第一批已过独立纯 Zig 验证） | **紧随 `SJ-5`、先于剩余 `SH-0`..`SH-6`**（第二、三批各先独立纯 Zig 基准验证持平上游 C/C++ 再接入）             | **2–3 轨并行** | `[x]` |
| **CT-1..3**  | `CT`      | ZX 顶层常量数组、`0x` 十六进制、纯数值数组多列紧凑排版与 `*.const.zx` 行数放行 + `std:float/codec` 浮点查表去重/压缩收口                                                                                                           |                           语言/工具能力 + 表瘦身 | 紧随当前在途 `ST-5` 之后（先于剩余 `SH-0`..`SH-6`，不打断在途任务）                                            | 1–2 轨         | `[x]` |
| **G2-1..5**  | `G2`      | ZX 拉取式与双向生成器 `Cursor<Y, R?, N?>`（Effect-TS 核心能力底座，含 `yield ...` 委托返回值）                                                                                                                                     |              **置顶优先**（语言能力 + `stage0`） | **紧随当前在途波次，先于剩余 `SH-1`..`SH-6`**                                                                  | 1–2 轨         | `[x]` |
| **BP-1..5**  | `BP`      | 内建/扩展属性全面下划线风格迁移（67 项属性：ZX/RX 双名兼容 + `stage0` 晋升 → 5,439 文件分包迁移 → Lint/测试/文档同步 → 撤旧兼容 + 终局 `stage0`）                                                                                  |           **置顶优先**（语言命名统一，不迁 Zig） | **紧随当前在途提交收口，先于剩余 `SH-0`..`SH-6` / `FS-4`..`FS-5`（独立阶段，不与删 Zig 混编）**                | **2–3 轨并行** | `[x]` |
| **SH-0**     | `SH-0`    | `genz` 越界清零                                                                                                                                                                                                                    |                                         边界收口 | 无                                                                                                             | 1 轨           | `[ ]` |
| **SH-1**     | `SH-1`    | `pkgs` + `lint` + `dsl`（`packages/dsl` 已彻底退役，`syntax_adapter` 归并 `SH4-A`）                                                                                                                                                |                                          ~2,500L | `SH-0`（小包可提前试点）                                                                                       | **3 轨并行**   | `[x]` |
| **SH-2**     | `SH-2.1`  | `genz/{node,src,zx/{expressions,functions,state_value,...}}`                                                                                                                                                                       |                                          ~4,500L | `SH-0`                                                                                                         | **3 轨并行**   | `[ ]` |
| **SH-2**     | `SH-2.2`  | `genz/zx/uniqueness` + `genz/zx` 核心 + `module/frame`                                                                                                                                                                             |                                          ~6,700L | `SH-2.1`                                                                                                       | **3 轨并行**   | `[ ]` |
| **SH-2**     | `SH-2.3`  | `genz/{gateway,host,zx/tasks/worker}`                                                                                                                                                                                              |                                            ~530L | `SH-2.2`                                                                                                       | 1–2 轨         | `[ ]` |
| **SH-3**     | `SH-3.1`  | `compiler/zx/{frontend,analysis,ir}` + `verification` + `hardware` + `library` + `inputs`                                                                                                                                          |                                          ~8,300L | `SH-2.3`                                                                                                       | **3 轨并行**   | `[ ]` |
| **SH-3**     | `SH-3.2`  | `compiler/zx/modules/{parse_cache,semantic_cache,project/load}`                                                                                                                                                                    |                                          ~5,000L | `SH-3.1`                                                                                                       | **3 轨并行**   | `[ ]` |
| **SH-3**     | `SH-3.3`  | `compiler/zx/modules/{project/execution,delivery,project.zig}`                                                                                                                                                                     |                                          ~4,800L | `SH-3.2`                                                                                                       | 2 轨并行       | `[ ]` |
| **SH-4**     | `SH-4.1`  | `compiler/rx` 顶层 + `flow_compile` + `project/{prepare,flow}`                                                                                                                                                                     |                                          ~4,050L | `SH-1` (`dsl`) + `SH-2`                                                                                        | 2–3 轨并行     | `[ ]` |
| **SH-4**     | `SH-4.2`  | `compiler/rx/analysis/inference`                                                                                                                                                                                                   |                                          ~6,500L | `SH-4.1`                                                                                                       | 2–3 轨并行     | `[x]` |
| **SH-4**     | `SH-4.3`  | `compiler/rx/analysis/project/{constraints,mixed}` 其余                                                                                                                                                                            |                                          ~6,700L | `SH-4.2`                                                                                                       | 2 轨并行       | `[ ]` |
| **SH-4**     | `SH-4.4`  | `compiler/backends/zig/{modules,library,cache,output}`                                                                                                                                                                             |                                          ~2,916L | `SH-2.3` + `SH-3.3`                                                                                            | 2 轨并行       | `[ ]` |
| **SH-5**     | `SH-5.1`  | `core` 10 张 IR 表 + 37 个 `memory/*.d.zx` 清零                                                                                                                                                                                    |                                          ~5,500L | `SH-2 + SH-3 + SH-4`                                                                                           | **3 轨并行**   | `[ ]` |
| **SH-5**     | `SH-5.2`  | `cli/{rx,watch,compilation,build/native}`                                                                                                                                                                                          |                                          ~3,868L | `SH-3.1`（可并行 `SH-4`）                                                                                      | **3 轨并行**   | `[ ]` |
| **SH-5**     | `SH-5.3`  | `cli/{library,lint,package,backend,publication,main}`                                                                                                                                                                              |                                          ~2,800L | `SH-5.2`                                                                                                       | **3 轨并行**   | `[ ]` |
| **SH-6**     | `SH-6`    | `build/` 精简 + 依赖闭包审计 + 终局三阶段不动点                                                                                                                                                                                    |                                    ~3,000L+ 归档 | `SH-5.1` + `SH-5.3`                                                                                            | 串行收口       | `[ ]` |
| **FS-1**     | `FS-1`    | `packages/std` 纯值算法（`json`/`url`/`path`/`querystring`/`encoding`/`math`/`bytes`/`string` 等）                                                                                                                                 |                                   `std` 纯值全清 | `SH-6`（排在最后）                                                                                             | **3 轨并行**   | `[x]` |
| **FS-2**     | `FS-2`    | 系统级内存/原子/SIMD 原语与 C-ABI 导出正式语言特性 + 类型化 Zig 标准库绑定                                                                                                                                                         |                              语言特性 + `stage0` | `SH-6` + `State & Hooks (S2/S3)`                                                                               | 1–2 轨         | `[x]` |
| **FS-3**     | `FS-3`    | `packages/std` 系统/IO/密码学（`fs`/`http`/`process`/`child_process`/`time`/`os`/`crypto`/`zlib`）                                                                                                                                 |                                   `std` 剩余全清 | `FS-1` + `FS-2`                                                                                                | **3 轨并行**   | `[x]` |
| **FS-4**     | `FS-4`    | `core/src/{utf8,memory/arena,parallel}.zig` + `packages/napi`                                                                                                                                                                      |                                底座 + N-API 全清 | `FS-2`（建议 `FS-3` 后）                                                                                       | 2 轨并行       | `[ ]` |
| **FS-5**     | `FS-5`    | 构建自举（`zxc` 编 `zxc`）+ 全栈依赖闭包终审 + 三阶段不动点                                                                                                                                                                        |                                     构建编排全清 | `FS-3` + `FS-4`                                                                                                | 串行收口       | `[ ]` |
| **CB-1/2**   | `CB-1/2`  | 冷构建并行化、开发态 Zig `-fno-llvm` 借力与 `packages/simd`                                                                                                                                                                        |                               性能专项（独立波） | 无（与功能/删 Zig 波分离）                                                                                     | **2–3 轨并行** | `[x]` |
| **GW-1..6**  | `GW-1..6` | Gateway 统一跨平台原生反应器（HTTP 优先 + 全协议 + 可选 PQC 后量子加密）                                                                                                                                                           |                        **优先接入**（紧随 `S6`） | 无（`GW-1` `[x]`，优先于 `CLI-brocli`/`SH-0`）                                                                 | **2–3 轨并行** | `[ ]` |
| **CB-3**     | `CB-3`    | 双层原生后端（TPDE / Copy-and-Patch，快冷通道 `< 10s`）                                                                                                                                                                            |                             原生后端（纯 RX/ZX） | `FS-5` `[x]`（排在完全自举之后）                                                                               | 2–3 轨并行     | `[ ]` |
| **EU-1..4**  | `EU-1..4` | 入口与多模块清单统一（应用入口统一 `.rx`、`cli` 碎片收敛、`pkg.yaml` `exports` 替代私有 JSON 清单）                                                                                                                                |                               架构收口（独立波） | `EU-1` 独立可做；`EU-2` 衔接 `SH-5`；`EU-3`/`EU-4` 衔接 `SH-6`/`FS-5`                                          | 1–2 轨         | `[x]` |
| **DX-1..6**  | `DX`      | 诊断文案清零与增强、CLI 源码定位、可写缓冲诊断前移、文档防漂移测试与 `genz` 脆弱点防退化                                                                                                                                           |                   代码质量与迁移效率（独立整改） | 无（可独立穿插于非功能大改窗口）                                                                               | 2–3 轨并行     | `[x]` |
| **M1..6**    | `M`       | `M1`–`M6` 全部已按深度源码核查定案排期（推荐顺序：`DX-1..6` → `M1` → `M6-1..5` → `M5-1..3` → `M2（M2-a + M2-b）` → `M3（方案 B，后置方案 A）` → `M4-轻`；详见 [zx_missing_features_proposal.md](zx_missing_features_proposal.md)） |                语言/编译器能力扩展（全部已确认） | 随 `DX-1..6` 与在途 `FS-3a` 后按推荐顺序分期推进（严禁引入 `M4-b` 与放开 `placement_candidate.zx:53-60` 守卫） | 按项分期       | `[x]` |

---

## 语言能力补齐与工具链专项（待完成项；已完成专项已归档至 [archive/todos.md](archive/todos.md)）

- [x] **内建/扩展属性全面下划线风格统一（`BP-1..5`；[方案](zx_builtin_properties_snake_case_plan.md)；置顶优先：紧随当前在途提交收口后独立执行、先于剩余 `SH-0`..`SH-6` / `FS-4`..`FS-5`，避免后续自举继续新增旧驼峰用法；纯命名统一不迁 Zig，严禁误改带括号方法调用与 `genz` 发射的 Zig 原生名）**
    - [x] `BP-1`（双名兼容接入与过渡 `stage0` 晋升）：在 `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/` 抽出共享属性名规范化函数（将 67 项旧驼峰映射到规范 `snake_case`），同步覆盖 ZX 15 文件与 RX 推导/条件收窄/`memo_deps_field`（`state_hooks/ast_lower/*.zx` 合成节点留待 `BP-2` 切换），补齐 67 项 `snake_case` 正反例与 RX `<If>` 收窄测试；通过 `smoke_stage1.py` 默认红线并执行三阶段不动点（`stage1 == stage2 == stage3`）晋升过渡 `stage0`
    - [x] `BP-2`（确定性迁移全仓 `.zx`/`.rx` 源码，前置：`BP-1` `[x]`，3 轨严格互斥并发）：编写跳过字符串/模板、方法调用 `(` 与字段声明的确定性脚本，先在 `packages/core`（78f / 180L）试点验证零误伤与 `zxc format --write` 幂等，再分 3 轨并发迁移 5,439 个 `.zx`/`.rx` 文件（14,738 行）——轨 A（`core`/`lint`/`pkgs`/`std`）、轨 B（`genz`/`cli`）、轨 C（`compiler`，同步切 `state_hooks/ast_lower/*.zx` 合成 `field` 为 `"is_null"`/`"is_not_null"`），每轨跑 `zxc format --write <路径>` 收口 90 列换行
    - [x] `BP-3`（Lint 提示、测试、脚本与文档同步迁移，前置：`BP-1` `[x]`，可与 `BP-2` 衔接，3 轨并发）：轨 A 更新 `packages/lint/src/syntax/style/shortcut/{const,std_call}.zx` 与 `projections/builtin/const.zx` 诊断文案为 `snake_case`；轨 B 迁移 `packages/test/`（93 个测试文件 + 37 个夹具）、`skills/simd-{json,toolchain}-benchmark/` 与 `scripts/test_repo_rules.py:341`；轨 C 同步更新 `rules/{代码规范,定时巡检与瓶颈分析规范}.md`、`docs/{zx,rx}_design_doc.md`、`packages/skills/rx/{编码约定,语法与检查速查}.md`、`packages/website/`（复核零残留）并在旧方案 `zx_ergonomics_and_builtin_properties_plan.md` 顶部标注迁移说明；主控验证 `shortcut_lint_test`、`builtin_properties_test`、`doc_examples_drift_test.ts` 与 `test_repo_rules.py` 全绿
    - [x] `BP-4`（正式下线旧驼峰兼容分支与锁死报错，前置：`BP-2` + `BP-3` `[x]`）：确认全仓非历史归档目录旧驼峰扩展属性残留 `== 0` 后，彻底移除 ZX/RX 全部 67 项旧驼峰兼容映射（不再接受 `.isEmpty` 等旧名），可选补充清晰迁移提示，并在 `builtin_properties_test.zig` 新增负向测试锁定旧驼峰必报错
    - [x] `BP-5`（终局三阶段不动点、终局 `stage0` 晋升与全量验收，前置：`BP-4` `[x]`）：清缓存执行 `stage0 -> stage1 -> stage2 -> stage3` 验证 `stage2 == stage3` 逐字节一致并晋升终局 `stage0`；空闲隔离跑通 `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`）、完整 `verify_tier1.py`、`zxc lint` 全仓零告警、`zxc format --check` 幂等、`unref == 0`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`
- [x] **ZX 拉取式与双向生成器 `Cursor<Y, R?, N?>`（[方案 §4](zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施)；**置顶优先排期**：紧随当前在途波次之后、先于剩余 `SH-1`..`SH-6`；`G0`–`G1` 已归档至 [archive/todos.md](archive/todos.md)；`G2-4` 晋升 `stage0` 前自举源码严禁使用且全程守住 `zxc-bootstrap <= 13.00 MB` 红线）**
    - [x] `G2-1`（单向 `Cursor<T>` 试点）：扩展 ZX 表达式级 `yield` 解析与 `Cursor<T>` 类型解析，在 `analyzer/expressions/traversal/cursor/` 落地单模块私有无栈标签联合状态机降级与单所有权仿射校验（零新 `TypeKind`/`ExpressionKind`），补齐 `packages/test/tests/generators/cursor/` 等价性 / `CountingAllocator` 零分配 / 反例套件
    - [x] `G2-2`（双向 `Cursor<Y, R, N>` 核心）：支持 `Cursor<Y, R>` 与 `Cursor<Y, R, N>`、合成 `$CursorStep`（`Yielded: Y | Done: R`）、`start()` / `next(reply)`、表达式级 `const v = yield req`、分支与嵌套 `loop` 跨 `yield` 存活变量打包、`try` 错误集透传，以及 Effect-TS 风格纯 ZX Mock 解释器端到端测试
    - [x] `G2-3`（跨模块、子流程委托与 RX 驱动）：打通跨模块导出 `Cursor`（含 RX 混合工程）、带返回值 `const r = yield ...sub(args)` 静态展平内联，以及 RX `<Loop>` + `<Switch>` 驱动 `Cursor` 对接真实能力/`State` 的端到端测试
    - [x] `G2-4`（`stage0` 晋升与冷态实测）：执行一次 Tier 2 三阶段不动点（`stage1 == stage2 == stage3`）晋升新 `stage0`，同步补测 `calc.zx` 与自举全冷 `zray -> bin` 耗时与峰值 RSS
    - [x] `G2-5`（Lint 启用、试点迁移与文档同步）：清洗 `prefer-cursor-step` 配置初始化对象误报并在 `zxc lint` 启用 G2 组规则（`prefer-cursor-step` / `prefer-cursor-machine`），完成 1 处代表性试点迁移且指标无回退，同步更新语言规范与 `packages/skills/rx/编码约定.md`
- [x] **State 与 Hooks 重设计：Store → State（[方案](zx_state_hooks_plan.md)；前置：P0 生命周期模型收口；已完成阶段 `S0`–`S3` / `T-clean` / `H-clean` / `H-barrel` / `S2-rev` 已归档至 [archive/todos.md](archive/todos.md)；`S4`–`S6` 每阶段为独立功能波，与 P0 / ABI / 性能波及其它语言能力方案分离；对应阶段新 `stage0` 晋升前自举源码严禁使用新语法）**
    - [x] S4：在现有三纪元回收（`promote_T` / `evacuate_T`，Carbon S3-A1 已实现）基础上增强：按 slice 独立记账与疏散、可选暂存区整块收编；位置局部状态 `useState(initial)` / `useReducer` / `useMemo`（身份 = RX `<Call>` 位置 + hook 序号，`{ key, capacity }` 基于内建 `Map` 的 LRU）；10⁶ 次更新 RSS 平台测试不高于现有 promote 路径
    - [x] S5：保留现有无锁快照读，`Parallel` 由“一律禁止 setter”改为按 effect 行判定冲突；flat combining 仅在基准有收益时启用；`createListener` / `useEffect`（提交后执行，编译期检测监听环）/ `Emit` 订阅调度；Gateway `useRequest` / `useSignal` / `useDeadline`；线程数超过 `MAX_READER_SLOTS = 128` 时报错；HTTP Gateway 多线程基准
    - [x] S6：一次性迁移存量 47 个 `.store.rx`（cli 29 / pkgs 1 / test 17）与全部 `$store` / `setter`，删除旧 Store 语法；同步修订 AGENTS.md 红线、`audit_wave.py` / `check_repo_rules.py` 门禁（`.state.zx` 计入原 `.store.rx` 防退化项）、`rx_design_doc.md`、`zx_design_doc.md`、`rules/RX开发约定.md`、`packages/skills/rx/编码约定.md`，归档 `2026-10-05/Store设计.md`；Tier 2 全量验收一次
- [x] **测试聚合器修复**：修复 `packages/test/build/consolidate.zig` 的 `addConsolidatedTest`（Zig 0.17 跨命名模块 `comptime { _ = @import("sN"); }` 不自动触发子模块 `test` 块，改用 `addTestRun`/`addMultiTestRun` 及单模块 `group_root.zig` 恢复全部聚合测试集与 `runtime.zig` 537 套实跑并物理删除 `addConsolidatedTest`）；修复 `test-rx-parallel-inference` 中存量 `owned_input` 多线程未加锁竞争导致的 OOM 分配失败双释放（`ahead.zig` `SyncedAllocator`），以及 6 项既有测试夹具/网关/所有权问题（`manifest_resources.zig` 对接 `parsePackageManifest`/`scanManifestLayout`、`url_api_native`/`emit_floating_tests` 传值 ABI、`url_api_library` 移除过时 `u8[]` UTF-8 转串、`process_entry/run_test.ts` 对齐新版 `--result` 诊断、`std/gateway/{backend_kqueue,backend_linux}` 修复 >8KB 报文 `peer_eof` 误截断与 HTTP 400、`collections/iterate` 与 `collections/iterate_calls` 对齐所有权与零步零拷贝别名）
- [x] **入口与多模块清单统一：应用入口统一 `.rx`、库与内部构建收口至 `pkg.yaml` `exports`（[方案](zx_entry_and_manifest_unification_plan.md)；与性能波及删 Zig 波分离，不造空 `.rx` 壳子）**
    - [x] `EU-1a`：`pkg.yaml` `entry` 仅允许 `.rx`/`.gateway.rx` 并输出清晰迁移提示，移除 `workspace/const.zx` 冗余 `zx_extension` 与 `policy.zig` `main.zx` 微包装特例，同步 `pkg init` 帮助、文档、`test_repo_rules.py` 及 `27` 份测试夹具；`15` 组包管理/发布/检查/运行时套件 + `test:rules 49/49` 全绿，`library_test.ts` 前 `3` 组 `924` 条通过且 `pkg.yaml` 导出解析正常（无需新 `stage0`）
    - [x] `EU-1b-1`：修复 `cli/rx/collection` 多包/缓存依赖物理根判定（按所属 `package_scopes` 校验真实路径，不再错把已安装缓存包或工作区兄弟包当越界），并将 `build_modes`、`toolchain`、`zlib`、`targets`、`library_publish`、`compiled_packages`、`package_install`、`package_manifest`、`package_native` 共 Batch A 应用构建测试全部迁移至 `.rx` 入口；`18` 组套件 + `test:rules 49/49` 全绿
    - [x] `EU-1b-2`：迁移剩余 Batch B 应用构建测试（`collections/iterate*`、`formatting/zx/imports`、`incremental/*`、`loop_policy`、`import_paths`、`native/references/targets`、`plugins/bridge`、`runtime/{http,json,process_entry,stdio}`、`state/runtime_e2e`、`url/api/library_test`）至 `.rx` 入口，并在 `cli/compilation/entry.rx` 正式拒绝直接对非 `.rx` 入口做应用构建（保持 `--mode lib` 与 `lint`/`format` 完整支持），同步 `compile_commands.zx`、四语文档及 `cli_help_test.ts` 负向测试；`18` 组测试套件、`protocol_test.ts`（28/28）与 `test:rules 49/49` 全绿，`EU-1` 全部完成
    - [x] `EU-2`：收敛 `packages/cli/build/source.json` `150` 个碎片入口（67 `.rx` + 83 `.zx`）至 `52` 个入口（`46` `.rx` 顶级与有状态子系统工作流 + `6` `.zx` 常量/多导出聚合桶，彻底消除零散单函数 `.zx` 与未用入口），移除 `7` 处 `driver/*` / `observation/*` 临时 `"packages"` 映射仅余 `3` 个跨包别名，并以循环表精简 `cli/build/source.zig`；`cli` 构建耗时 `43.15s`、体积 `18,990,192 B`（相对 `18,989,344 B` 仅 `+848 B` / 零回退），`zxc lint` 零报错、`15` 组测试套件、`test:rules 49/49`、`unref=0` 全绿
    - [x] `EU-3`：以标准 `pkg.yaml`（`exports` + 工作区依赖 + `native_interfaces`）依次完成 `pkgs`（3 入口）→ `cli`（52 入口、清零最后 3 条包别名）→ `compiler`（4 分区清单、`source_packages.zig` 11 别名全清）替代；零私有字段污染公共 `pkg.yaml`，`cli` `18,990,192 B` 与三阶段冷自编译 `stage2 == stage3` 逐字节一致、`verify_tier1` 12/12、`test:rules`、`unref=0` 全绿（仅余 `compat_main.json` 桥接 `packages/test` 至 `EU-4` 退役）
    - [x] `EU-4`：迁移 `packages/test/build/{parser_programs,function_effects,loan_report,types_sharding}.zig` 及其 `*.ts` 生成器与 `report_unreferenced.zig` 测试夹具为标准 `pkg.yaml`（去除最后 2 条 `genz/scope_reads` 别名并改名 `linear.zx`），移除 `compat_main.json` 与 `manifest_loader`/`bind_interfaces`/`report_unreferenced`/`smoke_stage1.py` 中 `--manifest <*.json>` 私有 JSON 分支（非 YAML 返回 `UnsupportedManifestFormat`，仅保留原生标准库注册表 `packages/std/modules.json`），三阶段冷自编译 `stage2 == stage3` 逐字节一致并晋升新 `stage0`，`verify_tier1` 12/12、`cli` `18,990,192 B`、迁移测试夹具与 `test:rules` `49/49`、`unref=0` 全绿
- [x] **有限类型化错误返回 `throw`（`T-throw`；解锁 `FS-1` / `FS-3` 纯 ZX `std:*` `throws { ... }` 接口迁移）**：支持 `throw error.<Name>` 与 `throw <err>`（复用 `StatementKind.Result` + `Kind.ErrorSet` 表达式零成本降级，打通 `core/error_effects` 传播、`const [err, v] = try ...` 互操作、所有权/事务边界、`genz` 发射、`zxc format`/`lint`、`test-throw` 回归套件并晋升 `stage0`；晋升前自举源码严禁使用 `throw` 语法）
- [x] **ZX 正式 SIMD/位运算/可写缓冲能力补齐与纯 RX/ZX 高性能 `std:json`（[方案](zx_simd_json_plan.md) · [参考实现与基准套件](../skills/simd-json-benchmark/SKILL.md)；置顶优先排期：紧随当前在途任务之后、先于剩余 `SH-0`..`SH-6` 与 `FS-1`..`FS-5`，提前收编原 `FS-2` 的 SIMD 与原生位运算切面；遵循先试点再扩面与 `zxc-bootstrap <= 13.00 MB` 红线）**
    - [x] `SJ-1`（原生位运算、回绕/饱和算术与 `64×64→128` 宽乘）：在前端词法/语法、`core/expression_table`、分析器与结构化 `genz` AST/printer 全链路落地无溢出检查中缀位运算（`&` / `|` / `^` / `~` / `<<` / `>>`，遵循 Test262 禁无括号混用）、回绕/饱和算术（`+%` / `-%` / `*%` / 饱和减）、`.bitReverse`、`mulWide64` 与小端字读取（`readU32Le` / `readU64Le`），先以纯 ZX `number` SWAR + Clinger + Eisel-Lemire 数值解析试点验证精度与吞吐无退化
    - [x] `SJ-2`（正式语言级 SIMD 向量 `Vec<T, N>`）：对齐 [packages/simd/README.md](../packages/simd/README.md) 契约，扩展 `core/type_table` 与结构化 `genz` 降级（零 `RawCode`、零模板），支持 `Vec<T, N>` 值语义类型及 `splat` / `loadVec*` / `storeInto` / 按道运算与选择 / `shufflePrev` / `tableLookup16` (`tbl`) / `tableLookup16Or` (`tbx`) / `pairAdd` (`addp`) / `movemaskBulk64` / `prefixXor64` / `reduceMax` / `reduceOr`，覆盖 ARM64 NEON、x86_64 SSSE3/AVX2/PCLMUL 及 `-fno-llvm` 标量回退，先以纯 ZX 64B SIMD UTF-8 校验试点实测 `canada.json >= 120 GB/s` 与 `objdump -d` 无标量回退
    - [x] `SJ-3`（预分配可写局部缓冲、受控可信 UTF-8 切片与 `stage0` 晋升）：在 `genz/zx/uniqueness` 独占所有权校验保护下新增 `Array.withCapacity` / `Array.filled` 与原地写入（`buf[i] = v` / `appendAssumeCapacity`），并在 `packages/std` 内部受控提供前置 SIMD 校验后的可信 UTF-8 切片转换；完成 Stage 1 扫描 ZX 试点（`>= 11.0 GB/s`）及 Tier 2 三阶段不动点晋升新 `stage0`
    - [x] `SJ-4`（纯 RX/ZX 重写 `packages/std/src/json/`）：以 RX 显式编排管线 + 原子 ZX 内核迁移 [zsimdjson](../skills/simd-json-benchmark/zsimdjson/src/root.zig) 全套算法（64B Stage 1 索引、lookup4 UTF-8、Eisel-Lemire 数值、32B SIMD 字符串解码、扁平 Tape DOM、按需游标、编译期乱序键跳表结构体直写、`JsonValue` 兼容构建与 SIMD 转义/`minify`），同步彻底消除现行 [stringify_value.zx](../packages/std/src/json/stringify_value.zx) 在 `zxc build --mode app` 下的 `ownership-conflict`，保持 `execution_test.zig`（含零拷贝与 OOM 零泄漏）100% 兼容并补齐应用级 E2E 测试
    - [x] `SJ-5`（一致性与不退化量化验收）：运行 `skills/simd-json-benchmark/scripts/run_bench.py --assert-no-regression` 扩展四方实测，验证 `zray std:json` 跑通 448 份 `simdjson-data` 一致性测试且在 Apple M6 与 C++ `simdjson` / `zsimdjson` 同量级（在充分挖掘编译器与算法优化空间、已无明显继续优化空间的前提下，各项达到同机纯 Zig `zsimdjson` 实测的 **≥ 94%**、允许 **≤ 6% 误差**即达标，不要求逐项反超；参考基线：Tape `twitter >= 5.2 GB/s` / `gsoc >= 7.5 GB/s`、乱序结构体 `>= 5.2 GB/s`、`JsonValue >= 2.9 GB/s`、`stringify >= 2.8 GB/s`、`minify >= 12.5 GB/s`）及零标量退化反汇编证据
- [x] **标准库平台无关统一清理（`STD-PA`；置顶优先排期：紧随当前在途 `ST-2` 提交后立即执行，先于 `ST-3..12`；遵循 `AGENTS.md` 平台无关红线，保留 `std:os` 只读目标查询）**
    - [x] `STD-PA-1`（移除 `std:path/posix` 与 `std:path/win32` 导出）：从 `packages/std/modules.json`、`packages/std/src/root.zig`、`packages/compiler/build/standard_types.zig` 移除 `std:path/posix` 与 `std:path/win32` 注册与导出并删除 `packages/std/interfaces/path/{posix,win32}.d.zx`，对外仅保留单一 `std:path`（底层按编译目标 OS 自动适配）；同步将编译器 [packages/compiler/src/rx/analysis/project/source_graph/imports/file.zx](../packages/compiler/src/rx/analysis/project/source_graph/imports/file.zx) 中的 `std:path/win32` 改为统一 `std:path`
    - [x] `STD-PA-2`（移除 `std:url` 对外 `Platform` 枚举与参数）：移除 `packages/std/src/url/model.zx` 与 `packages/std/src/url/index.zx` 对外导出的 `Platform`（`Posix` / `Windows`）枚举，去掉 `FilePath` 与 `FileUrl` 中的 `platform` 字段，并在 `packages/std/src/url/file/{from_path,to_path,to_bytes}.zx` 内部改为统一调用 `std:path` 与 `std:os.platform()` 按编译目标平台自动处理（不再导入 `std:path/posix` / `std:path/win32`）
    - [x] `STD-PA-3`（同步迁移测试、文档并验证）：将 `packages/test/` 中面向 `std:path/{posix,win32}` 与 `std:url` `Platform` 参数的测试迁移为统一 `std:path` 与无平台参数 `std:url` 测试（POSIX/Windows 双分支底层算法单测收敛至 `packages/std/src/path/` 内部 Zig 单测，不经 `std:path/{posix,win32}` 暴露），更新 `packages/compiler/README.md` 与相关用户文档，并通过标准库/编译器定向测试与静态检查
- [x] **高性能 SIMD 工具链与标准库全链路整合（[方案](zx_simd_toolchain_plan.md) · [基准套件](../skills/simd-toolchain-benchmark/SKILL.md)；置顶顺延排期：紧随 `SJ-5` 之后、先于剩余 `SH-0`..`SH-6` 依次推进三批；第一批已过独立纯 Zig 验证可直接接入，第二、三批各先独立纯 Zig 验证与基准持平上游 C/C++ 后再按完整子系统并入 RX/ZX；纯 RX/ZX 整合在已充分优化且无明显优化空间的前提下，统一允许相对同机纯 Zig 实现存在 ≤ 6% 性能误差即 ≥ 94% 达标）**
    - [x] `ST-1`（`std:utf` / `std:encoding` SIMD UTF 与 Base64/Hex）：基于 `SJ-2`/`SJ-3` 在纯 RX/ZX 落地 64B SIMD `validateAscii`/lookup4 `validateUtf8`/UTF-8↔16/32 转码与 Base64/Hex 编解码，消除 `core/utf8.zig` 非 ASCII 退化并补强 ARM64 NEON `ld4`/`tbl4` 路径
    - [x] `ST-2`（`std:bytes` 与编译器 `LineMap` 扫描原语）：在纯 RX/ZX 落地 `ByteSet` 双 `tbl16` 256B 查找、`countScalar`、`buildLineOffsets`、稀有字节对 `indexOf` 与大小写转换，并将编译器行号索引表构建接入 `buildLineOffsets`
    - [x] `ST-3`（`std:hash.rapidhash` 与 SWAR 关键字表）：复用 `SJ-1` 宽乘与小端字读在纯 ZX 实现 `rapidhash` V3 全家桶并在编译器词法前端落地 SWAR `u64` 关键字跳转表
    - [x] `ST-4`（`std:float` + `Dragonbox` 最短格式化）：将纯 ZX SWAR `fast_float` 与 `Dragonbox` 接入 `packages/std/src/float.zig`，并与 `std:json`（`SJ-4`）共享数值解析/格式化表格
    - [x] `ST-5`（`std:rand` 向量化 Xoshiro256++ 与运行时 CPU/FMV 分派）：落地纯值双 4 路 `Xoshiro256++` 批量字节生成，并在 `genz`/RX 打通一次启动只读 CPU 特性探测与多版本分派
    - [x] `ST-6`（第一批整批回归与不退化验收）：完成 `ST-1..5` 全量单元测试及相对 [run_bench.py](../skills/simd-toolchain-benchmark/scripts/run_bench.py) 基准对比，确保整合进 `zray` 后各算子在已充分优化、无明显继续优化空间的前提下达到同机独立纯 Zig `zsimd` 实测的 **≥ 94%**（允许 **≤ 6% 误差**）且无退化
    - [x] `ST-7`（Compaction SIMD 词法扫描器）：先以独立纯 Zig 基准验证吞吐持平上游 C/C++（借鉴 `Accelerated-Zig-Parser` 64B 并行空白/注释/引号/标识符边界位图与 `@ctz` 向量压缩跳过非 token 区间），再按完整子系统通过 RX/ZX 接入 `compiler` 词法前端
    - [x] `ST-8`（`std:csv` `simdcsv` 解析器）：先以独立纯 Zig 基准验证吞吐持平上游 C/C++（复用 `SJ-2` `pclmulqdq`/`pmull` 引号奇偶掩码与结构逗号索引），再按完整子系统通过 RX/ZX 实现高速 RFC 4180 CSV 读取
    - [x] `ST-9`（Roaring 三容器压缩位图）：先以独立纯 Zig 基准验证吞吐持平上游 C/C++ `CRoaring`，再按完整子系统通过 RX/ZX 在 `packages/simd/src/bitset.zig` 与编译器数据流/干涉图分析接入 Array / Bitmap / Run 三容器结构与 NEON/AVX2 集合运算
    - [x] `ST-10`（`std:compress` `libdeflate` SIMD DEFLATE/Zlib/Gzip）：先以独立纯 Zig 基准验证吞吐持平上游 C/C++（SIMD 最长匹配查找与多路并行哈夫曼解码，或先期受控静态基准对比后确定纯 ZX 移植路径），再按完整子系统通过 RX/ZX 接入
    - [x] `ST-11`（`std:regex` Vectorscan 移位掩码 SIMD NFA/DFA 与防 ReDoS）：先以独立纯 Zig 基准验证吞吐持平上游 C/C++（基于 `tbl`/`pshufb` 的向量移位掩码多模式流式匹配），再按完整子系统通过 RX/ZX 接入，排在主体与第二批收口后独立推进
    - [x] `ST-12`（`genz` 内建 `memcpy`/`memcmp` 尺寸分级向量化降级）：在 `genz` 对定长/可静态界定字节复制与比较按阈值自动展开为单指令向量移动或大块非临时流循环，排在主体与第二批收口后独立推进
- [x] **ZX 常量表语言/排版能力补齐与 `std:float/codec` 查表去重压缩（`CT-1..3`；排期：紧随当前在途任务之后、先于剩余 `SH-0`..`SH-6`；与性能及删 Zig 任务分离，自举源码使用新语法前需晋升引导器）**
    - [x] `CT-1`（十六进制整数字面量 `0x...` 与顶层常量数组 `export const`）：扩展 ZX 词法/语法、常量求值（解除 `packages/compiler/src/zx/analysis/constants/closure.zx` 仅允许标量的限制）与类型检查，支持 `0x...` 十六进制整数字面量及模块级静态只读标量常量数组 `export const table: T[] = [...]`，在 `packages/genz` 复用静态只读常量区发射路径（零运行时分配/拷贝）并补齐正反例单测
    - [x] `CT-2`（纯数值数组多列紧凑排版与 `*.const.zx` 常量表行数放行）：扩展 `packages/lint/src/layout/`（`zxc format` 与 `zxc lint`），在 90 列宽内对纯标量数值字面量数组支持多列紧凑对齐排版（保持普通业务数组 `>= 4` 项纵向排版不变）；同时在 `packages/lint/src/policy/filename.zx` 与 `packages/cli/src/cli/lint/policy/evaluate.zx` 注册 `.const.zx` 合法后缀，在 `packages/cli/src/cli/lint/source/length_diagnostic.zx` 对 `*.const.zx` 文件放行 360 行长度上限，并在 `zxc lint` 校验 `*.const.zx` 仅允许纯常量/类型/导入声明（禁止包含函数实现，防止借命名绕过业务文件行数限制），同步更新 `rules/代码规范.md` 与 `packages/lint`/`packages/cli` 回归测试
    - [x] `CT-3`（`std:float/codec` 查表合并/压缩与边界保护收口；前置：`CT-1` + `CT-2` `[x]`）：采用 Dragonbox 压缩查表（约 27 项基础缓存 + 乘法还原）或复用 `power_of_five` 推算 Dragonbox 64 位缓存，删除 `dbox64_words_0..4.zx` 与 `dbox64_cache.zx` 手工 `if` 区间分派；利用 `CT-1`/`CT-2` 将 `power_words_0..4.zx` + `power_of_five.zx` 与 `dbox32_cache.zx` 合并为单一 `*.const.zx` 十六进制顶层 `export const` 常量表，统一消除冗余越界分支（同步可选清理同仓同类函数内大表如 `packages/cli/src/cli/standard/path/windows/uppercase.zx`，自举源码采用前先刷新引导器）；验收 6,213 组 Dragonbox + 5,033 组 `fast_float` + 448 组 `std:json` Oracle 全绿，且空闲隔离基准 `parse_canada_floats` / `format_canada_floats` 保持同机 `zsimd` `>= 94%`（`<= 6%` 误差）

---

## Gateway 统一跨平台原生事件反应器与全协议收口（**优先接入**，紧随 `S6` 完成；[方案](zx_http_gateway_reactor_plan.md)）

> **硬门禁（测试与 Benchmark 分开、整段实现后一次性上限寻顶验收）**：由于开发机仅覆盖 macOS 且 CI 单轮耗时较长，**测试（`gateway-test.yml`）与压测（`gateway-bench.yml`，纯 `workflow_dispatch` 手动触发）拆为两条独立流水线**——开发过程中只在本地跑编译、交叉编译与 macOS 测试，避免频繁触发长耗时 CI；待 **`GW-2`–`GW-4`（HTTP 全量）、`GW-5`（多协议扩展）及 `GW-6`（可选后量子加密）各自整段实现收口后，再一次性集中通过 GitHub Actions 在 Linux（x64/ARM64，`io_uring`/`epoll`）与 Windows（`windows-2025`，`RIO`/`IOCP`）跑完一次完整测试与一次完整 Benchmark**。**Benchmark 一律采用自适应上限探测模式（`--mode ceiling`：`--ramp` 并发爬坡 + `--pipeline-ramp` 流水线扫频 + `conn_ceiling.py` 最大长连接寻顶，自动摸清吞吐天花板、峰值带宽、零错误上限、最大并发连接数与过载拐点，严禁只跑固定低并发点测）。**

- [x] **`GW-1`：独立跨平台原生反应器验证实现与 GitHub Actions 三端测试/基准流水线**
    - [x] 在 `skills/http-gateway-benchmark/native_reactor/` 实现统一 HTTP/1.1 协议核心（动态 64 槽分块池 + worker 级上限保留 `ArenaAllocator`）及三端后端：macOS `kqueue`、Linux `io_uring`（首选）+ `epoll`（自动降级）、Windows Winsock `RIO` over `IOCP`（首选）+ 标准重叠 `IOCP`（自动降级）
    - [x] 拆分为独立的 `.github/workflows/gateway-test.yml`（快速测试）与 `.github/workflows/gateway-bench.yml`（按需三档压测）配合 `test_reactor.py` / `run_ci_bench.py`，并在 Linux（x86_64/arm64）、Windows（x86_64）与 macOS（arm64）一次性跑通原型测试与基准对比
- [x] **`GW-2`：消除现行 `genz` Gateway 5 项热路径瓶颈**
    - [x] 移除 `keep_alive.zx` / `header_timeout.zx` / `body_timeout.zx` / `timeout.zx` 每请求 3 次 `setsockopt`；已知响应体长度直走 `Content-Length` 替代强制 `respondStreaming`；开启 `TCP_NODELAY`/`SO_NOSIGPIPE`、放开 `max_requests_per_conn` 并复用连接级/worker 级请求缓冲
- [x] **`GW-3`：在 `packages/genz/src/analysis/gateway/` 与 `packages/std/` 正式接入三端编译期静态分派原生事件反应器（协议无关底座 + `http` 适配器）**
    - [x] 将底层抽象为协议无关通用传输反应堆 `Reactor(comptime ProtocolHandler)`（统一复用 `io_uring`/`epoll`、`kqueue`、`RIO`/`IOCP` 事件循环、64 槽动态池、`WorkerScratch`、背压与超时取消），在其上零开销单态化接入 `http` 适配器，完整对接 `useRequest` / `useSignal` / `useDeadline` 与 `State` 并发读写，通过本地 macOS + 三端交叉编译检查
    - [x] 落地 `GW-1` CI 实测定位的两项大包专项优化：Windows `RIO` 为 `> 8 KB` 报文配 `64–128 KB` 注册大槽或直连 `IOCP` 发送路径；Linux 消除 `dyn_write` 二次堆分配与复制，改为 worker 缓冲直接分段/`writev` 零拷贝写出
- [x] **`GW-4`：HTTP 实现收口后一次性通过 GitHub Actions 跑通全量测试与三档 Benchmark**
    - [x] 在 `GW-2`–`GW-3` 全部代码合并完成后，一次性触发 `gateway-test.yml` 与 `gateway-bench.yml` 在 Linux（`io_uring`/`epoll`）、Windows（`RIO`/`IOCP`）和 macOS 上对正式 `zray` Gateway 编译产物跑通全套测试与微基准/一般业务/高压大包三档基准（确保持平或反超 `zig_std`、0 错误且低 RSS）
- [x] **`GW-5`：基于同一原生事件反应器的全协议适配扩展（紧随 `GW-4` HTTP 全量验收后推进，对齐 RX `Protocol` 枚举；全部协议完成后再一次性跑 Linux/Windows 测试与上限探测 Benchmark）**
    - [x] `GW-5a`（`websocket`）：在 `Conn` 状态机中支持 `HTTP/1.1 Upgrade: websocket`（`101 Switching Protocols`、`Sec-WebSocket-Accept` 握手）、全双工 RFC 6455 帧编解码（掩码、分片、`Ping`/`Pong`/`Close`）与 `<Gateway protocol="websocket">` 对接及万级长连接压测
    - [x] `GW-5b`（`tcp`）：直连 `Reactor` 提供零拷贝原始/定界二进制流字节适配器，支持 `<Gateway protocol="tcp">` 高吞吐自定义二进制协议与背压控制
    - [x] `GW-5c`（`mqtt`）：接入 MQTT 3.1.1/5.0 可变长报头/主题路由状态机与低内存海量 IoT 心跳长连接（复用 64 槽分块池每连接 ~16 KB 预算）
    - [x] `GW-5d`（`grpc`）：在共用传输层上接入 HTTP/2 多路复用帧状态机、HPACK 头部压缩与 gRPC 5B 前缀载荷帧，支持 `<Gateway protocol="grpc">` 流式与一元 RPC
    - [x] `GW-5e`（`udp` / `kcp` / `quic` 游戏与超低延迟 UDP 协议簇）：扩展 RX `Protocol` 枚举加入 `udp`、`kcp`、`quic`；在统一反应器扩展三端批量 UDP 数据报通道（Linux `io_uring` `recvmsg`/`sendmsg` + `recvmmsg`/`sendmmsg` 兜底、`kqueue` UDP、Windows `RIO` `RIOReceiveEx`/`RIOSendEx` over `IOCP`），依次落地原生 `udp`、游戏实时 `kcp`（快速重传/非延迟 ACK ARQ）与 `quic`（多路复用流 + 不可靠 Datagram / HTTP/3 / WebTransport）
- [ ] **`GW-6`：协议上层可选后量子安全加密与混合 PQC 传输（零外部 C 依赖，防“先截获后量子解密”；`GW-6a/6b` `3cc022f6c` 已过 GitHub Actions 4/4，`GW-6c` `fe3fe6b05` 本地与 4 目标交叉编译全绿，因 GitHub Actions 外部 0s `startup_failure` 暂待 CI 恢复后补跑一次四端测试与 `--mode ceiling` Benchmark）**
    - [x] `GW-6a`（纯 Zig 后量子密码底座）：直接复用 Zig 0.17.1 内置 `std.crypto` 实现 `X25519 + ML-KEM-768/1024`（NIST FIPS 203）混合抗量子密钥协商、`ML-DSA`（NIST FIPS 204）抗量子身份签名与 `AEGIS-256` / `AES-256-GCM`（256-bit 抗 Grover 算法）就地零拷贝加解密，经 `comptime` 开关保证未开启时零体积、零运行时开销
    - [x] `GW-6b`（协议无关上层端到端量子加密信封）：作为位于应用/帧载荷与传输层之间的可选 `ProtocolOverlay`，同时兼容 `http`、`websocket`、`tcp`、`mqtt`、`grpc`、`udp`、`kcp` 与 `quic`，支持前向保密会话密钥自动重协商（Rekey）并在穿越普通中转/明文网关时保留端到端加密语义
    - [x] `GW-6c`（传输层标准混合后量子 TLS 1.3 / QUIC 集成）：在 `<Gateway>` 开放声明式开关（如 `security="none|pqc_envelope|tls_pqc_hybrid"`），对接标准 `TLS 1.3 (X25519MLKEM768)` 与 `UDP/KCP/QUIC` 数据报加密并补齐三端加解密吞吐/握手延迟基准门禁
- [x] **通用 CLI 标准库 `std:cli`（参考 Brocli）与 `zxc` 命令注册/帮助自动生成重构（[方案](zx_cli_brocli_plan.md)；`B1` 打通纯 RX/ZX 源码型 `std:*` 加载机制并晋升 `stage0`，同步为 `FS-1` 铺路，`B2`–`B4` 无需新 `stage0`；排在 `S4`–`S6` 收口之后、`SH-5.2`/`SH-5.3` 之前执行，严禁与编译器主干功能/性能波混编）**
    - [x] `B1`：扩展 `packages/std/modules.json` 与标准库加载器支持纯 RX/ZX 源码型 `std:*` 模块，在 `packages/std/src/cli/` 实现 `std:cli`（Schema 声明、扁平无递归命令树、通用解析与跨选项校验、Brocli 风格自动帮助/Usage/精准报错与 `commandsInfo` 元数据，0 新增 Zig/0 `.d.zx`）、补齐 `packages/test/tests/standard/cli/**` 单测快照并晋升 `stage0`
    - [x] `B2`：在 `packages/cli` 通过 `import ... from "std:cli"` 小范围试点迁移 `zxc pkg`（7 个子命令）、`check-rx` 与 `report-unreferenced`，同步消除 `main.zig` `check-rx` 硬编码用法、`package/manifest/init/options.zx` 原始 `in[1]` 下标及 `compiler/build/report_unreferenced.zig` 重复参数循环/`forward_args` 二次解析，实测编译耗时、峰值 RSS、产物体积与回归测试无回退
    - [x] `B3`：全量迁移 `<source>`/`build`/`format`/`lint`/`check`/`verify`/`fpga` 至 `std:cli` 统一命令注册表，物理删除 `package/command/{const,usage}.zx` 与旧 `arguments/` 手工扫描器，清除 `main.zig` 硬编码拼接与 `unreferenced.zig` CLI 解析循环，同步测试断言并补齐各级 `--help`/`-h` 与报错 E2E 测试
    - [x] `B4`：更新 `packages/std/README.md`、`packages/cli/README.md` 与 `packages/website/content/docs/*/cli.md`，接入 `commandsInfo` 文档一致性核查并对齐 `FS-1` 源码型 `std:*` 复用契约

---

## 性能加速专项：冷构建并行化、开发态 Zig 自托管借力与 packages/simd（[方案](zx_cold_build_10s_simd_backend_plan.md)）

- [x] **`CB-1`：`zig -> bin` 并行度/长尾治理与开发态 Zig `-fno-llvm` 借力（独立性能波，可立即可做，严禁与功能波或删 Zig 波混编）**
    - [x] `CB-1a`：统一全仓 5 处 `build.zig` 的自适应分区默认值（`build.zig`、`packages/{compiler,cli,test,pkgs}/build.zig`；原生 `Safe/Small` 默认启用 `4` 分区消除 `2.42 GB` 单 TU 误编，实测 `N=8/12` 可降全冷至 `102.8s/98.2s`，但因每分区复制 ABI/封装 `zxc-bootstrap` 膨胀至 `13.22/13.77 MB` 触及 `13.00 MB` 上限且 `4x` LPT 溢流权重无效，现锁 `CAP=4` 待 `CB-1c` 缩减 ABI 体量后再上调）
    - [x] `CB-1b`：`bootstrap-stage` 接入平台系统链接器（复用 `cli/build/system_link.zig` Apple `ld` 替代 Zig Mach-O 链接器，验证三阶段确定性）
    - [x] `CB-1c`：解除 `zxc_bootstrap_host` / `zxc_host` 串行阻塞并将 `strip`/`unwind_tables`/`omit_frame_pointer` 下传 `standard`/`string`/`host-metadata`，配合 `packages/genz` 类型擦除 `zx.reserveExclusiveRaw` 缩减生成体积 `133 KB`（`N=4` 降至 `12.79 MB`、全冷 `94.98s / 1,118.8 MiB`，`N=8` 全冷从 `113.2s` 降至 `83.64s / 1,017.4 MiB / 13.19 MB`；因 Zig `OUTLINED_FUNCTION_*` 阻止 Apple `ld` 去重且 C-ABI 跨边界收窄反增体积，维持默认 `CAP=4` 以满足 `<= 13.00 MB` 红线）
    - [x] `CB-1d`：`zxc build --optimize debug` 在 `x86_64` 原生（且宿主平台链接器可用时）开放 `-fno-llvm` 快速路径并提供 `--backend=llvm|self-hosted` 覆盖开关；新增 `scripts/probe_zig_self_hosted.py` 3 项探针（实测 Zig `0.17.1` `aarch64-macos`：`main()` 超 `2 GiB` RSS 被 `OOM_GUARD` 击杀 at `2634.2 MB`、`@Vector/@reduce` 报 `CallAbiIterator.param(@Vector(16, u8))` 错误、仅 `std.hash` 通过，`UNLOCK_AARCH64_FNO_LLVM=no`），待 Zig `0.18+` 修复 `aarch64-macos` 阻断后再放开 `parser.zig`
- [x] **`CB-2`：`packages/simd` 向量化数据结构包与编译器热路径加速（独立性能波，先小试点 A/B 实测无回退再扩面，须带 `comptime` 标量回退以兼容 `-fno-llvm`，严禁向用户态 `packages/std` 暴露 `mutable_opaque`）**
    - [x] `CB-2a`：新建 `packages/simd/` 底座与 4 大核心原语（`SimdMap` 交错 `Entry` + ARM64 NEON 4-bit 掩码、`SimdScanner`、`SimdBitSet`/`DenseBitSet`、`SimdBlake3`，全带 `comptime` 标量回退）；`Debug`/`ReleaseSafe` 单测全过零泄漏，`ReleaseFast` 实测 `SimdScanner` `7.16–76.00 GB/s`（超 `>= 2 GB/s` 目标）、`SimdMap` `14.45–14.68 ns/op`（`2.07x–2.52x`，受 Apple Silicon L2 延迟下限约束）、`DenseBitSet` `1.98x`（`55M ops/s`）、`SimdBlake3` `2.27 GB/s`（与标准库 NEON 持平并逐字节一致）
    - [x] `CB-2b`：试点 1 — `SimdScanner` 接入 `core/src/utf8.zig`，同步在零依赖 `std/src/bytes/{fast,find}.zig` 与 `bytes.zig` 落地 16B NEON `shrn` 扫描及 `has_working_vector_reduce` 标量回退，并将 `rx/syntax/{until,starts,comment,whitespace}.zx` 四处逐字节循环迁至 `std:bytes`（保留严格 XML 空白/双连字符语义）；实测 `main.json` `wall=9.98s` / `infer=2715ms` / `max_rss=334MB` / `bin=12.79MB`（无回退且 `infer` 微降 `-50ms`），`test-standard-runtime`/`test-rx-text`/`test-standard-cli`/`test-rx-cli`/`test-bytes-index` 与 `test:rules 49/49` 全绿
    - [x] `CB-2c`：试点 2 — 保留全部纯 ZX 索引不变，将 `core/bytes/StringInterner`、`core.bytes.Map` 与编译器 7 处热查找表（`types/resolve`、`modules/project`、`mixed/state`+`module_compile`）迁至 `SimdMap` / SwissTable 16B NEON 分组探测（共享 `ControlGroup`、无算术溢出转 OOM 越界）；实测 `main.json` `wall=10.08s` / `infer=2758ms` / `max_rss=334MB` / `bin=12.79MB`，6 份清单输出与 `w454-stage3` **逐字节完全一致（`PARITY_EXACT=PASS`，除 `.zxc-inputs` 编译器版本戳）**，`simd` `Debug`/`ReleaseSafe`、`compiler test-rx`、`cli`、`test-arena`/`test-bytes-index`/`test-standard-cli`/`test-rx-cli`/`test-semantic-lint` 与 `test:rules 49/49` 全绿
    - [x] `CB-2d`：试点 3 — 补齐 `DenseBitSet.setAssumeCapacity` 及跨字边界单测，将核心与编译器 Zig 内部可达/访问/升级标记数组（`core/native_references.zig`、`rx/analysis/project.zig`、`rx/analysis/project/source_graph.zig`、`backends/zig/modules.zig`）迁至 `DenseBitSet`（保留纯 ZX `genz` 唯一性集合与跨 ZX ABI 切片不变）；实测 `main.json` `wall=9.92s` / `infer=2707ms` / `max_rss=333MB` / `bin=12.79MB`，6 份清单 `PARITY_EXACT=PASS` 且全仓 `[ownership-audit] total=0`、`simd` `Debug`/`ReleaseSafe`、`compiler test-rx`、`cli`、`test-arena`/`test-loop-string-copy`/`test-standard-cli`/`test-rx-cli` 与 `test:rules 49/49` 全绿
    - [x] `CB-2e`：试点 4 — 为 `SimdBlake3` 补齐 `Options`/`init(.{})`/类型级 `digest_length` 及 `std.Io.Writer.Hashing` 流式单测，并将 `compiler/build/resident/files.zig`、`verification/solver/cache.zig`、`cli/build/native.zig` 与 `cli/build/cache_identity` 接入 `SimdBlake3`，同步在 `packages/simd/README.md` 沉淀面向 `FS-2` 语言级 SIMD 原语的迁移接口契约（收口 `[x] CB-2`）；实测 `main.json` `wall=9.87s` / `infer=2697ms` / `max_rss=335MB` / `bin=12.81MB`，6 份清单 `PARITY_EXACT=PASS` 且 `[ownership-audit] total=0`、`simd` `Debug`/`ReleaseSafe`、`compiler test-rx`、`cli`（含宿主机 `cache-identity`）、`test-arena`/`test-standard-cli`/`test-rx-cli` 与 `test:rules 49/49` 全绿
- [x] `CB-cold-copy`：排查并修复空闲隔离 `copy_bytes.rx --no-cache` 冷构建耗时回退（历史 `13.84s` → `15.58s` → `18.26–18.97s` → `28.66s`，`530,432 B`）：实证定位唯一根因为 `packages/cli/src/cli/rx/collection.zig` `collectListenerPaths` 使用无剪枝 `std.Io.Dir.walk` 遍历整棵 `.zig-cache/` / `.git/` / `zig-out/` / `zig-pkg/` / `node_modules/`（仓内 `zxc check` 独占 `26.92s` / `sys 7.85s`，仓外仅 `0.02s`）；改为按栈逐层剪枝跳过忽略目录并在 `cli/loop_copy/{const,ignored_subpath}.zx` 补齐 `zig-pkg` 过滤后，空闲隔离仓内 `zxc check` 降至 `0.22s`、连续 3 轮 `copy_bytes.rx --no-cache` 降至 `4.04s / 3.98s / 3.99s`（空 `ZIG_GLOBAL_CACHE_DIR` 仅 `5.02s`，`530,432 B`），远优于 `<= 14.5s` 目标。

---

## SH-Phase 0：准入核验与存量越界逃生口清零

- [ ] **SH-Phase 0 完成**
    - [ ] **准备与 `genz` 存量越界清零**
        - 执行条件：其中 `evaluate/transform.d.zx`（`Lowering`）与 `ast/rows/expressions.d.zx`（`AstSink`）贯穿 `genz/src/analysis/` 以桥接 `genz/src/zx/*.zig` 与 `genz/src/node/*.zig`，其彻底移除依赖 `SH-2` 完成 `genz/src/zx/` 与 `genz/src/node/` 收口而非独立前置完成。
        - [ ] **轨道 `SH0-A`：清除 `genz` 仅剩 2 处 `mutable_opaque` 与 4 处非平台 `.d.zx` 回调（OWNS: `packages/genz/src`）**
            - [ ] 迁出 `packages/genz/src/analysis/expressions/evaluate/transform.d.zx` 中的 `mutable_opaque`（1 处）至纯 ZX 值转换
            - [ ] 迁出 `packages/genz/src/ast/rows/expressions.d.zx`（`mutable_opaque` 1 处）及 `ast/rows/{write,write_values}.d.zx`、`evaluate/collections.d.zx` 的剩余 4 个 `.d.zx` 原生声明至纯 ZX 表构建（已合入 `field_target` 至 `AstProjectionRows` 并删除 `readAstAddressRows` / `AstAddressRows` 跨分区钩子 `5 -> 4`，并落地纯 ZX SoA `packages/genz/src/ast/builder/` 合并与 `zx` 命名空间装配引擎试点 A）
            - [ ] 确认全仓非 `std` `mutable_opaque == 0`、`op_switch` 无回退

---

## SH-Phase 1：三大轻型包整包自举清零（`pkgs` + `lint` + `dsl`）

- [x] **SH-Phase 1 完成**
    - [x] **`SH-1`（并行组：3 轨完全并行，前置：Stage 0 `[x]` / 建议在 `SH-0` 后）**
        - 执行条件：3 个包相互独立且体量小（共 ~2,500L Zig）。
        - [x] **轨道 `SH1-A`：`packages/pkgs` 业务自举完成（OWNS: `packages/pkgs`；仅余薄 FFI 宿主 `pkgs/src/root.zig` 193L 至 `SH-5`/`SH-6`）**
            - [x] 将包清单校验、依赖图调度与 RFC 8259 JSON/索引/锁表解析全部吸收至 `pkgs/src/*.rx/*.zx`（`workspace.zig` 已移除），`std.json` 清零，仅保留薄 FFI/列借用导出入口 `pkgs/src/root.zig`（193L）
        - [x] **轨道 `SH1-B`：`packages/lint` 业务自举完成（OWNS: `packages/lint`；仅余薄 FFI 宿主 `lint/src/{root.zig 40L, source.zig 301L}` 至 `SH-5`/`SH-6`）**
            - [x] 将配置 JSON 格式化与全部语义判定/格式化适配器迁入 `lint/src/` 纯 RX/ZX，`std.json` 清零，移除未使用 `dsl` 依赖
            - [x] `lint/src/{root.zig 40L, source.zig 301L}` 仅余列借用/arena 薄宿主桥接，已跑通 `zxc lint` 全仓回归
        - [x] **轨道 `SH1-C`：`packages/dsl` 彻底退役与 `Gateway`/Schema 纯 RX/ZX 统一（`packages/dsl/` 已整目录物理删除，薄 XML 指针映射壳 `rx/syntax_adapter/root.zig` 307L 随 `SH4-A` 收口）**
            - [x] 将仅余 POD 类型 `ast.zig`/`diagnostic.zig` 移入 `compiler/src/rx/`，全量迁出 `Gateway` 与 `Module` schema 校验及数值/枚举解析至纯 RX/ZX（`rx/schema/tree/validate/`、`rx/schema/gateway/`、`rx/analysis/gateway/routes/`），整包物理删除 `packages/dsl/`（7 个生产 `.zig` 文件及构建清单）并清除全仓 `.dsl` 依赖

---

## SH-Phase 2：`genz` 代码生成器与唯一性分析全面自举（12,159L / 85f）

- [ ] **SH-Phase 2 完成**
    - [ ] **`SH-2.1`：AST 构建与表达式/值转换层迁入 RX/ZX（并行组：3 轨并行，前置：`SH-0` `[x]`）**
        - 执行条件：3 轨按子目录严格互斥拆分，总计约 4,500L，禁止跨轨修改共享 `node.zig` 签名（如需扩展接口，先单步对齐或留待 `SH-2.2`）。
        - [ ] **轨道 `SH2-A`：`genz/src/node/` 与 `render/builder` 收口（OWNS: `packages/genz/src/node`, `packages/genz/src/{render,node,builder}.zig`）**
            - [ ] 将 `node/import_payloads.zig`（363L）、`columns.zig`（153L）等剩余节点模块的数据构造与校验迁入纯 ZX + `ast` 生成模型（`node/import_module.zig` 164L 与 `NodeModuleCommit` 已物理删除，`node/import_payloads.zig` `Plain.{bind,rollback}`、`node.zig` `BinaryOperator.spelling`、`columns.zig` 无调用 append 辅助及 `blocks.zig` 冗余 `parts` 参数已清理）
            - [ ] 收口 `render.zig`、`node.zig`、`builder.zig` 中非 I/O 的声明排序/分批/块折叠逻辑至 RX/ZX，物理删除已空置的 `.zig` 子模块（`render.zig` 已合并共享 `BorrowedAst`/`chunksForSpan` 去重 `-61L`）
        - [ ] **轨道 `SH2-B`：`genz/src/zx/{expressions,functions,statements,invocation,construction}` 迁入（OWNS: `packages/genz/src/zx/{expressions,functions,statements,invocation,construction}`）**
            - [ ] 将 `expressions/{evaluate,requests}.zig` 与 `functions/{body,scope,context}.zig` 的剩余桥接缩窄至纯 RX/ZX（`expressions/system_op.zig` 752L 与 `expressions/parallel_map.zig` 389L 已全迁纯 ZX `analysis/{expressions/system_op,parallel_map}/` 并经既有 `LowerParallel` 接入且整文件物理删除，`statements/traversal/host.zig` 205L、`scope.zig` 217L、`scope/reuse.zig` 96L、`growth.zig` 154L 与 `DirectAstRange`/`MembersGet`/`ExecuteStatementTraversal`/`LowerScopeBindings`/`ExecuteTaskStart`/`GrowthDelivery`/`AppendReferences`/`EntryFlags` 已吸收并物理删除；`shouldBorrowInput`、`ValueMode`、非 worker `LowerTerm`、`StringAppendLoop.findMatch`、`resolveDispatch`/`effectiveMode`/`atomicMask` 及 `toggleMutable`/`restoreScope` 已并入 `LowerParallel` / `LowerFunctionBody` / `module/workflow/execute/`）
            - [ ] 将 `construction/publication.zig`（277L）端到端吸收进纯 RX/ZX 流水线并整文件 `git rm`（`invocation/execute.zig` 295L 与 `LowerInvocation`/`LowerIterationCall`/`Construction` 已吸收并物理删除）
        - [ ] **轨道 `SH2-C`：`genz/src/zx/{state_value,iteration_value,value_call,transform,collections}` 迁入（OWNS: `packages/genz/src/zx/{state_value,iteration_value,value_call,transform,collections}`）**
            - [ ] 迁出 `state_value/`（6f / 447L）、`iteration_value/`（`Iteration.Literals` 与 `IterationLiterals` 已吸收并瘦身 `root.zig`，`iteration_value/types.zig` 55L 与 `IterationTypesEmit`/`StateEntryEmit` 已吸收并物理删除）、`collections/workflow.zig`（81L）的迭代降级与值转换逻辑至 `analysis/` RX/ZX（`transform/execution.zig` 235L、`value_call/locals.zig` 119L 与 `ExecuteTransform`/`ValueBlockRegister` 已吸收并物理删除）
            - [ ] 物理删除上述子目录全部桥接 `.zig` 文件

    - [ ] **`SH-2.2`：唯一性求解器与 `genz/zx` 核心层自举（并行组：3 轨并行，前置：`SH-2.1` `[x]`）**
        - 执行条件：`SH-2.1` 落地后推进；涉及核心分析器 `uniqueness` 与 `zx/` 主干。
        - [ ] **轨道 `SH2-D`：`genz/src/zx/uniqueness/` 全面自举（OWNS: `packages/genz/src/zx/uniqueness`, `packages/genz/src/analysis/uniqueness`）**
            - [ ] 将 `driver.zig`、`visits.zig` 及摘要调度逻辑继续迁入纯 RX/ZX 拓扑求解流水线（`ahead.zig` 501L、`work.zig` 203L、`identity.zig` 113L 与 `row_output.zig` 56L 已物理删除，`Revisions`/`Work` 调度、`OpenRounds`/`VisitBatch`/`Replay.copyPlan` 与槽位结果提交已并入 `UniquenessProgram`/`UniquenessBodyVisit`/`UniquenessVisitReuse` RX/ZX，`UniquenessTypesIdentity`/`ContentIdentity`/`ReplayCreate`/`TraceAppend`/`TracePublication`/`ShortcutScan`/`ShortcutPublish`/`MemoWrite` 已退役或转为 `generated_genz_exports` 直调）
            - [ ] 仅保留极薄线程派发与原子状态数组读边界（严守保护目录 `analysis/uniqueness/atomic/` 红线），物理删除其余 `uniqueness/*.zig`
        - [ ] **轨道 `SH2-E`：`genz/src/zx/` 核心层清零（OWNS: `packages/genz/src/zx` 排除已分配子目录）**
            - [ ] 将 `expression_map.zig`、`types.zig`、`modules.zig`、`names.zig`、`references.zig`、`function_analysis/`、`render.zig`、`lower.zig` 等的核心映射/类型/导出组装逻辑完全收口至 `genz/src/analysis/`（`c_abi_exports.zig` 579L 已全迁纯 RX/ZX `analysis/module/workflow/execute/c_exports/` 并经 `LowerEntryDeclarations` 接入且整文件物理删除，`iteration.zig` 396L 与 `iteration/execution/frame.zig` 166L 已吸收并物理删除，`types.zig` `publishZxNamespace`/`DeclarationSpans` 与 `modules.zig` `threadNeededFor` 已由 `ast/builder/` 与 `module/workflow/execute/` 纯 ZX 接管，`LowerLoop`/`LoopFields`/`StoreState`/`ExecuteLoopLayout`/`StableTypeNames`/`PublicExports`/`string_append_program_needs_growth`/`reference_thread`/`scalar_type`/`borrow_eligible_input` 已退役）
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
            - [ ] 将 `zx/ir/`（522L / 4f：`validate`/`function`/`input`；`validate.zig` 中 `isValidCAbiType`/`validateCExports` `-48L` 已迁入 `IrValidation` 纯 ZX `c_exports/`）与 `zx/ownership/check.zig`（67L）迁入纯 ZX 校验器并 `git rm` 原 `.zig`
        - [ ] **轨道 `SH3-C`：`verification`、`backends/hardware`、`library` 与 `inputs` 业务 `.zig` 清零（2,030L+ / 12f，OWNS: `packages/compiler/src/{verification,backends/hardware,library,inputs,backends/execution_facade}`）**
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
            - [ ] 将 `project.zig` 中的工程装配、库签名汇总、缓存键构建与导出打包全链路吸收至 RX/ZX，物理删除 `zx/modules` 剩余 `.zig`（已将 `zx/modules/unreferenced.zig` 导出词法扫描、RX 别名引用、报告排序构建、路径重映射/归一化与格式化/JSON 序列化 5 组核心算法迁入 `zx/modules/unreferenced/` 纯 RX/ZX，减 `unreferenced.zig` `-319L`）

---

## SH-Phase 4：`compiler` RX 分析核心与 Zig 后端自举（~18,200L）

- [ ] **SH-Phase 4 完成**
    - [ ] **`SH-4.1`：RX 顶层管线、`prepare` 与 `flow` 编译自举（并行组：3 轨并行，前置：`SH1-C` `[x]` + `SH-2.3` `[x]`）**
        - 执行条件：依托 `SH1-C` 统一后的纯 ZX XML 解析与已落地的单次属性缓存，剥离 `rx` 顶层与 `prepare`/`flow` 巨型 `.zig`。
        - [ ] **轨道 `SH4-A`：`compiler/src/rx/` 顶层与 `syntax_adapter` 清零（~1,515L，OWNS: `packages/compiler/src/rx` 顶层排除 `analysis`）**
            - [ ] 将 `rx/modules.zig`（356L）、`rx/root.zig`（333L）、`rx/syntax_adapter/root.zig`（307L）、`rx/schema.zig`（305L）、`rx/steps.zig`（157L）迁入 RX/ZX 并 `git rm` 原 `.zig`（`rx/checks.zig` 275L 与整个 `packages/dsl/` 已物理删除，`Gateway`/`Module` 树校验逻辑已收口至 `rx/schema/` 纯 ZX）
        - [ ] **轨道 `SH4-B`：`rx/analysis/project/prepare.zig`（1,074L）与 `flow.zig`（648L）自举清零（OWNS: `packages/compiler/src/rx/analysis/project/{prepare*,flow*}`）**
            - [ ] 利用 `Map<K,V>` 与平铺列表将属性预解析、作用域图构建与控制流图降级迁入纯 ZX/RX，物理删除 `prepare.zig` 与 `flow.zig`（已迁入单模块属性解析 `parse_attr/`、`rewriteTx` 事务重写、合成 `<Dispatch>`/`<Emit>`/`<Provider>` 规划、`extractStoreGetters`/`state_identities`、可达压缩与 `.state.zx` 分区/依赖边规划、`expression` `Scope.pathText`/`resolveContexts` 及 `flow.zig` `refineFlowCase`/`hasWritableParallel`）
        - [ ] **轨道 `SH4-C`：`rx/analysis/flow_compile.zig`（716L）与 `rx/analysis/program.zig` 自举清零（OWNS: `packages/compiler/src/rx/analysis/{flow_compile*,program*}`）**
            - [ ] 将 RX 编排节点（`<Call>`/`<Loop>`/`<If>`/`<Switch>`/`<Parallel>`）到 `zx.ir` 的降级规则全面迁入 ZX/RX 并 `git rm`（已合并 `RxExecuteStatements`/`RxInlineExpression`/`RxProgramStoreBind`/`RxControlLayout` 为单一 `RxLowerProgram`，物理删除 `rx/analysis/program/statements.zig`，并吸收 `flow_compile.zig` `checkParallelGroup`/上下文包装、`module_compile.zig` 入口上下文规划与 `store.zig` ref 初始化选择）

    - [ ] **`SH-4.3`：`rx/analysis/project/{constraints,mixed}` 与 `rx/analysis/` 剩余收口（并行组：2 轨并行，前置：`SH-4.2` `[x]`）**
        - 执行条件：集中消灭千行大文件 `constraints.zig`（1,180L）与混合项目增量调度器 `mixed/`（`ahead`/`reuse` 等）。
        - [ ] **轨道 `SH4-F`：`rx/analysis/project/constraints.zig`（1,180L）全面自举清零（OWNS: `packages/compiler/src/rx/analysis/project/constraints*`）**
            - [ ] 进一步剥离 `constraints.zig` 剩余属性打包与宿主胶水并视入口收敛情况 `git rm constraints.zig`（已物理删除 `rx/analysis/project/contracts.zig` `-150L`，将合约解析 `contracts/resolve`、Store 字段类型解析 `store/type/resolve_fields` 与推理输入准备 `constraints/infer/prepare/*` 接入 `RxExecuteInference`，退役 `rx/analysis/facade` 11 项死/冗余操作，再减 `constraints.zig` `-134L`）
        - [ ] **轨道 `SH4-G`：`rx/analysis/project/mixed/`（`ahead`/`reuse`）与 `rx/analysis/` 剩余 `.zig` 清零（OWNS: `packages/compiler/src/rx/analysis/project/{mixed,*}`）**
            - [ ] 将红绿早期截断增量复用调度、重定位表构建与并发预取协调迁入 RX/ZX 并删除剩余 `.zig`（已将 `mixed/local_ref_sites.zig` 与 `store/resolve_refs.zig` 迁入纯 RX/ZX 并物理删除 `-165L`；已物理删除废弃 `.store.rx` 目录 `store/{initializer,prepare,layout,type}` 与 `store/initializer.zig` `-157L` 并迁出 `collectAppStateAliases`；已迁出 `mixed/local_states.zig`、`state_hooks`/`effect_hooks` 探测修补、`mixed/zx.zig` `collectImports`/`Callees.load`/`Cursor` 重映射与 `compileDispatch*` 规划、`mixed/ahead.zig` 上下文元组包装规划及 `mixed/listeners.zig` `collectListenerImports`/`resolveTargetDef`/`finalizeGroup` 规划至 `listener_plan/` 与 `state_hooks/` 纯 RX/ZX）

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
            - [ ] 待 `SH-2`–`SH-4` 清零后再切 `native_module`/`signature`/`symbol`/`contract`/`store` 等侧表至纯 ZX 契约类型并 `git rm` 上述 `.zig` 文件（同步将已收口的 `core/store_table/slot_kind.zx` 由路径前缀推断升级为 `Stores` 结构化 `SlotKind` 列）
        - [ ] **轨道 `SH5-C`：`core/src/{ir,syntax,columns}.zig` 与 `memory/*.d.zx`（37 声明）清零（OWNS: `packages/core/src`, `packages/core/interfaces`）**
            - [ ] 迁出 `columns.zig`（506L）、`ir.zig`（278L）、`syntax.zig`（258L）及 `memory/{rows,column_transfer}.zig`（856L）中为跨 Zig/ZX 表格适配而存在的桥接代码
            - [ ] 彻底清零 `core/interfaces/memory/*.d.zx` 全部 37 个临时内存表声明，仅保留白名单极薄原语（`arena.zig` / `parallel.zig` / `utf8.zig`）

    - [ ] **`SH-5.2`：`cli` 核心命令与实时构建宿主自举（并行组：3 轨并行，前置：`SH-3.1` `[x]`；可与 `SH-4` 后期并行）**
        - 执行条件：8,207L 自有 `cli` 代码中优先推进最重的 3 块核心子系统（共 3,868L），严禁触碰第三方 `cli/zig-pkg/{aro,translate_c}`。
        - [ ] **轨道 `SH5-D`：`cli/src/cli/rx/`（1,644L / 5f）与 `compilation/`（816L）自举（OWNS: `packages/cli/src/cli/{rx,compilation}`）**
            - [ ] 将 `zxc build`/`run`/`check-rx` 命令配置装配、目标三元组校验与编译状态流转迁入 RX/ZX/`<Store>`（已物理删除 `cli/src/cli/cache.zig` `-185L` 并迁入 `cli/compilation/cache/` 纯 RX/ZX；已物理删除废弃 `cli/src/cli/rx/store_types.zig` `-156L` 与 `cli/rx/checking/store/` 并清理 `rx_check_ops` 入口）
        - [ ] **轨道 `SH5-E`：`cli/src/cli/watch/`（1,077L / 6f）事件驱动会话自举（OWNS: `packages/cli/src/cli/watch`）**
            - [ ] 将增量文件失效、会话缓存复用与重启决策全数迁入 RX/ZX/`<Store>`，仅留最小 `kqueue`/`inotify` 系统事件读取 `.d.zx`（已迁出 `watch_event_paths`、`observation/directory/list.zx`、`digest.zx`/`presence.zx`/`read_receipt.zx` 至 `std:fs` 并清理 `observation/read.zig` `.List`/`.Digest`/`.BoundedText`/`.Access`、移除 `events.zig` 路径表重复、`git rm` `content_request.zx` 与删除死 `Snapshot.find`）
        - [ ] **轨道 `SH5-F`：`cli/src/cli/build/native.zig`（331L）与增量产物指纹自举（OWNS: `packages/cli/src/cli/build`）**
            - [ ] 将 Zig 工具链参数构造、LRU 产物清理、模块指纹计算与 `loop_copy` 源码收集迁入纯 RX/ZX，仅留子进程 `zig build-exe`/链接器与原子文件系统调用原语（已物理删除 `cli/src/cli/build/lru.zig` `-154L` 并迁出 `modules_fingerprint`、`loop_copy_collect` 与 `native_sources` 字符串字面量转义解码，瘦身 `native.zig` `-36L`、`native_sources.zig` `-24L` 与 `loop_copy.zig`；续迁 `isIgnoredProjectSubpath`、`collectProjectSourceFiles` 与 `shortcuts.zig` 诊断去重格式化至 `cli/loop_copy/` 纯 RX/ZX，再减 `loop_copy.zig` `-37L`、`shortcuts.zig` `-9L`）

    - [ ] **`SH-5.3`：`cli` 外围子命令与包管理自举收口（并行组：3 轨并行，前置：`SH-5.2` `[x]`）**
        - 执行条件：清理 `cli` 剩余全部业务 `.zig` 并把 `cli` `.d.zx` 边界压缩至纯 OS/进程/终端原语。
        - [ ] **轨道 `SH5-G`：`cli/src/cli/library/`（538L）与 `cli/src/cli/lint/`（384L）自举清零（OWNS: `packages/cli/src/cli/{library,lint}`）**
            - [ ] 将库发布分析打包与多路径 `fmt`/`lint` 调度器迁入 RX/ZX 并删除对应 `.zig`（已迁出 `cli/lint/batch/collect.rx` 至纯 `std:fs` 并清理 `batch.zig` 目录遍历；已将策略/Barrel/边界/微包装/文件名检查语法层迁入 `packages/lint/src/policy/`、`std:fs`+`@/standard/path` 文件系统与输出层迁入 `packages/cli/src/cli/lint/policy/` 并物理删除 `cli/lint/{policy,barrel}.zig` `-1,025L`）
        - [ ] **轨道 `SH5-H`：`cli/src/package/`（470L）包管理命令自举清零（OWNS: `packages/cli/src/package`）**
            - [ ] 迁出 `store.zig`/`manifest.zig`/`project.zig` 业务逻辑至 RX/ZX/`<Store>`，仅留 HTTP 下载与归档解压系统边界（已迁出 `store/cache/stamp/*` 校验戳计算与原子读写、清理 `store.zig` `-165L` 与 `.d.zx` 原生声明）
        - [ ] **轨道 `SH5-I`：`cli/src/cli/{backend,publication}`, `cli/src/host/`, `main.zig` 收口（OWNS: `packages/cli/src/{cli/backend,cli/publication,host,main.zig,arguments}`）**
            - [ ] 最小化 CLI 参数入口与宿主导出，核查 `cli` `.d.zx` 仅余 OS/文件系统/子进程最小原语（已迁出 `publication/stat_probe.zx`、`cli/rx` `reuse_root.zx` 与 `package/command/const.zx` 用法文本并瘦身 `publication/directory.zig`、`cli/rx/load.zig`、`main.zig`；`package/command/{const,usage}.zx` 与 `arguments/`/`main.zig` 参数路由将由前置 `CLI-brocli` `B2`/`B3` 彻底重构清理）

---

## SH-Phase 6：构建引导器精简、依赖闭包终审与三阶段不动点验收（`rules/自举完成标准.md`）

- [ ] **SH-Phase 6 完成（终局达标）**
    - [ ] **`SH-6`（串行终局收口，前置：`SH-5.1` + `SH-5.3` `[x]`）**
        - 执行条件：全仓业务迁移全部落盘后，集中清理构建引导壳、执行传递依赖闭包审计并跑通三阶段不动点全量验收。
        - [ ] **轨道 `SH6-A`：构建引导层精简与历史过渡桥清理（OWNS: `packages/compiler/build`, `packages/cli/build`, `packages/compiler/src/{root.zig,verified_compile.zig}`）**
            - [ ] 精简 `compiler/build/`（`parser`/`generate_parser`/`shared_generation`/`resident`/`partition`）与 `cli/build/` 中历史双轨适配代码，仅留 Zig `std.Build` 构建图驱动与常驻套接字 I/O 外壳
            - [ ] 审视并精简 `compiler/build/entries.zig` 入口清单至最小正交集（并与 `EU-3`/`EU-4` 协同，由标准 `pkg.yaml` `exports` 替代内部 JSON 清单）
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
    - [x] **`FS-1`：`packages/std` 纯值算法模块全迁 RX/ZX（3 轨并行；纯值且不依赖新系统原语的子模块（如 `querystring`/`url/search_params`）可复用 `B1` `"kind": "source"` 契约提前随 `SH` 推进，其余等 `SH-6` `[x]`，参见 `packages/std/README.md`）**
        - [x] 轨 1（文本与格式）：迁出 `packages/std/src/{json,querystring,encoding.zig,string.zig,bytes}`（非 SIMD 部分）至纯 RX/ZX 并物理删除对应 `.zig`（`querystring`、`json`、`encoding`、`string`、`bytes` 全部纯 ZX 实现均已完成三阶段不动点晋升并物理删旧 `.d.zx` 与可退场 `.zig`，仅留 `bytes/fast.zig` 作为 `bytes_backend` 供 `core`/`os` 共用至 `FS-3`/`FS-4`）
        - [x] 轨 2（路径与 URL）：迁出 `packages/std/src/{path,url}`（含 Unicode 映射数据表转为静态常量数组、`idna`/`search_params`/`ipv4`/`ipv6`）至纯 RX/ZX 并物理删除对应 `.zig`（`url/search_params`、完整 `url` 及 Unicode 18.0.0 IDNA、平台无关纯 ZX `std:path` 及 Unicode 17.0.0 静态表均已完成并全量物理删 `.zig` 与 `.d.zx`）
        - [x] 轨 3（数值与纯压缩帧）：迁出 `packages/std/src/{integer.zig,float.zig,math.zig}` 与 `zlib` 纯帧/校验逻辑至纯 RX/ZX 并物理删除对应 `.zig`（`std:zlib`、`std:math`、`std:float`、`std:integer` 全部纯 ZX 实现均已完成三阶段不动点晋升并物理删除全部对应 `.zig` 与 `.d.zx`）
        - [x] 跑通全量 `packages/test` 标准库回归与 `failing_allocator` 零分配用例，冷态编译指标无回退
    - [x] **`FS-2`：系统级内存/原子与 C-ABI 导出正式语言特性 + 类型化 Zig 标准库绑定（[方案](zx_fs2_system_cabi_plan.md)；前置：`State & Hooks (S2/S3)` + `SJ-1..3` `[x]`；SIMD 向量、原生位运算与可写缓冲能力已前移至 `SJ-1`–`SJ-3` 优先落地）**
        - [x] `FS-2a`：纯值级原语（`u32.toF32Bits` / `u64.toF64Bits`、`std/src/` 限定 `u8[].unsafeUtf8String`、`string`/`u8[]` `.sameStorage(b)`）全链路实现（前端语义、IR 校验、`genz` 结构化降级与正反例测试），并完成三阶段不动点晋升新 `stage0`，解锁 100% `FS-1`
        - [x] `FS-2b`：系统级内存与原子正式语言特性（`Atomic<T>`、`MemoryOrder`、`AlignedSlice<T, A>` / `PageRegion`、`spinLoopHint`），含完整前端语法、并发/内存安全校验、IR 表达、`genz` 降级与正反例测试，解锁 `FS-4` 轨 1
        - [x] `FS-2c`：C-ABI 导出声明正式语言特性（`export extern "c"` 语法、C-ABI 布局与类型校验、结合 `S3` `ref` 的句柄契约、IR 表达、`genz` 降级与正反例测试），解锁 `FS-4` 轨 2
        - [x] `FS-2d`：特权类型化 Zig 标准库绑定（`std.Io`/`std.posix`/`std.http`/`std.crypto`/`std.compress`/`std.process`）+ 规范文档更新与 Tier-2 三阶段不动点晋升新 `stage0`，解锁 `FS-3` 与 `FS-5`
    - [x] **`FS-3`：`packages/std` 系统 / I/O / 密码学模块全迁 RX/ZX（3 轨并行，对齐 `use*` hooks，前置：`FS-1` + `FS-2` `[x]`）**
        - [x] 轨 1（文件系统与进程）：迁出 `packages/std/src/{fs,process.zig,process_stdio.zig,child_process,os.zig,time.zig}` 至 RX/ZX + `FS-2` 绑定并物理删除旧 `.zig` 与 `.d.zx`
        - [x] 轨 2（网络与 HTTP）：迁出 `packages/std/src/http` 至 RX/ZX + `FS-2` 绑定并物理删除旧 `.zig` 与 `.d.zx`
        - [x] 轨 3（密码学与流压缩）：迁出 `packages/std/src/crypto` 剩余实现（`blake3`、`random`、`log`）至 RX/ZX + `FS-2` 绑定（`std:zlib` 与 `std:crypto` 19 个纯值密码学函数已全迁纯 ZX），物理删除全部旧高层 `.zig`（仅留 `src/sys/*` 特权薄绑定、`bytes/fast.zig`、`crypto/sha256.zig`、`simd.zig`、`request_context.zig` 与 `gateway/*` 留待 `FS-5`）并跑通全套 `std` / HTTP Gateway / Watch 回归
    - [ ] **`FS-4`：`packages/core` 底座清理与 `packages/napi` 瘦身收口（2 轨并行，按深度核查结论修订边界，见 [zx_missing_features_proposal.md](zx_missing_features_proposal.md)）**
        - [ ] 轨 1（`core` 底座边界收口）：零生产引用的重复 `packages/core/src/utf8.zig`（173L）已物理删除；`packages/core/src/memory/arena.zig`（315L，Zig `std.mem.Allocator` 虚表与裸指针边界）明确保留作 Zig 底层白名单；`packages/core/src/parallel.zig`（455L）的动态批处理职责随 `M2-b` 内建动态数据并行原语退场
        - [x] 轨 2（`packages/napi` 瘦身收口）：已物理删除 336L 废弃死代码 `packages/napi/src/{root,read,write,value}.zig` 并将 159L 纯 `.d.ts` 渲染器 `declarations.zig` 迁入纯 ZX（`packages/genz/src/analysis/host/node/napi/declarations/`），仅保留 185L 嵌入式 `.node` 胶水 `api.zig`（`M3` 方案 B）
    - [ ] **`FS-5`：构建系统自举（`zxc` 编 `zxc`）与全栈终局验收（串行收口，前置：`FS-3` + `FS-4` `[x]`）**
        - [ ] 将根 `build.zig` 与各包 `packages/*/build.zig` 中的依赖图、多分区并发编译与测试调度迁入 `zxc` 自身 RX/ZX 构建定义（仅留最小冷启动引导入口）
        - [ ] 在 `zxc` 原生构建 `packages/std` 落地后，将 `packages/std/src/gateway/` 中 1,994L 纯字节协议编解码器（`http1_parse`、`ws_codec`、`mqtt_codec`、`h2_hpack`）迁入纯 ZX 并同步更新跨平台网关测试入口（`.github/workflows/gateway-test.yml` / `skills/http-gateway-benchmark/native_reactor/build.zig`）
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

---

## 诊断、文档防漂移与稳健性专项整改（DX-1..6；依据 [迁移问题诊断](zx_migration_friction_diagnosis.md)）

- [x] `DX-1`：彻底清零编译器与 `genz` 过时 `<Store>` / `Store setter` 诊断文案（首轮清理外，`packages/compiler/src/` 仍残留 **37 处 `"Store"` 诊断文案**待全清：`write_slot.zx` 4 行、`binding.zx` 6 行、`read.zx`、`slot.zx`、`tasks/captures.zx`、`header/signature.zx`、`publication/entry/const.zx`、`rx/analysis/call/{issue,compiled_issue}.zx`、`flow_compile.zig`、`rx/analysis/project/*`、`rx/analysis/store/*`、`rx/schema/*`、`verification/*`，同步覆盖 `packages/genz/src/analysis/loop_copy/format.zx` 等全仓残留）
- [x] `DX-2`：补强类型、对象字段、参数数量、裸符号语法与 `export const`/RX 策略诊断（`coerce.zx` 与 `operators/binary.zx` 输出期望与实际类型；`objects/conform.zx` 与 `projections/field.zx` 输出缺失/多余/未知字段名；`atomic_target.zx` 等输出期望与实际参数个数；`parser/body/state/expect.zx` 及其调用方 `selection.zx`/`update.zx`/`match.zx` 统一补全 `"expected ..."`；修正 `analysis/constants/const.zx` 与 `rx/analysis/expression/parse_attr/policy_issue.zx` 误导文案）
- [x] `DX-3`：CLI 诊断渲染升级（在 `packages/cli/src/cli/compilation/output_issue.zx` 与 `cli/rx/checking/diagnostic.zx` 增加源码行切片与 `^` 下划线定位，并同步校验现有诊断快照测试）
- [x] `DX-4`：修复 `genz` 可写局部缓冲诊断与容量分析的 3 项已核实真实缺陷：（1）在 `loop_copy` 中新增专用 `MissingCapacity` 冲突原因，停止对 `[1, 2]` / `copy(xs)` 撒谎提示 `"wrap with explicit copy(xs)"`；（2）修复空数组 `[]` 的 `append*AssumeCapacity` 漏检：`[]` 在 `resolve.zx:122-126` 保持 `Knowledge.All` 以维持 MUST 格 `meet([], Array.withCapacity(n))` 惰性初始化缓冲（如 `std:{csv,json,zlib}`），同时新增 `loop_copy/is_empty_list.zx`（并在 `collect_body.zx` 按需加载 `localBindings`）精准拦截全路径必为空数组 `[]` 的 `appendAssumeCapacity`/`appendSliceAssumeCapacity` 并报 `MissingCapacity`；（3）对齐 `loop_copy` 与 `assume_capacity.zx` 之间的 `buffered_flag` / `!in.selected` 判定条件，并新增 `dx46_capacity_exhaustiveness_test.zig` 覆盖
- [x] `DX-5`：官方文档代码示例编译防漂移回归测试（在 `packages/test` 新增自动化校验，提取 `packages/skills/` 与 `docs/{zx,rx}_design_doc.md` 的可编译 `.zx`/`.rx` 代码示例并经真实 `zxc` 解析、分析与 `zxc lint` 校验，杜绝文档再次失真）
- [x] `DX-6`：`genz` 穷尽检查防退化补强与零新特性死代码/重复实现清理：（1）修复新增 `Kind.Atomic` / `Kind.AlignedSlice` / `Kind.PageRegion` 在 7 个 `genz` 分析文件被 `_ =>` 兜底静默吞掉的已核实缺陷（`state/{roots,has_list,small_value_table}.zx`、`state/borrowing/{collect,eligible_non_atomic,select,select_fixpoint}.zx`、`iteration/supported.zx`），同步补齐 `TypeKind`/`ExpressionKind` 穷尽检查或编译期断言、确保 `std:*` 源码单测覆盖应用级严格唯一性检查、保持 `qualify`/`trace` 迭代与归约路径栈帧/内存上限回归测试；（2）落地零新特性可直清的死代码与重复实现：物理删除 `packages/napi/src/{root,read,write,value}.zig`（336L 死代码）并将 `declarations.zig`（159L）迁纯 ZX、清理未用重复实现 `packages/core/src/utf8.zig`（173L）、删除重复死绑定 `std:sys/compress`（51L）与 `std:sys/crypto.sha256`（`packages/std/src/gateway/` 中 1,994L 纯字节协议编解码器因直接被 `packages/std/build.zig` 与纯 Zig 0.17.1 跨平台 CI 入口 `skills/http-gateway-benchmark/native_reactor/build.zig` 消费且 `bootstrap_tool.zig` 依赖 `/bin/sh -c` 无法在 `windows-2025` 独立执行，已调整至 `FS-5` 原生构建 `packages/std` 落地后统一迁移）
- [x] `DX-7`：修复 `errorEffects` 借用参数解引用编译回归、收口源码能力发布三份重复 Zig 桥接与排查冷构建耗时回升：（1）在 `packages/core/src/root.zig`（`errorEffects`）复用既有 `facade.DerefOne` 解引用 `*const Request` 并按参数形态传 `&request`，恢复 `test-zx-cancel-analysis`（`shape_test.zig`）编译与运行通过，同时核查 `test-native-references-library` 在 `ReleaseSafe` 下编译 SEGV 的触发条件（确认是否同属 Zig 0.17.1 `DIBuilder`/`-fstrip`）；（2）将 `packages/compiler/src/zx/modules/source_signature.zig`、`packages/compiler/src/zx/modules/project/execution/body.zig` 与 `packages/compiler/src/rx/analysis/project/mixed/zx.zig` 中三份高度重复的 `#__zx_cap_` 标签拼接与 `export capability`/`export hook` 校验逻辑（约 450L）抽取收敛为单一纯 ZX 共享辅助（保留极薄 Zig 绑定），并替代 `packages/compiler/src/zx/frontend/parse.zig` 中借用空 `.enumeration = &.{}` 与魔法成员名 `"capability"` 的脆弱编码；（3）在空闲环境下独立隔离复测 `copy_bytes.rx --no-cache` 冷构建耗时（确认相对此前 `13.84s` 升至 `15.58s` / `+12.6%` 的根因）与 `smoke_stage1.py` 首跑冷抖动来源（与功能及自举迁移波分离）
- [x] `DX-8`：私有函数保留参数名诊断与 `zxc lint` 前置拦截补强，以及消除能力类型 `"capability"` 魔法枚举名碰撞：（1）`packages/compiler/src/zx/analysis/analyzer/module/privates/resolve_params.zx:49-65` 对私有函数参数 `in` / `_` / `$*` 仅报 `"invalid parameter name"`（未指明具体保留原因与重命名建议），且 `packages/lint/src/` 缺失同类前置校验，导致 `zxc lint` 通过后直到自编译阶段才报错；须补全具体诊断文案（同步核查 `privates/resolve.zx:68-69` 与 `analyzer/admission.rx` 等处模糊 `"invalid ..."` 提示）并在 `zxc lint`（单一事实源）补齐私有函数保留参数名检查与正反例测试；（2）即使 `ast.Type.capability` / `NodeKind.Capability` 落地后，`resolving/source/{node,member}.zx` 仍将其折叠回单成员 `Kind.Enumeration` + 魔法成员名 `"capability"`（`core/src/type_table/model.zx` 尚无独立 `Kind.Capability` 或区分标记），且 `native/interface/hooks.zx:59-63` 与 `source_capabilities/resolve.zx:327-345` 各自重复了 `analyzer/capability/is_capability.zx:29-35` 的判定逻辑（会导致用户定义的单成员 `enum Foo { capability }` 被误判为能力类型）；须先统一复用 `is_capability.zx` 收敛三处重复判定，并独立评估为 `core/type_table` 内部表增加独立能力标记或 `Kind.Capability`（不涉及公开语法变更，若联动缓存/生成格式则单列验证并补 `enum Foo { capability }` 反例测试）
- [x] `DX-9`：修复多包/自举构建 `ownership-conflict` 恒报 `:1:1:` 与静态只读 `const` 误报 `SharedStorage`（并收口 `empty_*.concat` 绕写）：（1）`packages/compiler/src/backends/zig/library.zig:313-316` 用逻辑模块名 `program.functions.files[i]`（非物理路径）直接 `readFileAlloc(...) catch ""`，导致 `packages/genz/src/analysis/loop_copy/format.zx:10-11,59-80` 将 `span_start` 钳制为 `0` 并把所有行号/引用行号塌缩为 `1:1`；须经加载模块物理路径表解析真实源码路径（对齐 `verified_compile.zig:234-235`），缺失源码时显式回退字节偏移/提示而非伪造 `:1:1:`，并补多包构建行号回归测试；（2）`packages/genz/src/analysis/loop_copy/subsequent_witness.zx:164-215` 未识别模块级/导入只读 `const` 及字面量字节存储（如 `header_text.bytes`），误落入 `ConflictReason.SharedStorage` 并提示移入 `<State>`；须增只读常量冲突原因并精准建议 `copy(x)`，同时核查全仓 `packages/{genz,compiler}/src` 存量 31 处 `empty_*.concat(x).value` 绕写能否统一改回 `copy(x)`（已将 11 处标量/纯标量结构体绕写统一改回 `copy(x)` 并修复 `copy_value_{ptr,slice}_exprs.zx` 嵌套 ABI 切片 `@as` 缺陷；其余 21 处热路径 `u8[][]`/`Frame[]` 含 `ReadColumn` 保留浅拷贝以防深度 `copy(x)` 引发二次方分配或宿主底表拷贝）。
- [x] `DX-10`：消除类型失配 `expected Object, got Object` 盲区、收口 `library:` 作用域重复解析与补齐 `std:bytes.lastIndexOfText`：（1）`packages/compiler/src/zx/analysis/analyzer/expressions/describe_type.zx:245-249` 对无标签名义类型回退 `"Object"` 等泛称，且 `coerce.zx:88-104` / `operators/binary.zx:124-140` 报错前未引入 `nominal_origins`（现仅挂在 `types/resolve.zig:39`），须在类型失配诊断路径按需接入只读名义来源表（或匿名结构摘要），当 `expected_name == actual_name` 或跨模块名义 ID 不等时附来源模块/路径区分，并补跨库同名失配回归测试；（2）将 `packages/compiler/src/zx/analysis/analyzer/capability/find_method.zx:146-273` 手写的 127 行 `stripLibraryScopes` / `lastIndexOfText` / `sameStdPath` 收口为 `compiled/identity/` 共享 `unscope.zx`（与 `scope.zx:11` 成对）并复用规范化 `"std:..."` 来源，移除 ASCII 魔法数 `47`/`48`/`57`/`58`/`92`，同时在 `packages/std/src/bytes/` 补齐 `lastIndexOfText`（并顺带把跨模块同名用户能力来源消歧一并补齐）；（3）将 `packages/compiler/src/zx/ir/canonical/scopes/expression.zx:48` 等 4 处规范 IR 原始 `$lref.`/`$ref.`/`$store.` 字符串前缀判定统一收口为 `core/store_table/{model,slot_kind}.zx` 的 `SlotKind` 分类器（底层 `Stores` 结构化列升级随 `SH-5.1` `SH5-B` IR 表重构一并完成）。
- [x] `DX-11`：为 `genz` `copy(x)` 补齐纯标量聚合与外层骨架浅拷贝快路径并消除 `cli/build/source.zig` 手工文件清单重复（零新公开语法）：（1）`packages/genz/src/analysis/expressions/evaluate/copy_result.zx:35-49` 将全部 `copy(x)` 无条件降级为深拷贝 `copy_name`（`growth/declarations/copy_value.zx` → `copy_slice.zx:101-116`），且 `copy_slice_preds.zx:86-159` 仅把 `int`/`float`/`bool`/`enum` 视为标量（纯标量结构体/元组、`u8[][]`、`Frame[]` 等一律分配切片后进入 `while` 逐元素递归 `copy`），迫使 `packages/{compiler,genz}/src` 仍保留 20 处走 `mem_runtime/copy.zx:144-150`（单次分配 + `@memcpy`）的 `empty_*.concat(x).value` 绕写（如 `rx/analysis/project/{flow/traversal/{cases/save_coverage,descend,move},prepare/flow/append}.zx`、`zx/modules/link/artifact/extend_native_base.zx` 等）；须先在 `copy_slice_preds.zx` 识别无指针/无切片的纯标量结构体与元组直走 `allocator.dupe`，再在 `genz` 增长/唯一性分析中判定仅改写外层容器骨架、不原地改写嵌套元素的 `copy(x)` 直走单层浅拷贝 `mem_runtime.copy`（保留 `ReadColumn` 等只读底表零拷贝共享语义，严禁在存在深层原地写入路径时误降级），补齐等价性与分配计数测试后将上述 20 处绕写统一迁回 `copy(x)`；（2）`packages/cli/build/source.zig:99-120` 对 `compiler/src/zx/modules/{compiled/identity,project/target,specifier}` 仍逐文件硬编码 17 项拷贝（同文件第 88/97/126 行已用 `addCopyDirectory`），每次在对应子目录新增 helper `.zx` 即触发 CLI 构建缺失失败；须评估将纯 ZX 子目录改为 `addCopyDirectory`（或随 `SH-5.3` 统一由清单驱动，先核实零死导出/零 `unref` 回退）。
- [x] `DX-12`：消除 `genz` 回滚路径 `runInfallible` 假不可失败分配崩溃并统一 `mixed` 类型表失效世代管理（零新公开语法）：（1）`packages/genz/src/zx/members.zig:21-29,39-45,77-84` 的 `restore`/`remove` 经 `runInfallible` 以 `execute(target.allocator orelse fixed.allocator(), ...) catch unreachable` 执行，但 `packages/genz/src/analysis/members/restore.zx:19-20` 对 `in.index.keys`/`buckets` 显式调用堆分配 `copy(...)`，且 `packages/genz/src/core/integer/index/{remove,trim}.zx` 在非唯一存储上通过 `.with`/`eraseSlot` 分配，外层处于 `FailingAllocator` OOM 注入时会在 `defer` 回滚中直接崩溃（`packages/genz/src/zx/expression_map.zig:66` 的 `restoreEntry` 亦含 `self.put(allocator, key, value) catch unreachable`）；须让 `members` 回滚与 `expression_map.restoreEntry` 真正满足零分配契约（作用域入口保存值快照就地恢复或确保原地回退无堆分配）并收敛 `genz/src/zx/` `defer` 路径里的 `catch unreachable`，补齐 `checkAllAllocationFailures` 回归用例；（2）`packages/compiler/src/rx/analysis/project/mixed/{zx.zig:220-222,ahead.zig:459,local_states.zig:415,433,453,state_hooks.zig:315}` 各自手动调用 `state.types.base_index.invalidate()`，且仅 `zx.zig:222` 在 `Cursor.remap` 原地改写类型表时递增 `type_epoch`；须将 `state.types` 追加/原地重映射与 `base_index.invalidate()`、`type_epoch` 递增收口为单一辅助入口，确保 `mixed/` 全部预分析与复用缓存接受点统一校验世代号，杜绝漏加失效导致的跨模块快照错位（`error.InvalidModule`）。
- [x] `DX-13`：收敛 `genz` 重复手写类型图 DFS 遍历、清零剩余 `empty_*` 绕写、补齐高层结构化 AST 辅助并固化防停摆工具护栏（零新公开语法）：（1）`packages/genz/src/analysis` 下共 44 个文件存在 `.kinds.map(`（其中 `types.kinds.map(` 17 个文件，含 `has_atomic.zx:48`、`placement_opaque_input.zx:61`、`copy_shallow_check.zx:106`、`copy_shallow_loop.zx:173`），后续须复用 `packages/genz/src/analysis/types/reachability/children.zx` 收敛；同时可顺带评估 `placement_observes.zx` 对象字面量字段级精准逃逸分析（避免同对象中单字段逃逸连带把只读临时字段标成逃逸）；（2）全仓 `packages/{compiler,genz}/src` `empty_*.concat(` 已清零（0 处），清零剩余 `empty_*.push(` 12 处 / 7 个文件（`compiler/src/zx/modules/semantic_cache/fingerprint/library_parts.zx:169`、`compiler/src/backends/zig/fingerprint/types_bundle/external.zx:34`、`compiler/src/rx/analysis/program/linking/call/loop_rows.zx:46,98,192`、`compiler/src/rx/analysis/state_hooks/{extract_local_state.zx:100,extract_use_memo.zx:122}`、`genz/src/analysis/loop_copy/is_empty_list.zx:21`、`genz/src/analysis/store/epoch/effect_adapter_specs.zx:227-229`、`genz/src/analysis/store/request/execute/read_ref_slot_cases.zx:269`）及 `build_listener_ast.zx:270` 的 `copy(empty_u).push(...).value.concat(...)`；（3）`packages/genz/src/analysis/**/*.zx` 实测 `297,886L`、`arena_runtime/` `5,808L`（三份 `inline_fast.zx` 合计 `739L`）、`growth/declarations/` `8,811L`（`is_plain_data.zx` `302L` + `is_plain_fields.zx` `287L`），严守零 `RawCode`/零模板红线，优先在 `arena_runtime/declarations/ast/` 抽取共享 `inline_range` 结构化辅助并评估高层组合原语；（4）工具防停摆护栏已前置在 `scripts/run_bounded.py`（禁未装 `rg`、未排除 `.zig-cache` 的递归 `grep`/`find`、调试器/分页器/`tail -f`/无超时 `curl`、`stdin=DEVNULL`）与 `AGENTS.md`（5 分钟自动取消看门狗）落地，保持长效执行。
- [x] `DX-14`：补齐 `AlignedSlice.copyFrom` 重叠安全语义、收敛 `TypeTable.Kind`/`SystemOpKind` 集中特征表、补强 `align:` 标签校验并抽取 `uniqueness` 通用访问路径辅助（零新公开语法；`system_op.zig` 693L 整文件迁纯 ZX 归属 `SH2-B` 以严守自举迁移与诊断修复分离）：（1）修复 `packages/genz/src/zx/expressions/system_op.zig` 中 `lowerAlignedSliceCopyFrom`（第 `278-281` 行）同源重叠切片下的 `@memcpy` 安全语义（改按指针方向走 `std.mem.copyForwards`/`copyBackwards` 并补正反重叠测试）；（2）在 `packages/core/src/type_table/` 与 `packages/core/src/expression_table/` 抽取纯 ZX 集中性质分类器（`is_unary`/`is_nominal`/`allows_label`、`system_op_traits` 的 `mutatesFirstArg`/`isAlignedSliceMutation`），消除 `loop_copy/classify_expr.zx:143`（依赖前置保护的 `_ => WarningKind.AlignedSliceFill`）与 `uniqueness/order/order_expression.zx:86,135` 等易漏网 `_ =>` 兜底；（3）修复 `packages/genz/src/analysis/types/definitions/parse_field_align.zx` 在空标签早退前预先循环 `push(0)` 分配全零数组、硬编码 ASCII 魔法数（`61`/`44`/`48`/`57`）及静默跳过坏片段问题，并在 `packages/core/src/type_table/{retained.zx,root.zig}` 补齐 `extern:c:Name|align:...` 后缀格式与 2 的幂校验（长期随 `SH-5.1` 将 `c_extern` 与字段 `alignment` 升格为 `TypeTable` 结构化元数据列）；（4）将 `packages/genz/src/analysis/uniqueness/sites/contested.zx:152-304` 内嵌的 `152` 行 `AlignedSlice` 专用 `isVoidAlignedSliceMutation`/`matchesTargetPath`/`sameAccessPath` 抽离为复用 `system_op_traits` 的通用 `uniqueness/sites/access_path.zx`，避免后续原地变异原语重复堆叠特判，并补深层嵌套及下标路径保守拒绝回归用例。
- [x] `DX-15`：修复 `parallelMap` 间接效应漏检与超限放行、收敛 `ahead.zig` 重复能力词法扫描器、剖析 `smoke_stage1.py` 耗时逼近 `12.0s` 热点并收口 `parallel_map` 重复 AST 构建（零新公开语法）：（1）在 `packages/core/src/expression_table/` 补齐 `isEffectfulSystemOp` / `isParallelMapForbiddenSystemOp` 集中谓词，统一替换 `packages/compiler/src/zx/analysis/analyzer/capability/has_effect.zx:188-195` 硬编码旧区间（修复漏检 `AtomicInit(1)`、`PageRegionAsAlignedSlice(16)`、`PageRegionWrite(20)`、`PageRegionSetByte(21)`、`PageRegionIntoAlignedSlice(22)` 及 `Task`/`AwaitTask`/`CancelTask`）与 `parallel_map/purity.zx:205-226` 重复清单，将 `purity.zx:90` `st.steps < 8192` 超限改为保守报错并用线性/集合去重消除 `empty_seen` `O(n²)`，补间接辅助函数调用与超大回调反例测试；（2）消除 `packages/compiler/src/rx/analysis/project/mixed/ahead.zig:262-325` 手写 `scanDeclareCapabilities` 二次源码扫描与 `parseAnalysisModule` 重解析，改为直接读取已加载模块/原生接口表、复用 `is_capability` 与 `SimdMap` 去重（消除 `O(n²)` 与 `"#capability"`/`"#__zx_cap_"` 硬编码）；（3）对 `smoke_stage1.py`（`infer 2.7s -> 3.3s`、`emit 7.0s -> 7.45–7.73s`）做独立阶段耗时剖析（含核查 `program_needs_arena.zx:41` 无条件全表扫描 `programNeedsParallelMap`），定位并消除主要开销以恢复安全余量（稳态 `<= 11.4s`，严禁放宽 `12.0s` 红线或连跑挑低值）；（4）与 `DX-13(3)` 协同评估高层结构化 AST 组合原语以瘦身 `packages/genz/src/analysis/parallel_map_runtime/`（19f / 2,420L）与 `arena_runtime/`（5,808L），严守零 `RawCode`/零模板红线。
- [x] `DX-16`：收敛 `mixed` 过渡桥 SoA 手工胶水、消除 ZX 平台布尔回流、补齐 `parallelMap` 并发去重与 `AlignedSlice` 捕获核查、清除新增 `O(n²)`/`popFrame`/`zeroList` 绕写并加固 `run_bounded.py` 防孤儿护栏（零新公开语法）：（1）消除过渡桥税：`packages/compiler/src/rx/analysis/project/mixed/zx.zig:194-255` 为替换 ~20 行 `Cursor.membersFor` 重映射手工分配 11 个临时 SoA 切片并新增 107L `listener_plan/plan_cursor_remap.zx`，且 `listener_plan/plan_listener_imports.zx`（327L）将 9 类 hook 拆为 `s0..s8` 字段及 17 字段空输出（`bucket_listener_hooks.zx` 9 路分支）；后续推进 `SH-4` 须按完整子系统端到端吸收 `mixed/{zx,listeners,state_hooks,ahead}.zig`，禁止继续在 Zig↔RX/ZX 接缝逐函数拆微小 `Plan*` SoA RPC；（2）[已完成] 清除平台判断回流：`project.zig` 与 `project/compact/{partition_sources,relative_alias_root}.zx` 已移除 `is_windows: bool` 与手写 `isAbs`，改用平台无关 `std:path`；（3）[已完成] 补齐 `parallelMap` 并发安全遗漏：已将 `packages/compiler/src/zx/analysis/analyzer/collections/parallel_map/shareable.zx` 与 `capability/has_effect.zx` 改为线性 `bool[]` 位图去重，并在 `purity.zx` 与 `has_effect.zx`（可选 `forbid_aligned_write`）保守拦截 `parallelMap` 回调直接或经辅助函数间接调用 `AlignedSliceWrite`/`CopyFrom`/`Fill`（保持只读捕获 `AlignedSlice` 与非并发本地写入合法），补齐 `m2b_parallel_map_test.zig` `M2-b(8)` 6 项正反例测试；（4）[已完成] 清理新增绕写并明确空数组类型传播边界：`tx_rewrite.zx` `popFrame`（`.pop().value`）、`compact/plan.zx` `zeroList`（`Array.filled`）、`merge_extra.zx` 线性查重（`Map`）及 `listener_plan/{plan_listener_imports,build_store_bindings}.zx`（`Map`/`Set` 去重）均已完成；零新语法下大段 `const empty_*: T[] = []` 优先采用命名局部 `const init: LoopState = { ... }`；（5）[已完成] 工具链防孤儿护栏：`scripts/run_bounded.py` 已拦截直接与 shell `-c` 命令位的 PTY 包装器 `script` 并升级 `_kill_process_group` 为进程组 + 进程树后代递归清理，同步补齐 `scripts/test_run_bounded.py` `script` 正反例与 `setsid` 跨会话孙进程超时零孤儿单测（15/15 全绿）。
- [ ] `DX-17`：补齐 `ReleaseSafe` `zxc check` 回归盲区、显式标注 Zig `@min` 窄化并行数类型，并清零剩余 `O(n²)` `seen.includes` 与硬编码截断上限（零新公开语法）：（1）消除 `ReleaseSafe` 溢出检查盲区：`scripts/verify_tier1.py:180` 默认以 `ReleaseSmall` 运行 `compiler` 单测（关闭整数溢出陷阱），而 `packages/cli/build.zig` 默认以 `ReleaseSafe` 构建 `zxc`，导致 `packages/genz/src/zx/render.zig:57`（`@min(zx.parallel.width(), 12)` 被 Zig 0.17.1 窄化为 `u4`，第 78 行 `worker_count * 4` 在 `functions.roots.len > 16` 且核数 `>= 4` 时触发发布态崩溃）长期漏网；须在快速回归中增加至少 1 条导入 `std:*`（`functions.roots.len > 16`）的 `ReleaseSafe` `zxc check` 用例，并为其余 4 处同类窄化赋值（`packages/compiler/build/generate_parser.zig:271`、`packages/compiler/src/backends/zig/{library.zig:246,modules.zig:469,933}`）统一显式标注 `: usize`（对齐 `render.zig:171`）防后续算术改动复发；（2）清零剩余 `O(n²)` 线性查重与任意截断上限：`packages/compiler/src/rx/analysis/state_hooks/extract_memo_deps.zx:101,118` 改用 `Set<string>` 去重（消除 `st.seen.includes`），`packages/compiler/src/zx/analysis/analyzer/module/effects/input_effects.zx:171` 改用 `Array.filled(type_count, false)` 位图去重并移除硬编码 `seen.length >= 4096` 截断上限（注：`Map.set`/`Set.add` 后接 `.value` 经 `calls/list/finish.zx:140-186` 核实为持久更新返回 `{ value, part }` 的正常语义，非异常忽略）。

---

## 缺失语言与编译器特性（提案见 [zx_missing_features_proposal.md](zx_missing_features_proposal.md)）

### 已确认排期的语言与编译器特性

> 推荐推进顺序：紧随 `DX-1..6` 与在途 `FS-3a` 之后，按 `M1` → `M6-1..5` → `M5-1..3` → `M2（M2-a + M2-b）` → `M3（先方案 B、后置方案 A）` → `M4-轻` 分期先试点后扩面推进；严禁引入 `M4-b` 通用 `comptime`/`@typeInfo` 反射，严禁放开 `placement_candidate.zx:53-60` 非循环非状态守卫。

- [x] `M1`（已确认，清单已修正）：补齐源码能力模块配套的 `std:sys/*` 系统绑定闭环——已完成零新特性项（直迁 `std:random` 与 `std:log`、删重复死绑定 `std:sys/compress` 与 `std:sys/crypto.sha256`、`packages/std/src/sys/*.zig` 与旧高层实现彻底解耦），并补齐全部精确绑定（`std:sys/io` 完整 `fs` 方法 + `readFile` `max_bytes +| 1` 修复；`std:sys/process` 完整 `spawnSync`/`spawnSyncBytes`/`spawnSyncWithInput`/`spawnBatchSync`；`std:sys/http` 一次性 `{ status, headers, body }` + `max_header_bytes` + 3xx 重定向响应体丢弃 + 连接复用；`std:sys/context` 3 项请求上下文钩子 `useRequest`/`useSignal`/`useDeadline`、`std:sys/os` 与流式 `blake3UpdateFile`）
- [x] `M6`（已确认，路径已修正）：高频迁移人体工学小特性（`M6-1` 仅对 `loop`/`walk` 增表达式级 `Throw`/`noreturn`，复用已有 `return error.*` + `guard/failure.zx`，不伪造循环错误状态变量且不混入 `cursor`；`M6-2` 仅放开 0 参数私有纯函数，去 `parse_one.zx:88`/`resolve.zx:196` `c_extern` 限制并补测试，声明顺序已由 `pre_private.zx` + `zxc format` 支持；`M6-3` 同步双词法器含 SIMD `compaction` `scan_string.zx`/`scan_literal.zx` 支持 `\xNN`/`\0`/`0b`/`0o` 并处理 `analyzer/expressions/string.zx` `InvalidUtf8` 防崩溃；`M6-4` 补 `<整数>.toF32`/`.tryU64`/`.tryI32`/`.tryI64`/`.truncU8/16/32` 与浮点转整数；`M6-5` `u8[] == u8[]` / `!=` 直连现成 `zx.mem.eql`，明确 6 处改动点含 `canonical/expressions/rules/{operators,comparable}.zx`）
- [x] `M5`（已确认，采纳精准零语法 `genz` 修复 `M5-1..3`）：正式撤回危险的 `placement_candidate.zx:53-60` 纯函数 `zx_scratch_arena` 开关与显式 `scratch`/`promote` 语法；聚焦 3 项实证修复：`M5-1` 为 `zx_abi.zx.Arena` 增 `reset(limit)` + 可选 1–2 KiB 小栈快路径并修 `placement_call.zx` 对不分配函数误建、`M5-2` 修 `placement_observes.zx:60-71` 只读 IO 参数误标 `Use.Escape` 与 RX `<Loop>` 0% 生效、`M5-3` 5 个跨请求/驻留缓存交由既有 `State`（`SliceArena` 增量疏散）或 `M2-b` worker 池
- [x] `M2`（已确认，采纳 `M2-a` + `M2-b`）：剔除已重复实现的 `utf8.zig`、4,272L OS 内核反应堆与 `memory/arena.zig`；聚焦 `M2-a`（修 `FS-2b` 只读 `AlignedSlice`/`PageRegion` 补独占可写 + 栈定长数组 `FixedArray<T, N>` + 结构体缓存行对齐）+ `M2-b`（编译器内建动态数据并行原语 `parallelMap` / work-stealing 批处理 + 自动 per-worker scratch arena，不在 ZX 开放裸线程/Futex/`threadlocal`/全局可变数组）
- [x] `M3`（已确认，先方案 B、后置方案 A）：先执行零新特性清理（删 336L 废弃 `packages/napi/src/{root,read,write,value}.zig` + 迁 159L `declarations.zig` 至纯 ZX）并为已有 `"c:"` + `translate-c` 管线补齐端到端测试；保留 185L 嵌入胶水 `api.zig`，待确有大量对接外部无头文件 C 库需求时再按需启方案 A（特权包 `declare`/`import extern "c"` + `out` + `CStr` + 无捕获静态 C 回调）
- [x] `M4`（已确认，采纳 `M4-轻`）：暂不做全套用户泛型 `<T>`、继续拒绝 `M4-b` 通用 `comptime`/反射；靠 `M2-b` 动态数据并行 + 端到端吸收 Zig 宿主壳消灭 15k+ 行过渡桥税，确需静态多态时优先泛化已有 `<Provider>` 调用图单态化引擎 `plan_cap_clones.zx`（放宽 `validate_cap_provider.zx:78-99` 的 17 个硬编码 std 白名单）
