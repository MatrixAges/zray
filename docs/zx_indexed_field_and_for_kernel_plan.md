# 一等“索引域数据场”（`T[Domain]`）与 `for` 空间并行内核设计及执行方案（`FD-0..8`）

> **状态**：已确认并定稿（用户于 2026-12-25 拍板将空间并行推导表面关键字正式定为第 1 项 **`for`**，与现有串行循环 `loop` 构成“串行状态推进用 `loop`、并行空间推导用 `for`”正交分工；**后置排期，不着急**——排在编译器与全栈自举 `FS-5`、可变值语义 `MVS-0..7` 及构建速度/内存削峰 `RSS-1..2` / `BS-1..6` 主线稳定之后推进，绝不打断当前在途自举与优化任务）
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)（`FD-0..8` 后置语言领域扩展专项）
> **目标覆盖领域**：游戏引擎、复杂游戏业务、3D 图形与几何、科学计算、物理/流体/工程/多智能体仿真（并自然延伸覆盖富文档/CAD 场景图、多房间长状态实时服务与编译器关系表建模）
> **关联架构文档**：[根目录 SKILL.md](../SKILL.md) · [ZX 最小语法设计](zx_design_doc.md) · [RX 配置驱动设计](rx_design_doc.md) · [State 与 Hooks 重设计](zx_state_hooks_plan.md) · [ZX `mut` 无指针可变值语义方案](zx_mut_mutable_value_semantics_plan.md) · [缺失特性提案 `M1..6`](zx_missing_features_proposal.md) · [Blood as Teacher](blood_as_teacher.md) · [The Zero Way](the_zero_way.md)

---

## 0. 一页总览与不可违背的八条设计红线

本方案只向 zray 引入**一个统一的高杠杆核心特性——一等“索引域数据场”（`T[Domain]` + `for` 纯值空间并行推导表达式）**，把以下六项能力融为一个自洽的整体：

1. **定长小维度数值向量与矩阵**（`f32[2..4]`、`f32[3, 3]`、`f32[4, 4]` 等栈/寄存器零分配值类型 + 封闭线性代数算子 `@`、广播、`.dot`/`.cross`/`.transpose` 与分量切片 `.xy`/`.xyz`）；
2. **密集多维连续网格张量**（`T[D1, D2, ...]` 单块对齐连续内存、多维下标、零拷贝 Strided 子视图切片 `grid[1..h - 1, 1..w - 1]` 及编译期符号维度边界证明）；
3. **强类型代际句柄 `Id<Tag>` 与自动列式（SoA）实体表 `T[Id<Tag>]`**（64 位 `slot + generation` 纯值标量安全取代裸指针互指；利用 zray 全语言无指针特性，由 `genz` 自动按字段拆分为连续对齐属性列，兼得单条对象视图 `bodies[id]` 与零拷贝整列视图 `bodies.pos`）；
4. **`for` 纯值空间并行推导内核**（复用词法器已预留的 `for` + `in`，支持坐标区间域、单表与多表 `&` 交集 ECS 查询、`with base` 边界保留更新及 `.sum`/`.max`/`.reduce` 零物化融合归约）；
5. **`State` 列级/分区级效应行与 RX 零新标签并发帧管线**（编译器自动将 `*.state.zx` 读写集细化至“具体属性列”与“`Id` 实例分区”，让现有 RX `<Parallel>` 直接成为编译期零数据竞争的游戏引擎 FrameGraph 与多房间调度器，三纪元快照实现按脏列增量发布的天然双缓冲确定性仿真与 `<Transaction>` 零成本回滚，并协同放开 RX `<Provider>` 支持 `pure` 计算模型静态单态化注入）；
6. **一处纯 ZX、三路零运行时静态编译（CPU SIMD + 多核工作窃取 + 直编 GPU 着色器）**（延续现有 `zxc fpga` 纯 `.zx` 直译硬件描述路线，由结构化 Shader IR 直出 WGSL / Metal MSL / SPIR-V，CPU 业务与 GPU 算子 100% 共享类型与常量，彻底告别字符串拼接着色器）。

### 严格遵守的八条核心原则（P1–P8）

| 编号   | 核心原则                       | 本方案硬边界                                                                                                                                                 |
| :----- | :----------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **P1** | **RX / ZX 单向无环 DAG**       | RX 不增加杂乱领域标签；ZX 严禁引 RX；`for` 内核为有界无环纯计算，模块图严格无环。                                                                            |
| **P2** | **无裸指针与清晰值语义**       | 全语言不引入 `*T`/`&x` 裸指针或 `'a` 生命周期；实体互指统一走纯值代际标量 `Id<Tag>`；与微观 `mut` 槽位语义正交互补。                                         |
| **P3** | **Zero Runtime 与静态链接**    | 所有张量、列式表、`for` 融合循环与 GPU 着色器均在编译期静态降级为普通 Zig 与静态 Shader 产物，零虚拟机、零 GC、零动态分派表。                                |
| **P4** | **Zero Copy 与第一性原理降级** | 多维切片与列投影（`bodies.pos`）均为 `O(1)` 零拷贝借用视图；`State` 未改属性列跨纪元零拷贝共享；连续 `for` 自动融合消除中间大数组。                          |
| **P5** | **全链路结构化 IR 禁模板**     | Zig 后端与 GPU Shader 后端一律构造强类型结构化 AST 并由统一 `printer` 输出，严禁字符串拼接、源码模板或 `RawCode`。                                           |
| **P6** | **最小稳定语言面（`M4-轻`）**  | 不开放通用用户泛型 `<T>`、Trait 体系、宏反射或用户自定义结构体运算符重载；算术与 `@` 仅对内置数值域封闭定义，策略多态复用 RX `<Provider>` 静态单态化。       |
| **P7** | **显式能力边界与平台无关**     | 列级/分区级读写集由编译器全自动推导并受 RX `<State>` 约束；对外 `std:gpu` 严格平台无关，底层按目标平台自动对接 Metal / Vulkan / WebGPU 或纯 CPU 确定性替身。 |
| **P8** | **工具链单一事实源与 AI 友好** | 语法、格式化、静态维度证明与性能 Lint 100% 在 `zxc` 本体实现；保持无分号、90 列排版与局部可推理性。                                                          |

---

## 1. 设计起源与第一性原理完整论证归档

本节完整归档跨语言对比、zray 适用边界剖析、第一性原理共性提炼与表面关键字选型的全部推演记录，作为后续实施的设计基准。

### 1.1 五门语言底层模型横向对比（C++ / Rust / Go / TypeScript / zray 现状）

| 语言             | 核心底层模型                                                                                                                 | 最擅长的统治区                                                                                                                                        | 付出的核心代价                                                                                                 |
| :--------------- | :--------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------- |
| **C++**          | 裸指针任意内存布局 + 模板元编程 + 运算符重载 + 虚表                                                                          | 游戏引擎（Unreal）、3D/GPU、科学计算/仿真底层、高频交易、浏览器/编译器                                                                                | 内存不安全（悬垂指针/数据竞争）、编译极慢、`a + b` 或析构背后可能藏着任意控制流与堆分配，AI 极难做局部静态推理 |
| **Rust**         | 显式生命周期 `'a` 与借用检查 + 单态化泛型/Trait + 过程宏                                                                     | 系统基础设施、现代引擎（Bevy）、高性能网关/数据库、Wasm 工具链                                                                                        | 写双向图/场景树/游戏状态时常与借用检查器搏斗（被迫包 `Arc<Mutex>` 或手搓索引），重度泛型与过程宏拖慢编译速度   |
| **Go**           | GC 垃圾回收 + 隐式结构化 `interface` + `goroutine`/`chan` 动态并发                                                           | 云原生微服务、网络代理、多房间长连接服、分布式控制面                                                                                                  | GC 延迟抖动与数倍内存开销；结构体指针分散导致缓存命中率低，不适合重度 SIMD、3D 几何与科学数值密集计算          |
| **TypeScript**   | 动态对象图 + GC/事件循环 + 灵活的结构化类型代数与高阶闭包                                                                    | 复杂交互前端、富文档/画布应用业务层、高扩展插件化业务系统                                                                                             | 依赖庞大的 JS 运行时，无内存布局与多核共享内存控制力，原生算力天花板低                                         |
| **zray（现状）** | **RX 静态无环编排（DAG） + ZX 无指针值语义（含 `mut` 槽位） + `State` 三纪元无锁快照与自动效应行推导**，零运行时直译静态 Zig | **清晰可审计的请求处理管线、协议编解码（如高性能 `std:json`）、HTTP 网关、CLI 与确定性批处理工具**；AI 看 `.rx` 即懂全局拓扑，改单个 `.zx` 绝不炸全局 | 一旦跳出“单次请求进、单棵结果出”的流水线，进入**多维空间、大规模关联实体演化、动态多实例长状态**时明显卡手     |

### 1.2 zray 现状的两层能力缺口：底层系统层与复杂业务/引擎层

首先看底层系统边界：**操作系统内核、硬件驱动、底层通用内存分配器（如 `malloc`、`packages/core/src/memory/arena.zig` 分配器、`kqueue`/`io_uring`/`IOCP` 内核事件反应堆）**，既然 zray 编译目标本身就是静态 Zig，zray 同样不应设“永远只能手写 Zig”的人为禁区——这部分已由姊妹方案 [无指针底层系统与内核级能力方案（`SYS-0..8`）](zx_low_level_system_and_kernel_plan.md) 专门通过线性字节域 `Region`、`layout(packed | extern)` 位级布局、`sys:mmio`/`sys:dma`/`sys:arch` 与独立 `low_level: true` 物理隔离子包完整覆盖（严格隔离在底层专用子包内，不污染常规业务包）。

而在常规非 Low-Level 的**复杂应用、游戏引擎与科学计算层面**，真正限制 zray 表达力、必须由通用一等值语义正面解决的，是以下**四大短板**：

1. **大规模动态关联图与实体世界（游戏引擎、游戏业务、3D 场景树、CAD/画布编辑器）**
    - **成因**：现实世界中的复杂业务对象普遍存在交叉引用（角色锁定攻击目标、骨骼父子层级、物理关节连接两个刚体、画布节点互连）。C++ 靠裸指针，TS/Go 靠 GC 引用，Rust 靠 ECS 代际索引库；而 zray 禁了裸指针，却尚未提供内置的类型安全对象句柄与自动列式表。
    - **仓库自举实证**：在仓库自身 77 万行编译器与代码生成器源码中（见 [zx_architecture_diagnosis.md](zx_architecture_diagnosis.md)），为表达 AST / IR / 类型图，被迫大量手搓平行的裸 `u32[]` 数组（如 `first` / `second` / `third` / `extra_data`），用无类型 `u32` 当跨表下标——不仅可读性受损，把 A 表的 `u32` 误传给 B 表时编译器无法拦截，动态增删复用槽位时更存在静默指错旧槽位的隐患。
2. **多维连续空间与高密度数值代数（3D 图形、科学计算、物理/流体/有限元仿真）**
    - **成因**：ZX 此前仅有 11 种基础标量与一维动态切片 `T[]`（现有的 `Vec<T, N>` 是面向 `simdjson`/字节扫描的一维硬件寄存器封装，并非多维数学向量矩阵或张量）。由于 zray 明确拒绝用户自定义运算符重载，且 `zxc lint` 禁止中缀算术表达式跨行折行（`multiline-binary-expression`），书写 `4×4` 矩阵变换、三维刚体力学或多维网格差分方程时只能拆成满屏标量函数调用与多层嵌套 `loop`；同时缺少从纯 `.zx` 直编 GPU Compute / 渲染着色器的统一通道。
3. **成千上万动态实例与细粒度属性的并发状态演化（大型仿真、多房间实时游戏服、多智能体系统）**
    - **成因**：现行 `*.state.zx` 定义的是编译期固定数量的全局单例 Slice，RX `<Parallel>` 按整个 Slice 判定读写冲突。若有 10 万个实体存为 `Entity[]`（结构体数组 AoS），物理模块更新坐标、战斗模块更新血量、AI 模块更新意图，不仅每次遍历都把无关字段拖入 CPU 缓存、无法整列 SIMD 化，而且在 `<State>` 层面三者均被判定为“写同一个 `entities` Slice”，导致 RX `<Parallel>` 无法放行多核并行；同理，1 万个动态开闭的对战房间也缺乏按实例 ID 分区隔离的原生状态容器。
4. **参数化策略与通用求解器复用（引擎材质/力场/积分器扩展）**
    - **成因**：RX `<Call>` 默认静态绑定具体文件路径。对于“行为/模型替换”这一半需求，编译器已拥有现成的 `<Provider>` 调用图静态单态化引擎（`packages/compiler/src/rx/analysis/context/plan_cap_clones.zx`），只需按 `M4-轻` 放开硬编码的 17 个 `std:*` 白名单并支持 `pure` 计算能力契约即可低成本解决；而**“多维/列式数据空间与并行计算模型”**则是现有机制完全空白的根源缺口。

### 1.3 第一性原理共性与核心设计洞察

#### （1）所有短板背后的唯一共性：“单棵树 + 单例粗状态” vs “结构化索引空间”

zray 早期围绕“单据流水线”（如 `checkout.rx`）构建了一个隐含假设：**每次计算接收一棵孤立的层次树（Tree），经有限步骤加工成另一棵树，顶多读写几个全局单例状态块**。
而游戏引擎、游戏、3D、科学计算、仿真、画布编辑器与多房间实时服务的共同本质是：**数据并非一棵孤立的树，而是排布在“连续多维坐标轴 `[X, Y, Z]`”或“动态实体身份轴 `Id<Tag>`”上的一片结构化索引空间（Indexed Space），需要在每个时间步内按空间分块或按属性列做大规模无别名并行演化**。

#### （2）为什么必须做成编译器一等原语，而不能走 C++/Rust 的用户库路线？

C++ 与 Rust 能靠第三方库（`Eigen`、`GLM`、`ndarray`、`bevy_ecs`）补齐空间计算，前提是它们向用户开放了**裸指针/生命周期、图灵完备模板/重型泛型、过程宏与任意运算符重载**。zray 为了保证极速编译、零隐藏控制流与 AI 局部可验证性，从根上封死了这四把双刃剑——因此在 zray 中，**空间与列式数据绝不能靠用户库扭曲绕写，必须由编译器作为封闭、正交的一等值原语直接提供**。

#### （3）与 `mut` 可变值语义（`MVS-0..7`）的微观/宏观完美互补

- **`mut`（微观单点层）**：解决单个 ZX 函数与私有/跨文件辅助函数内部“如何原地修改单个容器或单个槽位而不产生返回包装结构体与多余哈希探测”，且严格禁止跨越 RX `<Call>` 边界；
- **`T[Domain]` + `for`（宏观空间层）**：解决跨十万实体或多维网格的“列式（SoA）缓存对齐布局、安全代际互指、封闭向量矩阵代数、RX `<Parallel>` 列级/分区级零竞争并发调度，以及 CPU SIMD / 多核 / GPU 着色器异构直编”。两者合在一起，构成无指针值语义在微观与宏观上的完整闭环。

#### （4）为什么不选其他候选特性？

- **不选“开放全套用户泛型 `<T>` + Trait + 自定义运算符重载”**：直接违背 `P6`（`M4-轻`），引爆编译器复杂度与冷编译时间，且即便全加上，在无裸指针和无宏的约束下依然无法实现透明 SoA 拆列、列级 `<Parallel>` 冲突证明与直编 GPU 着色器。
- **不选“物理量纲单位类型（如 `f64<m/s>`）”或“内置自动微分（`grad`）”作为首要特性**：覆盖面过窄，无法解决游戏引擎实体图、3D 渲染吞吐与并发状态编排；且一旦先有了纯值无副作用的 `T[Domain]` 与 `for` 内核，编译期自动微分未来可顺理成章地作为编译期纯变换长在 `for` 之上。

#### （5）把 zray 原有的四大“约束”直接转化为“独门优势”

1. **因为“全语言无裸指针”，才能实现 100% 透明的自动列式（SoA）存储**：C++/Rust/Zig 不敢自动把 `Body[]` 拆成按字段分离的列数组，因为用户随时可能写 `&bodies[i]` 取单个完整结构体的物理地址；zray 没有裸指针，`genz` 可在底下透明地将 `Body[Id<Body>]` 拆成对齐的连续列，让开发者用写普通对象的直觉白拿极致的列式缓存与 SIMD 吞吐。
2. **因为有“RX 静态 DAG + `State` 自动效应行”，零新标签就能变身游戏引擎 FrameGraph**：效应行推导从“整块 Slice”细化到“具体哪一列”后，一张 `.rx` 文件直接就是编译期证明零数据竞争的一帧引擎/仿真管线图。
3. **因为 `State` 是“快照读 + 原子提交”，天然消灭仿真遍历撕裂并白送回滚**：传统面向对象循环边读边改会导致“先更新的实体污染后更新实体的当帧输入”；zray 读当前步快照、按脏列增量发布新纪元（未改列零拷贝共享），天然就是零心智负担的**双缓冲（Double-Buffering）确定性仿真**，配合 RX `<Transaction>` 直接支持联机预测回滚（Rollback Netcode）与推演撤销。
4. **因为 `for` 内核纯值无隐藏副作用，天然可直编 GPU 着色器**：正如 `zxc fpga` 能把纯 `.zx` 编译成 SystemVerilog，纯值 `for` 内核天然契合 GPU 执行模型，可零运行时直出 WGSL / Metal / SPIR-V。

### 1.4 表面关键字选型决策记录（废弃 `over`，从 6 个备选中定案 `for`）

初稿曾临时使用 `over (id in ...) => ...`，但审查发现 zray 全部内建表达式（`loop`、`walk`、`match`、`copy`、`try`、`yield`、`await`、`cancel`）清一色为动词或核心控制词，以英文介词 `over` 打头作为表达式前缀语感生硬。结合编译器词法表 [keyword_model.zx](../packages/compiler/src/zx/frontend/lexer/keyword_model.zx) 与全仓 `12,148` 个 `.zx` 文件的标识符冲突实测（排除了与 `Map<K, V>`/`.map()` 重义的 `map` 及与布尔全称判断 `.every()` 重义的 `every`），对 6 个零冲突/极低冲突备选词评估如下：

| 排名与决定        | 候选词    |                    全仓局部变量重名数 | 语法示例与核心优劣评估                                                                                                                                                                                                                                                   |
| :---------------- | :-------- | ------------------------------------: | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **已选定（#1）**  | **`for`** | **`0`（词法器已预留 `Keyword.For`）** | `for (id in snap.bodies) => ...` —— 与现有串行循环 **`loop`** 形成最自然的黄金分工（**有先后依赖的串行状态推进用 `loop`，彼此独立的并行空间推导用 `for`**，对标 Google Research 数组语言 Dex）；仅 3 个字母、零学习成本、词法器 `For` 与 `In` 早已预留，全仓零迁移冲突。 |
| 备选 #2（未采纳） | `each`    |                                   `0` | `each (id in snap.bodies) => ...` —— 温和表达逐点独立求值，但视觉紧凑度与通用数学推导直觉不如 `for`。                                                                                                                                                                    |
| 备选 #3（未采纳） | `par`     |                                   `0` | `par (id in snap.bodies) => ...` —— 显式突出数据并行，但缩写略显生造，且单线程小维度矩阵推导时并非一定要多线程并行。                                                                                                                                                     |
| 备选 #4（未采纳） | `compute` |                                   `1` | `compute (id in snap.bodies) => ...` —— 动词风格且呼应 GPU Compute，但 7 个字母偏长。                                                                                                                                                                                    |
| 备选 #5（未采纳） | `kernel`  |                                   `0` | `kernel (id in snap.bodies) => ...` —— 契合 CUDA/Metal/Taichi 算子术语，但在普通轻量业务和二维表转换场景下硬件味过重。                                                                                                                                                   |
| 备选 #6（未采纳） | `sweep`   |                                   `0` | `sweep (id in snap.bodies) => ...` —— 与 `loop`/`walk` 构成四五字母动词组合，但对非物理/非图形背景开发者的直觉不如 `for` 直接。                                                                                                                                          |

**最终拍板**：正式采用 **`for`** 作为空间并行推导表达式的唯一关键字；当用户在 `for` 体内误写命令式 `break` / `continue` 时，编译器直接给出精准指引提示改用串行 `loop(...)`。

---

## 2. 语言语法、类型系统与语义完整规范

### 2.1 统一空间类型 `T[Domain]` 与 `Field` 静态命名空间

在保持现有 `T[]`（一维动态切片）100% 不变的前提下，扩展括号维度语法 `T[D1, D2, ...]` 表达带结构化索引域的数据场，并提供内建编译期命名空间 `Field`（与现有 `Array`、`FixedArray`、`Vec`、`Map`、`Set` 地位一致，调用时不写 `<T>` 泛型参数，依靠左侧或返回目标类型双向推导）。

#### 形态 A：定长小维度数值向量与矩阵（`Scalar[N]` / `Scalar[M, N]`）

- **合法元素类型与维度**：基础数值标量（`f32`、`f64`、`i32`、`i64`、`u8`、`u16`、`u32`、`u64`、`bool`）；编译期正整数字面量或顶层整数常量维度，1 维向量长度 `2..16`，2 维小矩阵形状 `2..4 × 2..4`（最常用：`f32[2]`、`f32[3]`、`f32[4]`、`f32[3, 3]`、`f32[4, 4]`、`f64[3]`、`f64[4, 4]`、`i32[2]`、`u32[3]`）。
- **栈/寄存器内联值布局**：零堆分配、按值传递（大矩阵只读传参由 `genz` 自动按 `*const` 借用）、满足 16/32 字节硬件 SIMD 自然对齐；**支持直接作为 `export const` 与 `*.const.zx` 静态常量导出**（例如单位矩阵、投影轴、物理常数向量、旋转查找表）。
- **字面量与构造**：
    ```zx
    export const up_axis: f32[3] = [0.0, 1.0, 0.0]

    export const identity_3x3: f32[3, 3] = [
        [1.0, 0.0, 0.0],
        [0.0, 1.0, 0.0],
        [0.0, 0.0, 1.0]
    ]

    const zeros: f32[4] = Field.filled(0.0)
    ```
- **封闭数值代数运算符（严禁对普通结构体开放重载）**：
    - 逐元素算术与回绕算术：同形状之间，或与同标量类型（自动广播）之间的 `+`、`-`、`*`、`/`、`%`、一元 `-`（整数支持 `+%`、`-%`、`*%` 及位运算 `&`、`|`、`^`、`<<`、`>>`）；
    - **线性缩并 / 矩阵乘法运算符 `@`**（左结合，优先级与 `*` 同级）：
        - `Scalar[M, K] @ Scalar[K, N] -> Scalar[M, N]`（矩阵乘矩阵）
        - `Scalar[M, K] @ Scalar[K] -> Scalar[M]`（矩阵乘列向量）
        - `Scalar[K] @ Scalar[K, N] -> Scalar[N]`（行向量乘矩阵）
        - `Scalar[K] @ Scalar[K] -> Scalar`（向量内积）
    - 相等比较：支持 `==` 与 `!=`（逐分量相等，补充现有结构体/列表不可 `==` 的数值例外）；逐分量大小比较通过 `.lt(other)` / `.lteq` / `.gt` / `.gteq` 返回 `bool[N]` 掩码，配合 `mask.select(yes_val, no_val)` 做无分支选择。
- **内建零成本 `snake_case` 属性与几何方法**：
    - 分量访问与只读重排（限长度 `2..4` 的 1 维向量）：`.x`、`.y`、`.z`、`.w`（以及颜色别名 `.r`、`.g`、`.b`、`.a`）与 `2..4` 长度自由组合投影（如 `v.xy` -> `T[2]`、`v.xyz` -> `T[3]`、`v.zyx` -> `T[3]`）；在 `loop` 状态或 `mut` 绑定上支持单分量原地写 `s.pos.y = 0.0`；
    - 几何与矩阵内建属性/方法：`.shape`、`.dot(other)`、`.cross(other)`（限 `f32[3]` / `f64[3]`）、`.norm_sq`、`.norm`（仅浮点）、`.normalized`（零向量安全返回全零或提供 `.try_normalized` -> `T[N]?`）、`.min_elem`、`.max_elem`、`.sum`、`.abs`、`.floor`、`.ceil`、`.round`、`.sqrt`、`.clamp(lo, hi)`、`.lerp(target, t)`；2 维方阵支持 `.transpose`、`.trace`、`.det`、`.try_inverse`（奇异矩阵安全返回 `null`，无未定义 NaN 爆炸）；
    - 对称类型转换属性：`.to_f32`、`.to_f64`、`.try_u32`、`.try_i32`、`.trunc_u32` 等直接在定长向量上按分量零成本生效（例如 `cell_f32.floor.try_u32` 返回 `u32[3]?`）。

#### 形态 B：密集多维连续网格张量（`T[D1, D2, ...]`，动态或符号维度）

- **维度与内存布局**：支持 `1..4` 维密集空间（如 `f64[M, N]`、`f32[X, Y, Z]`、`f32[64, 64, 64, 3]`，其中维度位置写大写符号名 `M, N` 或动态 `_*` 占位如 `f64[_, _]` 表示运行期确定尺寸，写编译期整数常量如 `64` 表示静态已知轴）。底层采用**单块 64 字节缓存行对齐的连续内存**（Row-major 紧致步长，彻底杜绝二级指针数组 `T[][]`），描述符为单一所有者结构 `{ ptr, dims: [Rank]u64, strides: [Rank]u64, cap: u64 }`。
- **构造与零拷贝转换**：
    - `const grid: f64[_, _] = Field.filled([h, w], 0.0)`
    - `const grid: f32[64, 64, 64, 3] = Field.filled(0.0)`（全静态维度免传形状元组）
    - `Field.fromSlice([h, w], flat_slice)`（校验 `h * w == flat_slice.length`，只读零拷贝借用视图）与 `grid.as_flat_slice`（当步长紧致连续时 `O(1)` 返回一维零拷贝视图 `T[]`）。
- **多维下标与零拷贝 Strided 子视图切片**：
    - 单点读取：`grid[y, x]`、`wind[z, y, x]`（定长末轴复合，如 `f32[64, 64, 64, 3]` 取 `[z, y, x]` 直接返回 `f32[3]` 值！）；
    - 零拷贝子区域视图：`grid[1..h - 1, 1..w - 1]`（区间左闭右开 `start..end`）、`grid[z, .., ..]`（单轴固定降维切片）。所有切片仅调整 `ptr`、`dims` 与 `strides` 并置 `cap = 0`，不复制单个字节，由现有唯一性/NLL 借用检查器严格防止悬垂或读写别名冲突；
    - 局部原地写：在 `loop` 状态参数、`mut` 形参或局部 `mut` 绑定上支持 `s.grid[y, x] = v`。
- **编译期符号维度契约与 `bounds/` 联动**：
    - 当函数 `Input` / `Output` 或私有辅助函数签名使用同名符号维度（如 `export type Input = { a: f64[M, K], b: f64[K, N] }`、`export type Output = f64[M, N]`）时，编译器自动在入口插入 `a.shape.part == b.shape.value` 维度一致性检查（调用点若静态已知形状则在编译期直接证明或报错拦截），并将 `0 <= idx < M` 事实注入 `packages/genz/src/analysis/bounds/` 区间证明器与 `zxc verify` SMT/证书引擎，自动消去内层循环中的多维越界检查。

#### 形态 C：强类型代际句柄 `Id<Tag>` 与自动列式（SoA）实体场 `T[Id<Tag>]`

- **`Id<Tag>` 纯值标量规范**：
    - `Tag` 为任意已声明的 `enum` 或 `type` 名义标签（如 `Id<BodyTag>`、`Id<RoomTag>`、`Id<SceneNode>`），不同 `Tag` 之间静态不兼容（把 `Id<RoomTag>` 传给 `Id<BodyTag>` 编译期直接报错）；
    - 64 位紧凑标量值：低 32 位 `slot_index: u32`，高 32 位 `generation: NonZeroU32`（合法代际号从 `1` 开始递增，回绕跳过 `0`），使可选类型 **`Id<Tag>?` 享受零额外字节 Niche 优化（`0` 即 `null`，大小仍为 8 字节）**！
    - 天然支持 `==` / `!=`、作为 `Map`/`Set` 的键、放进结构体字段互相引用（父子节点、索敌目标、物理约束对）、跨帧存入 `State` 快照及确定性序列化。
- **自动列式（SoA）物理布局（发挥全语言无指针优势）**：
    - 给定记录类型 `type Body = { pos: f32[3], vel: f32[3], mass: f32, hp: i32, target?: Id<BodyTag> }`，类型 `Body[Id<BodyTag>]` 在 `genz` 中**自动展开为列式表（SoA）**：
        - 稀疏/密集槽位索引头：`slot_to_dense: u32[]`、`generations: u32[]`、`dense_to_id: Id<BodyTag>[]`（保证遍历是 100% 紧凑无空洞的 `0..active_len` 顺序扫描，随机按 `Id` 查找是 `O(1)` 两次数组寻址！）；
        - 独立 64B 对齐属性列：`col_pos: AlignedSlice<f32[3], 64>`、`col_vel: AlignedSlice<f32[3], 64>`、`col_mass`、`col_hp`、`col_target`。
- **操作语义（兼顾值语义不可变与 `mut` / `State` draft 原地更新）**：
    - 构造与容量：`Field.empty()`、`Field.withCapacity(cap)`；
    - 增删查：
        - 消费式值更新：`const [next_bodies, id] = bodies.insert(item)`、`const [next_bodies, old_item] = bodies.remove(id)`；
        - 在 `mut` 绑定或 `State` reducer / `setState(draft => ...)` 草稿上支持直接 `const id = draft.bodies.insert(item)` 与 `const old = draft.bodies.remove(id)`；
        - 单点代际安全读取：`bodies[id]`（或 `bodies.get(id)`）返回可空 `T?`——若 `id` 对应实体已被 `remove`（即使该槽位后来被新实体复用，因 `generation` 已变），安全返回 `null`！另有 `.has(id)`（`bool`）、`.length`（活跃实体数 `u64`）、`.is_empty`、`.is_not_empty`；
    - **零拷贝列投影（核心杀手锏）**：
        - 访问 `bodies.pos` 时，不构造任何结构体，直接 `O(1)` 投影出类型化的列视图 `f32[Id<BodyTag>, 3]`；
        - 在 `bodies.pos` 列视图上用 `bodies.pos[id]` 读取单个字段，只触碰 `pos` 这一条连续缓存行，完全不加载 `hp`、`mass` 或其他冷字段；
        - 在 `State` 草稿或独占绑定上支持整列替换 `draft.bodies.pos = next_pos`，仅 `O(1)` 交换 `col_pos` 一列的底层存储指针！

### 2.2 `for` 纯值空间并行推导表达式规范

启用词法器已预留的 `for` 与 `in` 关键字，语法与箭头表达式保持高度一致：

#### （1）四种标准推导形式

1. **单实体场 / 单列域映射**（产出同 `Id<Tag>` 索引域的新列或新结构体场）：
    ```zx
    const next_pos = for (id in snap.bodies) => (
        snap.bodies.pos[id] + snap.bodies.vel[id] * in.dt
    )
    ```
2. **多组件实体场稀疏交集查询（`&` 交集域，正统 ECS 多表关联）**：
   当世界按职责拆分为多张共享同一 `Id<EntityTag>` 的组件表（如 `transforms: Transform[Id<EntityTag>]`、`rigid_bodies: RigidBody[Id<EntityTag>]`、`colliders: Collider[Id<EntityTag>]`）时，用 `&` 取活跃键交集（底层自动挑选最短 `dense_to_id` 表做紧凑线性扫描并 `O(1)` 探测其余表的稀疏槽位）：
    ```zx
    const impulses = for (id in snap.transforms & snap.rigid_bodies) => (
        computeGravityImpulse(snap.transforms.pos[id], snap.rigid_bodies.mass[id], in.dt)
    )
    ```
3. **多维整数坐标域与 `with base` 边界保留模板更新**：
    - 全域生成（产出形状为 `[h, w]` 的新网格）：
        ```zx
        const wave = for ([y, x] in [0..in.h, 0..in.w]) => (
            initialWaveHeight(x, y, in.wavelength)
        )
        ```
    - 子区域内点模板更新 `with base`（产出与 `base` 同形状的网格：子区间 `[1..h - 1, 1..w - 1]` 内写入新算出的模板值，区间外的边界保持 `base` 原值；若 `base` 独占或处于双缓冲迭代中，边界零重复填充）：
        ```zx
        const next_u = for ([y, x] in [1..h - 1, 1..w - 1] with in.u) => (
            (in.u[y - 1, x] + in.u[y + 1, x] + in.u[y, x - 1] + in.u[y, x + 1]) * 0.25
        )
        ```
4. **零物化融合归约（紧接 `.sum` / `.min` / `.max` / `.all` / `.any` / `.reduce(init, combine)`）**：
   当 `for (...) => expr` 尾部直接链式调用结合律归约属性或 `.reduce` 时，编译器**绝不分配中间结果数组**，直接将其融合为单趟 SIMD 寄存器累加 + 多核树形归约（固定二叉树规约拓扑以保证跨运行浮点逐比特确定性！）：
    ```zx
    const total_kinetic_energy = (
        for (id in snap.bodies) => snap.bodies.mass[id] * snap.bodies.vel[id].norm_sq * 0.5
    ).sum
    ```

#### （2）静态纯度与无竞争硬约束（编译期强制校验）

1. **零外部副作用**：`for` 右侧计算体（及其调用的一切私有或导入纯函数）的编译器推导 effect 行**必须为空**——严禁调用 `useState`/`setState`/`useDispatch`/`useRef` 等任何 hook，严禁调用 `std:fs`/`std:http`/`std:time`/`std:random` 等外部环境能力，严禁使用 `async`/`await`/`Task`、`Atomic` 或写外部 `mut` 绑定。
2. **无跨槽位写冲突**：每个迭代点只通过表达式返回值产出当前索引对应的新元素，无法偷写其他索引槽位，从构造上 100% 杜绝数据竞争（Data-Race Free by Construction）。
3. **与串行 `loop` 严格划界**：`for` 体内禁止出现 `break`、`continue` 或外层 `return`；若误写 `break`，编译器报专属可读诊断：
   `cannot use 'break' inside parallel 'for' space expression; use sequential 'loop(init, { while, next })' for stateful early-exit iteration`。

### 2.3 `State` 列级/分区级并发、双缓冲快照与 RX `<Provider>` 静态模型注入

RX 编排层**不新增任何 XML 标签**，继续使用 `<Module>`、`<State>`、`<Parallel>`、`<Loop>`、`<Transaction>`、`<Provider>`，由编译器升级底层语义精度：

1. **列级效应行推导（Column-Level Effect Rows）**：
    - 在 `packages/compiler/src/rx/analysis/app_state/` 中，将 `*.state.zx` 内 `T[Id<Tag>]` 字段的访问路径跟踪细化到属性列：
        - 读取 `snap.bodies.pos` 记录 `Read(world.bodies.pos)`；
        - 写入 `draft.bodies.pos = ...` 或 `draft.bodies[id].pos = ...` 记录 `Write(world.bodies.pos)`；
        - 调用 `draft.bodies.insert(...)` / `.remove(...)` 记录 `Write(world.bodies.$topology)`（拓扑结构写与所有单列读写互斥，通常集中在帧末/帧首的实体生成与清理阶段执行）。
    - **RX `<Parallel>` 并发判定自动升级**：同一 `<Parallel>` 块下的多个 `<Call>` / `<Task>`，只要各自推导出的 `Write` 列集合两两不相交，且任一分支的 `Write` 列不与另一分支的 `Read` 列重叠（或均基于 `<Parallel>` 入口统一冻结的纪元快照只读并写回各自独立列），编译期即证明零竞争并放行多线程并行执行！
2. **实例分区级隔离（Key-Partitioned State）**：
    - 当 `*.state.zx` 定义多实例状态场 `rooms: RoomState[Id<RoomTag>]` 时，经 `for (room_id in snap.rooms) => stepRoom(snap.rooms[room_id], ...)` 批量演化全部活跃房间，天然自动分片到多核执行而无需任何用户态锁（`Mutex`）或 Actor 消息队列开销。
3. **三纪元按列增量发布与零成本回滚**：
    - `RootCell` 为每个列式场按列维护独立缓冲指针与 `u64` 列版本号：一帧若只更新了 `20` 个属性列中的 `2` 列（如 `pos` 与 `vel`），提交阶段仅原子切换这 `2` 列的指针并推进其列版本号，其余 `18` 列**零字节复制**继续共享，且只依赖 `bodies.hp` 的 `createSelector` 记忆化结果保持 100% 缓存命中！
    - 在 `<Transaction>` 内执行预测仿真步失败或主动取消时，直接丢弃未发布的脏列缓冲，主状态树毫发无损。
4. **泛化 RX `<Provider>` 支持 `pure` 计算模型静态注入（衔接 `M4-轻`）**：
    - 声明纯计算契约：`export declare pure capability IntegratorModel { ... }`（`pure` 修饰符强制所有实现模块的推导 effect 行为空，无 I/O、无 State 副作用）；
    - 因为编译器静态担保其纯度，`pure capability` 的方法**允许在 `for` 空间并行内核内部直接调用**；
    - 在 RX 中通过 `<Provider capability="integrator_model" with="./rk4_integrator" />` 在编译期对子树做静态调用图单态化克隆与内联（复用既有 `plan_cap_clones.zx`），实现**零虚表开销、零泛型复杂度**的引擎力场、数值求解器、材质着色节点与游戏技能插件化替换。

### 2.4 一处纯 ZX、三路零运行时静态代码生成（含 GPU 着色器后端）

```mermaid
flowchart LR
    A["ZX 源码: T[Domain] + for (...) => expr"] --> B["前端类型/符号维度/纯度校验 + bounds 区间证明"]
    B --> C["空间 IR: 多维算子融合 (Loop Fusion) + 列投影消除"]
    C -->|"CPU 目标 (默认)"| D["genz 结构化 Zig AST: @Vector SIMD + Cache Tiling + Work-Stealing"]
    C -->|"GPU 目标 / std:gpu"| E["结构化 Shader IR (WGSL / Metal MSL / SPIR-V 统一 Printer)"]
    B --> F["LayoutAbiTable 统一 CPU/GPU 内存对齐契约"]
    F --> D
    F --> E
```

1. **CPU 单核 SIMD 与算子融合通道**：
    - 同一函数内相邻的 `const a = for (i in dom) => f(i)` 与 `const b = for (i in dom) => g(a[i])`（当 `a` 无跨邻域随机读取且不逃逸出函数时）在 IR 层自动融合为单趟循环，不分配中间数组 `a`；
    - 最内层连续轴按目标架构宽度（AArch64 NEON 128-bit / x86-64 AVX2 256-bit / AVX-512）降级为结构化 Zig `@Vector` 运算 + 标量尾循环；2D/3D 邻域模板自动生成固定缓存分块（如 `32×32` Tile）提升 L1/L2 命中率。
2. **CPU 多核工作窃取通道**：
    - 当运行时元素总数 `total_elements >= grain_threshold`（按体内算术指令密度静态估算阈值，小维度如 `64` 元素直接走单线程零调度开销内联快路径！）时，自动切分连续索引块提交给 `parallel_map_runtime` 工作窃取线程池，并复用每线程可回卷 `zx_scratch_allocator`。
3. **GPU 着色器静态生成与平台无关 `std:gpu` 通道**：
    - 延续 `packages/compiler/src/hardware/`（`zxc fpga` -> SystemVerilog）已验证的“纯 `.zx` 直译异构硬件代码”架构，新建结构化 Shader AST 与 `shader_printer`（**严禁字符串拼接模板**），支持输出 **WGSL**、**Metal Shading Language (MSL)** 与二进制 **SPIR-V**；
    - 共享 `LayoutAbiTable` 静态校验 CPU 侧 `T[Domain]` 列缓冲与 GPU Storage/Uniform Buffer 的字节偏移与对齐（如 `f32[3]` 在 GPU Buffer 中自动按 16B 对齐步长或拆分为紧致 `f32` 三列以避免 `vec3` 12B/16B 跨端错位坑！）；
    - 对外提供平台无关标准能力模块 `"std:gpu"`（严禁暴露 `std:gpu/metal` 或 `std:gpu/vulkan` 分平台路径）：在 macOS 上底层静态对接 Metal、在 Linux/Windows 上对接 Vulkan/WebGPU；在无 GPU 的 CI 容器或单测中，可通过 `<Provider capability="gpu" with="std:test/gpu_cpu">` 零改动切换至确定性 CPU 仿真执行并做逐元素精度对拍。

---

## 3. 端到端完整代码示范（覆盖物理网格、3D 变换与 ECS 游戏帧管线）

以下代码严格遵循现行 zray 语法与排版规范（无分号、无注释、`snake_case` 内建属性、RX 单向无环编排）：

### 3.1 世界状态定义 `world.state.zx`

```zx
import { createState } from "std:state"

export enum BodyTag {
    Entity
}

export type Body = {
    pos: f32[3],
    vel: f32[3],
    rot: f32[3, 3],
    mass: f32,
    hp: i32,
    target?: Id<BodyTag>
}

export type World = {
    bodies: Body[Id<BodyTag>],
    wind_grid: f32[64, 64, 64, 3]
}

export default createState({
    name: "world",
    initialState: {
        bodies: Field.empty(),
        wind_grid: Field.filled(0.0)
    }
})
```

### 3.2 三维连续风场扩散内核 `diffuse_wind.zx`（只读写 `wind_grid`）

```zx
import { useState } from "std:state"

import world from "./world.state"

export type Input = {
    diffusion: f32,
    dt: f32
}

export type Output = void

export default function (in: Input): Output {
    const [snap, set_world] = useState(world)
    const rate = in.diffusion * in.dt
    const u = snap.wind_grid

    const next_wind = for ([z, y, x] in [1..63, 1..63, 1..63] with u) => (
        - u[z, y, x]
        - add (
            u[z - 1, y, x] + u[z + 1, y, x] + u[z, y - 1, x] + u[z, y + 1, x] + u[z, y, x - 1] + u[z, y, x + 1] - u[z, y, x] * 6.0
        ) * rate
    )

    set_world(draft => {
        draft.wind_grid = next_wind
    })
}
```

### 3.3 代际句柄目标追踪 `refresh_target_locks.zx`（只读 `pos`/`target`，只写 `vel` 列）

```zx
import { useState } from "std:state"

import world from "./world.state"

import type { BodyTag } from "./world.state"

export type Input = {
    homing_accel: f32,
    dt: f32
}

export type Output = void

export default function (in: Input): Output {
    const [snap, set_world] = useState(world)

    const next_vel = for (id in snap.bodies) => steerTowardTarget(
        snap.bodies.pos,
        snap.bodies.vel[id],
        snap.bodies.pos[id],
        snap.bodies.target[id],
        in.homing_accel * in.dt
    )

    set_world(draft => {
        draft.bodies.vel = next_vel
    })
}

function steerTowardTarget(
    positions: f32[Id<BodyTag>, 3],
    vel: f32[3],
    self_pos: f32[3],
    target: Id<BodyTag>?,
    dv: f32
): f32[3] {
    if (target.is_null) {
        return vel
    }

    const target_pos = positions[target]

    if (target_pos.is_null) {
        return vel
    }

    const dir = (target_pos - self_pos).normalized

    return vel + dir * dv
}
```

### 3.4 运动积分与总动能归约 `integrate_motion.zx`（只读 `vel`/`mass`/`wind_grid`，只写 `pos` 列）

```zx
import { useState } from "std:state"

import world from "./world.state"

export type Input = { dt: f32 }

export type Output = { kinetic_energy: f32 }

export default function (in: Input): Output {
    const [snap, set_world] = useState(world)

    const next_pos = for (id in snap.bodies) => (
        snap.bodies.pos[id] + (snap.bodies.vel[id] + sampleWind(snap.wind_grid, snap.bodies.pos[id])) * in.dt
    )

    const kinetic_energy = (
        for (id in snap.bodies) => snap.bodies.mass[id] * snap.bodies.vel[id].norm_sq * 0.5
    ).sum

    set_world(draft => {
        draft.bodies.pos = next_pos
    })

    return { kinetic_energy }
}

function sampleWind(grid: f32[64, 64, 64, 3], pos: f32[3]): f32[3] {
    const cell = (pos * 0.5).floor.try_u32.or_zero

    return grid[cell.z & 63, cell.y & 63, cell.x & 63]
}
```

### 3.5 编译期防数据竞争的完整帧管线 `step_frame.rx`

```rx
<Module>
    <Type from="frame_model" as="Frame" />
    <State from="./world.state" as="world" />

    <Args in={Frame.TickInput} out={Frame.FrameSummary} />

    <Parallel>
        <Call fn="./diffuse_wind" in={{ diffusion: $in.diffusion, dt: $in.dt }} />
        <Call fn="./update_combat_hp" in={$in} />
        <Call fn="./refresh_target_locks" in={{ homing_accel: $in.homing_accel, dt: $in.dt }} />
    </Parallel>

    <Call fn="./integrate_motion" in={{ dt: $in.dt }} />
    <Call fn="./extract_render_packet" in={{ camera_proj_view: $in.camera_proj_view }} />

    <Return
        value={{
            kinetic_energy: $ctx.integrate_motion.kinetic_energy,
            packet: $ctx.extract_render_packet
        }}
    />
</Module>
```

---

## 4. 分阶段执行计划（`FD-0..8`，后置排期、先试点后扩面）

> **排期与执行纪律**：
>
> 1. **严格后置**：本专项排在编译器与全栈自举（`SH-*`、`FS-5`）、可变值语义（`MVS-0..7`）以及构建速度/峰值内存优化（`RSS-1..2`、`BS-1..6`）主线稳定之后启动，不抢占在途主线资源。
> 2. **先原型实测再动编译器（[WAY.md](../WAY.md)）**：必须先通过 `FD-0` 手写目标 Zig / Shader 原型验证五大领域基准均达到同机手写原生 Zig/C++ 的 **`>= 94%`**（误差 `<= 6%`，空闲环境单独隔离测量），再推进前端与 `genz` 实现。
> 3. **编译器能力提交与业务/基准迁移提交严格分离（`AR-31`）**：新语法在完成三阶段自编译不动点并晋升新 `stage0` 之前，严禁写入编译器自举源码。

### `FD-0`：五大领域手写目标 Zig / Shader 降级原型与三维 Go/No-Go 验证（零编译器改动）

- **范围**：在本地实验基准目录（不污染生产包）构建 5 个代表性端到端微基准的目标降级原型，与同机等价手写原生 Zig（及 Metal Compute 参考实现）在空载隔离环境下对比运行耗时、峰值内存与产物体积：
    1. **3D 几何蒙皮**：`100,000` 顶点骨骼变换（`f32[4, 4] @ f32[4]` + 法线归一化）；
    2. **科学计算网格**：`512×512` 双精度 2D 热传导模板迭代与 `256×256` 矩阵乘法（验证分块与 `@Vector` FMA 降级）；
    3. **游戏引擎 ECS**：`100,000` 实体（含 `pos`、`vel`、`rot`、`hp`、`target?: Id<BodyTag>`）自动 SoA 列式步进 vs AoS `Body[]`（验证缓存吞吐提升与 `Id<Tag>` 8B Niche 零开销代际校验）；
    4. **多房间并发状态**：`10,000` 个独立对战房间 `RoomState[Id<RoomTag>]` 分区并发步进与按脏列增量快照切换；
    5. **CPU/GPU 同源内核**：三维 `64³` 风场扩散 + 百万粒子积分在 CPU SIMD/多核与 Metal/WGSL Compute 上的布局对齐（特别验证 `f32[3]` 列拆分/16B 对齐消坑方案）与数值一致性。
- **验收标准（Go/No-Go）**：5 项原型吞吐均达到手写原生 Zig 的 **`>= 94%`**、热循环零额外堆分配，且 SoA 列式原型相对 AoS `Body[]` 在部分列更新负载上取得 `>= 2.5x` 实测吞吐提升。

### `FD-1`：定长小维度数值向量/矩阵（`Scalar[N]` / `Scalar[M, N]`）、封闭 `@` 算子与多维静态常量

- **涉及包与目录**：
    - `packages/core/src/{type_table,expression_table}`：新增定长形状数值类型元数据列（元素标量类别、`rows`、`cols`）与矩阵缩并表达式 `ExpressionKind.MatMul`（`@`）、分量重排 `ExpressionKind.Swizzle`；
    - `packages/compiler/src/zx/{frontend,analysis,ir}`：解析类型位置 `T[N]` / `T[M, N]`、`@` 二元运算符、`.x`/`.xy`/`.xyz` 分量投影与内建几何属性（`.dot`/`.cross`/`.norm`/`.norm_sq`/`.normalized`/`.transpose`/`.det`/`.try_inverse`），放开 `constants/` 对二维/多维数值字面量 `export const` 的支持；
    - `packages/genz/src/analysis/`：将 `Scalar[N]` 与小方阵直降为栈上对齐数组/`@Vector` 原语运算与展开的 FMA 序列（大矩阵只读参数自动走 `*const` 借用）；
    - `packages/lint/` & `packages/cli/`（`zxc format`）：支持 `@` 运算符排版、多维数值常量紧凑对齐排版。
- **验收标准**：`3D` 向量/矩阵与四元数变换单测全绿、零堆分配（`failing_allocator` 通过），隔离基准对齐手写 Zig `>= 94%`。

### `FD-2`：密集多维连续网格 `T[D1..Dk]`、零拷贝 Strided 子视图切片与 `bounds/` 静态维度证明

- **涉及包与目录**：
    - `packages/compiler/src/zx/{frontend,analysis}`：支持 `1..4` 维动态/符号维度类型（`f64[M, N]`、`f64[_, _]`）、`Field.filled`/`Field.fromSlice`、多维下标 `g[y, x]` 与范围/降维切片 `g[a..b, c..d]` / `g[z, .., ..]`；同函数签名同名符号维度自动生成相等契约；
    - `packages/genz/src/analysis/{uniqueness,bounds,growth}`：落地 64B 对齐单块连续存储与 Strided 只读视图（`cap = 0`）借用生命周期跟踪，联动 `MVS-5` 单一所有者 `zx.drop` 确定性释放；在 `bounds/` 注入多维轴区间约束，静态消除已证明安全的内层下标越界检查。
- **验收标准**：正反例单测覆盖维度失配拦截、切片存活期写原网格报错（`ownership-conflict`）、零拷贝切片 `expectZeroCopies` / `expectZeroHeapAllocs` 断言通过。

### `FD-3`：强类型代际句柄 `Id<Tag>` 与结构体场 `T[Id<Tag>]` 自动 SoA 列式布局

- **涉及包与目录**：
    - `packages/core/src/type_table/` & `packages/compiler/src/zx/analysis/`：注册名义代际标量 `Id<Tag>`（8 字节，`NonZeroU32` 代际号赋能 `Id<Tag>?` 零额外空间 Niche 优化）及记录结构体场 `T[Id<Tag>]`；支持 `.insert`、`.remove`、`bodies[id]`（返回 `T?`）、`.has(id)` 与零拷贝列投影 `bodies.<field>`（返回 `FieldType[Id<Tag>, ...]`）；
    - `packages/genz/src/analysis/`：将 `T[Id<Tag>]` 自动拆分为稀疏代际路由头 + 按字段独立 64B 对齐连续列（彻底不生成 AoS 结构体数组），生成代际号比对快路径与 `O(1)` 整列指针读取/替换。
- **验收标准**：悬垂旧 `Id` 槽位复用后读取 100% 返回 `null`、跨 `Tag` 混传编译报错、单列投影 `bodies.pos` 零字节复制且 `100K` 实体单列扫描缓存吞吐对齐 `FD-0` 原型。

### `FD-4`：`for` 空间并行推导表达式、多维算子融合、CPU SIMD/多核降级与 `stage0` 晋升

- **涉及包与目录**：
    - `packages/compiler/src/zx/frontend/parser/expressions/`：启用已预留的 `Keyword.For` + `Keyword.In`（[keyword_model.zx](../packages/compiler/src/zx/frontend/lexer/keyword_model.zx)），解析 `for (idx in domain [with base]) => expr` 及多表交集 `a & b`；
    - `packages/compiler/src/zx/analysis/`：实施严格纯度校验（空 effect 行、零 hook、零外部可变捕获）与禁 `break`/`continue` 友好诊断；识别链式 `.sum`/`.min`/`.max`/`.reduce` 融合归约；
    - `packages/genz/src/analysis/`：落地同域生产者-消费者 `for` 循环融合（Loop Fusion）、2D/3D 模板缓存分块（Cache Tiling）、内层 `@Vector` 向量化、基于静态算力阈值的 `parallel_map_runtime` 多核工作窃取分发及固定树形确定性浮点归约；
    - **自编译晋升**：清缓存执行 `stage0 -> stage1 -> stage2 -> stage3` 三阶段自编译逐字节一致验证，确认构建耗时与峰值 RSS 无退化后晋升新 `stage0`（自此允许编译器自身 IR 表按需评估采用 `Id<Tag>` 列式表替代手搓裸 `u32` 平行数组）。

### `FD-5`：`State` 列级/分区级效应行推导、按脏列增量快照与 RX `<Parallel>` 并发帧管线

- **涉及包与目录**：
    - `packages/compiler/src/rx/analysis/app_state/`：将 `*.state.zx` 中 `T[Id<Tag>]` 的读写效应行细化到 `slice.field.<column>` 与结构拓扑 `slice.field.$topology`，升级 RX `<Parallel>` 静态冲突检查器支持同表异列并发与按 `Id` 分区并发；
    - `packages/genz/src/analysis/store/`（`app_state/`）：改造 `RootCell` 与 `SliceArena` 支持列式场的**按列独立指针、按列版本号与按脏列增量疏散回收**，打通 `createSelector` 列级依赖缓存命中与 `<Transaction>` `O(1)` 脏列丢弃回滚。
- **验收标准**：同表异列 `<Parallel>` 并发更新通过编译且多核加速线性有效；同列并发写编译期精准报错指明冲突列名；单帧改 2 列保留 18 列时未改列零字节复制，`createSelector` 未改列缓存命中率 100%；`<Transaction>` 回滚后状态与代际表 100% 复原。

### `FD-6`：泛化 RX `<Provider>` 支持 `export declare pure capability` 纯计算模型静态单态化（衔接 `M4-轻`）

- **涉及包与目录**：
    - `packages/compiler/src/zx/` & `packages/compiler/src/rx/analysis/context/`：支持 `export declare pure capability`，放开 `validate_cap_provider.zx` 硬编码的 17 项 `std:*` 白名单；编译器强制校验实现模块的推导 effect 行为空，允许 `for` 内核内部无开销内联调用 `pure capability` 操作并由 `plan_cap_clones.zx` 按 `<Provider>` 子树静态单态化。
- **验收标准**：通用常微分方程积分器（如 `rk4`）或物理引擎步进模块通过 `<Provider>` 静态切换 3 种不同力场/材质模型，生成机器码与手写直接内联调用性能一致（误差 `<= 2%`），无虚表、无闭包堆分配。

### `FD-7`：结构化 Shader IR、`for` 内核直编 GPU 着色器（WGSL / Metal / SPIR-V）与平台无关 `std:gpu`

- **涉及包与目录**：
    - `packages/compiler/src/hardware/`（或新建平行的 `packages/compiler/src/gpu_shader/`）：构建强类型结构化 Shader AST 与统一 `shader_printer`（零字符串模板），支持从纯 `for` 内核及纯辅助函数静态发射 WGSL、Metal MSL 与 SPIR-V，复用 `BT-26` `LayoutAbiTable` 强制校验并对齐 CPU/GPU 缓冲区内存布局；
    - `packages/std/src/gpu/` & `packages/std/src/sys/gpu*`：提供单一平台无关能力模块 `"std:gpu"` 及确定性纯 CPU 测试替身 `"std:test/gpu_cpu"`（支持 `<Provider capability="gpu" with="std:test/gpu_cpu" />` 在无 GPU CI 环境全自动对拍）。
- **验收标准**：三维流体/风场模板与十万粒子积分同一份 `.zx` 内核在 CPU 与 GPU 通路编译运行全绿，数值结果在 IEEE 754 ULP 容差内一致，生成 Shader 源码 100% 经官方校验器（`naga` / `spirv-val` / `xcrun metal`）零警告通过。

### `FD-8`：空间性能 `zxc lint` 规则、形式化 `.px` 证明联动与全栈示范/官网四语种文档同步

- **涉及包与目录**：
    - `packages/lint/src/semantic/`：新增空间计算防退化规则（如检测在 `for` 归约前做冗余中间物化、检测对列式表写全字段搬运循环提示改用单列投影更新）；
    - `packages/compiler/src/verification/`：将符号维度契约与 `for` 空间不变量接入 `zxc verify` / `.px` 伴随证明；
    - 文档与防漂移：同步更新根目录 [SKILL.md](../SKILL.md)、[zx_design_doc.md](zx_design_doc.md)、[rules/代码规范.md](../rules/代码规范.md) 与 `packages/website/content/`（中/英/日/韩四语种），全部示例代码纳入 `DX-5` 自动化编译防漂移回归套件。
