# Blood as Teacher：在不违背 zray 设计原则下可借鉴什么、如何落地（`BT-1..30`）

> **写作目的**：将 [Blood 语言](file:///Users/xwd/Documents/MatrixAges/blood)（`v0.0.19`）作为一面架构参照镜，逐项拆解其语言设计、验证引擎、编译基础设施、双层后端与工具链工程实践；以 zray 不可动摇的 8 条核心原则为标尺，筛选出**可直接偷师的高价值能力**、**需要借魂改壳的内核机理**、**必须坚决拒绝的反模式**，并给出已纳入 [终局自举任务清单](todos_self_hosted.md)、[冷构建 < 10s 与双层原生后端方案](zx_cold_build_10s_simd_backend_plan.md)、[内置列式 Map 与零拷贝视图方案](zx_columnar_map_views_plan.md) 与 [Blood as teacher 基准 Skill](../skills/blood-as-teacher/SKILL.md) 的分期执行与量化达标蓝图（`BT-1..30`）。
> **关联文档**：[Blood 语言特性全景](blood_features.md) · [终局自举任务清单](todos_self_hosted.md) · [构建速度五大瓶颈与增量/分片提速方案（`BS-1..6`）](zx_build_speed_architecture_plan.md) · [冷构建 < 10s 与双层原生后端方案](zx_cold_build_10s_simd_backend_plan.md) · [ZX 最小语法设计](zx_design_doc.md) · [RX 配置驱动设计](rx_design_doc.md) · [The Zero Way](the_zero_way.md) · [State 与 Hooks 重设计](zx_state_hooks_plan.md) · [形式化证明方案 PX](zx_formal_verification_plan.md)

---

## 1. 为什么拿 Blood 当 zray 的“镜子”与“老师”？

Blood 与 zray 站在同一条起跑线上：**全栈自举、追求 C/Rust 级原生与 Wasm 性能、无 GC / 无隐藏引用计数、静态效应边界控制、AI 编程友好、极速增量验证闭环**。但两者做出了截然不同的架构赌注：

- **Blood 的选择**：做一门“更干净、带代数效应、无 `'a` 生命周期语法、可热增量检查的 Rust 替代品”——保留了单一代码层、调用点 `mut`/`move`、`view T` 表面类型、完整单态化泛型 `<T>`、Trait 与用户态 `@deriver` 宏。
- **zray 的选择**：做 **RX（编排）/ ZX（纯原子值逻辑）/ PX（零侵入伴随证明）** 三支柱语言——在用户层彻底消灭指针、消灭 `'a` 生命周期、消灭 `needs` 手写签名、拒绝通用泛型与用户宏；在保留 RX 纯值边界的前提下，选择性吸收了**无指针可变值语义 `mut`（`MVS-0..7`：`mut name: Type` + Scale A 转发 + `mut bucket = s.m.get(k) ?? []` 单次探测投影 + 单一所有者 24B ABI）**，其余所有权/effect 行仍由编译器从第一性原理自动推断并静态编译为普通 Zig。

正因为**目标高度重合而约束边界清晰互补**，Blood 身上大量已经踩实并验证过的高杠杆工程实践，只需经过 zray 原则的严格过滤，就能低风险地合流到 zray 当前已打下的底座（`std:cli`、`State` 三纪元、全自动 effect 行推导、`genz/bounds/`、`ZC-1..4`、`.zxcir`）之上。

```mermaid
flowchart TD
    B["Blood 语言特性与基础设施"] --> F{"zray 8 条核心原则过滤"}
    F -->|"零冲突且高度契合"| T1["第一梯队: 直接偷师 (BT-1..5 / BT-7 / BT-9 / BT-12 / BT-26..28)"]
    F -->|"内核优良但外壳违例"| T2["第二梯队: 借魂不借壳 (BT-6 / BT-8 / BT-10 / BT-11 / BT-29 / 无指针mut)"]
    F -->|"zray 已有更优解法"| T3["第三梯队: 保持 zray 自身路径 (无pointer/lifetime / 自动Effect行 / .px无侵入证明 / Cursor / State三纪元)"]
    F -->|"直接触犯红线"| T4["第四梯队: 坚决拒绝 (move/view T / 'a生命周期 / 用户泛型Trait与宏 / 裸锁原子 / 内联契约 / 嵌入VM)"]
```

---

## 2. 过滤标尺：zray 的 8 条不可违背设计原则

任何从 Blood 借鉴的特性，必须同时通过以下 8 条铁律的审查：

| 编号   | zray 核心原则                         | 硬边界（不得触犯）                                                                                                                                                                                                                                    |
| ------ | ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **P1** | **RX / ZX / PX 三支柱与单向无环 DAG** | 编排归 `.rx`、原子计算归 `.zx`、形式化规格/契约归无侵入 `.px`；ZX 严禁引 RX，模块图严格无环。                                                                                                                                                         |
| **P2** | **无指针与最小显式可变边界**          | 用户层严禁 `*`/`&`/`move`/`view T` 与 `'a` 生命周期；仅在 `MVS-0..7` 采纳无指针 `mut` 值语义（`mut name: Type`、Scale A 转发与局部槽位投影），其余借用与快照（`copy(x)`）交给编译器推导。                                                             |
| **P3** | **Zero Runtime 与静态链接**           | 编译产物只静态链接普通 Zig 与显式原生模块；严禁嵌入语言专用运行库、GC、解释器或运行时动态闭包对象。                                                                                                                                                   |
| **P4** | **Zero Copy 与第一性原理编译器优化**  | 复合值默认借用/共享，独占时原地更新（`reserveExclusive` / `callThread`）；严禁为绕开编译器缺陷把业务代码写歪。                                                                                                                                        |
| **P5** | **结构化 IR 全链路禁模板**            | Zig 代码生成与编译器前中端严禁字符串拼接、源码模板或 `RawCode`，必须通过结构化 AST / `zx.ir` + 统一 `printer` 输出。                                                                                                                                  |
| **P6** | **最小稳定语言面（`M4-轻`）**         | 暂不做全套用户泛型 `<T>`、Trait 系统与通用 `comptime`/宏反射；静态多态与能力组合泛化既有 `<Provider>` 调用图单态化引擎（已落地容器式 `<Provider>...</Provider>`、`capability="cap.method"` 洋葱包装层与 `args={{ ... }}` + ZX 只读 `Context` 注入）。 |
| **P7** | **显式能力边界、平台无关与零越界**    | 环境能力走 Effect Module 直调 + 全自动推断 effect 行 + `<State>`/`<Provider>`；标准库严格平台无关；禁止面向用户导出 `mutable_opaque`/原子原语/裸内存写。                                                                                              |
| **P8** | **工具链单一事实源与 AI 友好规范**    | 全部语法/格式化/Lint/未引用检查仅在 `zxc` 本体实现；源码禁注释、90 列排版、6 条 Barrel 规范、`snake_case` 内建属性。                                                                                                                                  |

---

## 3. 四档评估总览

### 3.1 第一梯队：可直接高价值偷师的 8 项特性（零原则冲突）

1. **语义级性能与防踩坑 `zxc lint` 规则扩充（→ `BT-1`）**：补充 `loop-transient-buffer`、`remove-front-in-loop`、`discarded-allocating-call`、`silent-try-discard`、`swappable-str-params`、`redundant-check-before-match`、`assertless-test`、`unchecked-hash-mul` 等 8 条零新语法静态检查。
2. **AI 友好的结构化代码图谱查询与自观测 CLI（→ `BT-2`）**：基于现已完成的 `std:cli` 命令树增加 `zxc map --sig --deps`、`zxc show --callers`、`--self-profile[-json]` 与 `zxc profile --static`（统计生成 Zig 中残留 `fromSlice(..., 0)` / `duplicate` / 边界检查数），减少 AI 上下文膨胀与手工查表。
3. **可复现基准 JSON 回执与文档防漂移渲染（→ `BT-3`）**：将所有性能宣称绑定 commit、硬件、工具链版本与方法论 caveat 存入 `benchmarks/receipts/*.json`（避开 `docs/` 禁止提交 `.json` 的仓规）并由统一渲染器回写文档标记，过时条目显式标为 `historical`。
4. **测试期零分配 / 零拷贝硬预算断言与分配器调试三开关（→ `BT-4`）**：在测试/调试态提供 `ZXC_RT_SCRUB=1` / `NOCACHE=1` / `GUARD=1` 与测试包装 `expectZeroHeapAllocs` / `expectZeroCopies`（Release 产物 0 指令，守住 `P3`），为 `P4` 零拷贝契约与未来 `.px` `memory`/`copies` 证明建立动态防退化门禁。
5. **供应链级包能力防火墙与传递链 `grants`（→ `BT-5`）**：第三方依赖默认 `caps: []`、`allow_ffi: false`；间接依赖需由根清单 `pkg.yaml` 逐跳写 `grants: [{ via, caps }]` 放行。直接复用 zray **全自动推导出的 effect 行与 `.zxcir` 模块契约**，比 Blood（需手写 `needs`）更无痛。
6. **纯 ZX `Tape` 属性测试 + 标量差分对拍 + 有限状态机模型检测（→ `BT-7`）**：零语言语法改动，用纯 ZX 实现 `Tape` 随机选择带、ShortLex 缩减、`bt1_` 回放令牌、SIMD 内核 vs 标量参考差分对拍，以及 `*.state.zx` / 网关状态机的有限探索与先失败变异门禁。
7. **5 级测试纯度自动分级缓存（`TestTier`）与 1-Hop 增量路由（→ `BT-9`）**：利用 zray 纯 ZX（effect 行为空 + 无 hook/State）与 `<Provider>` 静态替换天然可判定的优势，自动划分为 `Pure` / `TargetPure` / `Sandboxed` / `HostEffectful`，跨提交缓存纯测试结果并按修改文件 1-hop 精确选测。
8. **纯 ZX 零 SMT 确定性区间/差分边界证明器 + 零搜索回放核（→ `BT-12`）**：对标 Blood `compiler/prove` + `witness.blood`，在既有的 26 文件 `packages/genz/src/analysis/bounds/` 基础上落地 `Infer` / `Check` 双模式与零搜索回放核，在 `zxc build` 零 Z3 延迟消除越界/溢出检查，同时直接为 `.px` 规划中的 V8 证书检查器打样。

### 3.2 第二梯队：借魂不借壳——按 zray 哲学变形吸收的 4 项机理

| 编号            | Blood 原型                                                                                                                | 必须剥离的外壳（违背何原则）                                                                                                                                           | 在 zray 中的变形吸收落点                                                                                                                                                                                                                                                                                                                                                                                                                               |
| --------------- | ------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **`BT-6`**      | 确定性单线程调度/文件系统仿真层（`Tasks.Deterministic` + `MemFs`）                                                        | 禁止引入 `provide { ... } { ... }` 语句块、函数签名 `needs` 与用户可见 `Task` 调度器（违 `P1`/`P6`/`P7`）。                                                            | **直接对接 RX `<Provider>` 静态单态化（已落地 Wrapping Layers `PW-1..3`）**：保持 `std:fs`/`std:time`/`std:http`/`std:random`/`std:log` 能力声明不变，提供官方 `std:test/*` 内存替身模块，测试 `.rx` 用容器或自闭合 `<Provider capability="fs" with="std:test/fs">`、`capability="cap.method"` 单方法直绑、统一 `with` 洋葱叠加/截断与 `args={{ ... }}` + ZX 只读 `Context` 注入，业务 `.zx` 零改动。                                                  |
| **`BT-8`**      | `IoKind` 错误细分、`OsPath` 原始字节路径、`SecureMap`（vs `Wyhash`/`Map`）                                                | 禁止把 `std.os.target() is .Linux` 等平台判断暴露给应用代码（违 `P7` 平台无关红线）。                                                                                  | **注入现有 `std:sys/*`、`std:fs`、`std:path`、`std:cli` 与网关底座**：统一平台无关 `IoKind` 语义错误（替代粗粒度异常）、补全 `std:fs` 原始字节路径接口；保留内建 `Map`/`Set` 无种子确定性 `Wyhash`（`packages/genz/src/analysis/map_runtime/declarations/hash/key.zx`），新增 `std:secure_map`（SipHash-1-3 + 随机密钥）供公网不可信输入使用。                                                                                                         |
| **`BT-10`**     | 字段级读写摘要（规则 5）与分支释放借用（Polonius）                                                                        | 禁止引入调用点 `mut`/`move`、表面 `view T` 与 `from { ... }`（违 `P2`）。                                                                                              | **全数沉入 `genz` 内部分析**：延续 `ZC-1..4`，在 `uniqueness/function/summary/`、`state/borrowing/` 与 `loop_copy/` 引入字段位图读写摘要与早退分支借用释放，不改一行用户语法即可继续削减残余 `copy(...)`。                                                                                                                                                                                                                                             |
| **`BT-11`**     | 内容寻址 `store_v2`、双层缓存与预编译 `std-store` + 双后端差分（`DIFF=1`）                                                | 禁止取消文件路径身份改为无路径数据库托管源码（违 `P1` 与 `The Zero Way`）。                                                                                            | **吸收双层指纹分离与预编译包产物**：保留磁盘 `.zx`/`.rx` 文件路径，将 `semantic_cache/` 与 `backends/zig/fingerprint/` 拆为 `interface_digest` + `body_digest` 双层摘要；发布随 `zxc` 打包的预编译只读 `std.zxcir`；并在 `CB-3` 落地 `ZXC_BACKEND_DIFF=1` 快慢双后端自动对拍。                                                                                                                                                                         |
| **`BT-26..29`** | 双层自举后端（`codegen` 共享布局 + `std_archive` + `Const/Cold/Hot` 分片 + `dev_*` 槽位热补丁/页签名 + 进程内 `libLLVM`） | 禁止把 BIR VM/闭包跳板塞入用户运行产物（违 `P3`），禁止用字符串拼接生 LLVM IR 或回扫生成文本（违 `P5`），且不在自举前抛弃 Zig 后端去硬啃 12.8 万行全量 LLVM 文本后端。 | **两阶段合流 `zx_cold_build_10s_simd_backend_plan.md`**：`MVS-5` 后先落地双后端唯一 `LayoutAbiTable`（`BT-26`）、预编译 `libzxc_std.a` 反向裁剪（`BT-27`）与分片 `Const/Cold/Hot` 三档分层（`BT-28`）；`FS-5` 后在 `CB-3d..f`（`BT-29`）落地预留槽位二进制热补丁 + 137 行零页缓存苹果自签名、结构化 `NativeGap` + 三路逐字节对拍，以及编译器宿主侧按需 `dlopen` 进程内 `libLLVM 18+`（强类型结构化 LLVM IR 内存直出 `.o`，用户产物仍 100% 静态链接）。 |

> 说明：对于 Blood 的“高杠杆 `@derive`（如 `std.SoA` / `Eq`）”，基于 `P6`（`M4-轻`）坚决不开放用户态宏/反射；仅保留在 `genz` 内部对热路径循环数组布局做零语法自动优化的评估空间（衔接 `AR-13`/`AR-22`）。

### 3.3 第三梯队：zray 已有结构性优势的领域（保持自身定力）

| 维度               | Blood 现状与痛点                                                                                                     | zray 已有/定案设计                                                                                  | 为何保持 zray 路线更好                                              |
| ------------------ | -------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------- |
| **所有权心智负担** | 需在签名与调用点显式区分 borrow/`mut`/`move`/`view T`，存在 `live_view`/`moved_read_param`/`view_escapes` 等高频报错 | 无指针、零调用点修饰；仅需保留历史快照时写 `copy(x)`，其余由 `genz` 自动推导借用与原地复用          | AI 与开发者只写值语义逻辑，不会被 `view str` 标注或 `move` 仪式卡住 |
| **效应与染色**     | 必须逐层手写 `needs { ... }`，且第二类闭包无法写 `needs`                                                             | Effect Module 直调 + 编译器全自动推导 effect 行，普通辅助函数无传染性样板                           | 兼得最小权限校验与代码零样板，且不给函数签名染色                    |
| **形式化证明边界** | `requires`/`ensures` 为运行时检查且写在业务源码中；`pkg/verify` 仅检验独立模型                                       | 无侵入伴随 `.px` 文件（RX/ZX/PX 三支柱），支持 `->` 管道推导链、精准字节上限 `memory` 与零复制证明  | 业务源码 100% 干净，静态证明结果有能力直接驱动下游优化              |
| **应用内共享状态** | 依赖 `Shared<Mutex<T>>` 与手动 `defer release_mutex_with` 防死锁与线性泄露                                           | `*.state.zx`（`createState`）+ 三纪元无锁快照读 + 按 slice 增量疏散 + `<Transaction>` 自动提交/回滚 | Redux 单向数据流天然杜绝手动锁死锁、线性忘记释放与状态撕裂          |
| **协程与迭代抽象** | 仅支持 `loop (...) { continue(...) }` 与 `for`，无通用惰性序列与双向协程                                             | 编译期融合零分配的 `Seq<T>` + 无栈标签联合双向 `Cursor<Y, R?, N?>` + 内建 `walk` 与 `parallelMap`   | 在无堆分配、无运行时协程调度的前提下，干净表达复杂状态机与分治并行  |
| **异构与前端对接** | 主攻原生与 Wasm C ABI                                                                                                | 原生 `*.gateway.rx` 服务声明、Node N-API 直转与 FPGA SystemVerilog 生成                             | 更贴合全栈服务、网关与硬件加速边界                                  |

### 3.4 第四梯队：坚决拒绝偷师的 8 项特性（红线反面清单）

| 坚决拒绝的 Blood 特性                                                                 | 触犯的 zray 原则                           | 强行引入后的直接恶果                                                                                                                                                                                                                                                                                                                      |
| ------------------------------------------------------------------------------------- | ------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **1. `move` 移交注解、表面 `view T` 类型与 `'a` 生命周期**                            | `P2`（无指针可控值语义）                   | 破坏 ZX 纯值统一心智模型，制造大量 `.to_owned()` 机械仪式。注：早期曾连同 `mut` 一并归入拒绝项，后于 `MVS-0..7` 演进为选择性采纳**无指针 `mut` 值语义**（`mut name: Type` + Scale A 转发 + `mut bucket = s.m.get(k) ?? []` 单次探测投影 + 单一所有者 24B ABI，RX 边界仍保持纯值进出），而 `move`、`view T` 与 `'a` 生命周期继续坚决拒绝。 |
| **2. 取消 `import` 的全局 `namespace` + 数据库独占源码**                              | `P1`（文件路径身份）& `P8`（Barrel 规范）  | 打破 zray 按目录组织与 6 条 Barrel 清晰依赖图，导致代码脱离普通文件系统与 `git` diff 直观审阅。                                                                                                                                                                                                                                           |
| **3. 全套用户泛型 `<T>` + Trait 系统 + `@deriver`/`std.meta` 宏反射**                 | `P6`（`M4-轻`）& `P3`                      | `M4` 实证已证明当前自举代码几乎不需要用户泛型；引入 Trait 解析、孤儿/重叠判定与 AST 元编程将引爆编译器复杂度与冷编译时间。                                                                                                                                                                                                                |
| **4. 面向应用暴露 `std.Unsafe`/`Ptr`、裸 `Mutex`/`Atomic`/`Channel`/`Shared`**        | `P7`（禁越界与安全边界）                   | 绕开 `<State>` 单向数据流与 `<Parallel>` 编译期冲突检验，立刻把数据竞争、死锁、裸指针悬垂与内存越界重新放进应用层。                                                                                                                                                                                                                       |
| **5. 生产 `.zx` 内联 `requires`/`ensures`/`@budget` 与应用层 `std.os.target()` 分支** | `P1`（`.px` 零侵入）& `P7`（严格平台无关） | 把证明/性能注解与跨平台 `#ifdef` 式分支重新混入业务 `.zx`，污染代码可读性并破坏跨平台统一抽象。                                                                                                                                                                                                                                           |
| **6. 将语言虚拟机（BIR VM）能力带入最终运行产物**                                     | `P3`（Zero Runtime）                       | 即使只保留轻量字节码解释器，也会彻底违背全静态链接普通 Zig 的底线。                                                                                                                                                                                                                                                                       |
| **7. 默认可变 `let` 与点调用隐式就地修改（如 `xs.sort()` 无返回值改原变量）**         | `P2` & `P4`                                | 混淆不可变绑定 `const` 与可控状态边界；只有显式 `mut` 绑定/参数（`MVS-0..7`）才允许直接写入，防止普通 `.sort()` 等调用静默篡改只读入参。                                                                                                                                                                                                  |
| **8. 强制在函数签名手写 `needs { ... }`**                                             | `P7`（effect 行由编译器推断）              | 让所有中间辅助函数和重构承受严重的签名传播税，违背“能由编译器推算的交由编译器”的核心信条。                                                                                                                                                                                                                                                |

---

## 4. 执行细节蓝图（`BT-1..12`，已排入 `todos_self_hosted.md`）

> **实施总纪律**：全数遵循 [工程执行与自举迁移方法](../WAY.md)——先小范围试点验证，再扩面；纯诊断/Lint/工具链任务不混编删 Zig 自举；任何新规则或性能开关均由 `zxc` 单一事实源实现（`P8`）。

### 第一阶段：近期速赢（零新语言语法、免 `stage0` 晋升）

#### `BT-1`：8 条语义与性能防踩坑 `zxc lint` 规则

- **目标文件**：`packages/lint/src/semantic/`（新增 `perf/` 或归入 `semantic/`）、`packages/lint/src/policy/`、`packages/cli/src/cli/lint/`、`packages/test/tests/semantic_lint/`。
- **规则设计细则**：

| 规则 ID                        | 检测目标（AST / 语义条件）                                                                                                        | 误报豁免与修复指引                                                                          |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| `loop-transient-buffer`        | `loop`/`walk` 的 `next` 体内每轮声明空数组 `[]` 并 `.push`/`.concat` 后在单轮内丢弃                                               | 允许逃逸到 `s.out` 状态字段；提示把缓冲移到 `loop` 外部通过 `Array.withCapacity` 复用或归并 |
| `remove-front-in-loop`         | `loop` 内对状态数组执行 `.slice(1, ...)` / `.tail` / `.splice(0, 1, ...)` 并写回同字段                                            | 允许只读单次截取或先倒序后 `.pop()`；提示改用游标索引 `s.i += 1` 达到线性复杂度             |
| `discarded-allocating-call`    | 调用返回 `T[]`/`string`/`Map`/`Set` 且无状态修改/I/O 副作用的纯函数却未绑定返回值                                                 | 跳过 `void` 函数与显式 `const _ = ...`（若有语义必要）；提示使用结果或移除死调用            |
| `silent-try-discard`           | `const [err, _] = try ...` 或 `const [err, val] = try ...` 后全控制流未读取 `err` 且非兜底清理                                    | 跳过明确文档化的测试清理路径；提示返回、抛出或记录 `err`                                    |
| `swappable-str-params`         | 文件内私有函数对象入参或模块 `Input` 含连续 4 个及以上同类型 `string` 字段                                                        | 仅作 `warning` 提示；建议包装为具名枚举/结构字段防传参错位                                  |
| `redundant-check-before-match` | `if (x.is_not_null)` 或分支判定后紧接同一变量冗余全量 `match`（无 `else` 与中间语句）                                             | 在 `packages/lint/src/semantic/` 合并流敏感收窄，提示单次 `match` 完成                      |
| `assertless-test`              | 测试函数体（`packages/test/` 及 `*_tests.zx`）不含任何断言、显式 `throw` 或名含 `assert`/`expect`/`check`/`verify` 前缀的辅助调用 | 支持跨同文件辅助函数 1 层传递检查，消除“永远绿”的空壳测试                                   |
| `unchecked-hash-mul`           | 含 `^`/`>>`/`<<` 位混洗与大奇数乘法常量的表达式未使用回绕乘 `*%`（而用了检查乘 `*`）                                              | 仅针对同时出现混洗移位/异或与大乘法常量的哈希片段，防发布态意外溢出 trap                    |

- **试点与验收**：先在 `packages/std/src/` 与 `packages/lint/src/` 跑通 `--dry-run` 清洗误报并全清存量命中，再开启 `warning`/`error` 门禁并在 `packages/test/tests/semantic_lint/` 补齐正反例测试。

#### `BT-2`：AI 友好代码图谱查询与编译器自观测 CLI

- **目标文件**：`packages/cli/src/arguments/spec/{command_ids,tool_commands,cli_spec}.zx`、`packages/cli/src/cli/`（新建 `inspect/` 与 `profile/`）、`packages/compiler/src/zx/modules/`、`packages/genz/src/analysis/`。
- **命令行接口与输出契约**：
    1. `zxc map [PATH|GLOB] [--sig] [--deps] [--json]`：直接输出匹配 `.zx`/`.rx`/`*.state.zx` 模块的规范化路径、导出 `Input`/`Output` 类型签名、推断出的 `std:*` effect 行、`<State>` 边界与直接依赖边，替代 AI 整文件 `read_file` 与手写清单。
    2. `zxc show [--callers] <target>`：基于模块依赖图反查所有调用该 `.zx`/`.rx`/导出符号的调用方列表与精确行列号。
    3. `zxc check|build --self-profile[-json]`：记录并输出 `load` / `parse` / `analyze` / `rx-infer` / `uniqueness` / `genz-emit` / `zig-compile` / `link` 各阶段墙钟耗时、增量缓存命中率与峰值 RSS。
    4. `zxc profile --static <entry> [--compare <baseline.json>]`：扫描生成 Zig AST/产物统计残留 `fromSlice(..., 0)` 次数、`duplicate` 拷贝次数、循环内堆分配点与未消除越界检查数；配合 `--compare` 在拷贝/检查数回退时返回非零退出码。
- **验收**：全命令统一注册于 `"std:cli"`（`zxc --commands-json` 自动收录），补齐 CLI E2E 快照单测。

#### `BT-3`：可复现基准 JSON 回执与文档防漂移渲染

- **目标文件**：新建 `benchmarks/receipts/*.json`（严禁放 `docs/` 下，遵守仓规排除规则）、`scripts/bench_receipts.py`（仅负责基准 JSON 校验、隐私泄漏扫描与 Markdown 占位区渲染，严禁触碰任何 zray 语法/lint 逻辑，守 `P8`）。
- **Schema v1 契约**：必填 `schema_version: 1`、`suite`、`commit`（40 位 hex）、`date_utc`、`machine`（脱敏硬件/OS）、`toolchains`、`watch_paths`、`results`、`caveats`；可选 `status` 与 `historical`（当 `watch_paths` 代码变动导致基准过期时自动/手动标为历史记录）。
- **渲染与门禁**：文档中使用 `<!-- bench:begin <id> -->` ... `<!-- bench:end -->` 锚点，由 `scripts/bench_receipts.py --render` 同步表格；CI 与验收通过 `--check` 检查无漂移，并扫描回执 JSON 中不得出现本机用户名、绝对主目录路径或内网域名。

#### `BT-4`：测试期分配器三调试开关与零分配 / 零拷贝硬预算断言

- **目标文件**：`packages/core/src/memory/arena.zig`、`packages/genz/src/analysis/arena_runtime/`、`packages/genz/src/analysis/store/epoch/`、`packages/genz/src/analysis/growth/declarations/`、`packages/test/`。
- **实现细节（Release 零指令开销，严格守 `P3`）**：
    1. **三调试开关（仅在 `Debug`/`ReleaseSafe` 测试期读取环境变量）**：
        - `ZXC_RT_SCRUB=1`：在 `arena.reset()` 与 `State` 纪元疏散回收旧块时用 `0xDD` 覆写释放区并在复用前校验，第一时间抓出悬垂切片与跨帧越界写；
        - `ZXC_RT_NOCACHE=1`：绕过复用缓冲池直通底层分配器，方便配合 ASan / `leaks` / Instruments 定位源头；
        - `ZXC_RT_GUARD=1`：测试态对大块分配附带前后保护页检测越界写。
    2. **零分配 / 零拷贝预算断言**：在测试运行库提供 `expectZeroHeapAllocs` 与 `expectZeroCopies` 包装（基于线程局部单调计数 + `CountingAllocator` 与 `genz` 测试模式拷贝计数钩子，比较窗口前后增量，违约时打印触发拷贝的 ZX 源码坐标）。
- **试点与验收**：先接入 `std:json`、`std:csv`、`std:bytes`、`std:compress`、`std:regex` 及 `State` 三纪元 10^6 次更新压测，确保 Release 编译产物字节不变。

---

### 第二阶段：中期架构协同（衔接包管理、`<Provider>`、`packages/std` 与测试提速）

#### `BT-5`：供应链级包能力防火墙与传递链 `grants`

- **目标文件**：`packages/pkgs/src/workspace/manifest/`、`packages/pkgs/src/lock/`、`packages/cli/src/package/manifest.zig`、`packages/compiler/src/library/interface/`（`.zxcir` 导出 effect 行）、`packages/compiler/src/rx/analysis/context/`。
- **清单与授权协议设计**：

```yaml
name: my_service
version: 1.0.0
entry: src/main.rx
dependencies:
    csv: ^1.0.0
    http_client:
        version: ^0.4.0
        caps: [http, time]
    native_codec:
        version: ^0.2.0
        caps: []
        allow_ffi: true
grants:
    - via: [http_client, tls_transport]
      caps: [fs, random]
```

- **能力枚举**：`fs`、`http`、`process`、`child_process`、`time`、`random`、`log`、`c_ffi`。
- **执行算法**：
    1. **默认零权限**：工作区本地包保持显式边界或兼容既有配置；所有外部依赖默认 `caps: []`、`allow_ffi: false`，且上游包自己写的 `grants` 在拉取后一律忽略；
    2. **利用既有 effect 行自动核算**：编译器在 `rx/analysis/context/` 与 `.zxcir` 加载阶段已掌握每个模块和导出符号的全自动推导 effect 行；对每个外部依赖计算其可达导出闭包的实际 effect 并集，减去直接 `caps` 或沿 `via` 链条传递的 `grants`；
    3. **Fail-closed 诊断与锁文件校验**：一旦发现未授权能力（或 `allow_ffi: false` 却含 `c:` 绑定），立即阻断编译并打印精准违规链（如 `http_client -> tls_transport 使用了 std:fs，请在根 pkg.yaml 添加 grants`）及可直接粘贴的最小授权片段；`pkg.lock.json` 校验本地缓存目录文件摘要与完整性，防篡改。

#### `BT-6`：官方确定性内存测试替身套件 `std:test/*`（配合 `<Provider>`）

- **目标文件**：`packages/std/modules.json`、新建 `packages/std/src/test_doubles/`（对外模块：`std:test/fs`、`std:test/clock`、`std:test/random`、`std:test/http`、`std:test/log`）、衔接 `packages/compiler/src/rx/analysis/context/{validate_cap_provider,plan_cap_clones}.zx`。
- **实现方案（含 `PW-1..3` 已落地的 Wrapping Layers 对接）**：
    - 每个测试替身均为纯 ZX + `*.state.zx`（无任何 Zig `std.Io`/系统调用）：`std:test/fs` 用内存 `Map<string, u8[]>` 模拟文件读写、目录列举与 `stat`；`std:test/clock` 维护可控单调纳秒时钟；`std:test/random` 基于 `Xoshiro256++` 可固定种子；`std:test/http` 支持注册纯 ZX 路由回调实现零套接字回环请求。
    - 在测试 `.rx` 中通过容器式 `<Provider capability="fs" with="std:test/fs"> ... </Provider>`（或自闭合兼容写法）静态单态化替换，业务 `.zx` 完全不改源码、也不引入 `needs`。
    - 已进一步落地 Blood Wrapping Layers 的核心组合能力：支持 `capability="cap.method"` 单方法直绑、内层 `with` 调用同能力自动洋葱叠加外层 / 未调用则截断覆盖（含跨 `.rx` 子模块封口）、`args={{ ... }}` 绑定至 ZX 默认函数第二只读对象参数 `(in: Input, ctx: Context)` / `(in: Input, { ... }: Context)`，以及 `useEffect` 词法 `<Provider>` 栈继承。

#### `BT-7`：纯 ZX `Tape` 属性测试、SIMD 标量参考差分对拍与有限状态机模型检测

- **目标文件**：`packages/test/src/verify/`（纯 ZX/RX 模块）、`packages/test/tests/`。
- **三大核心组件（零编译器语法扩展）**：
    1. **`Tape` 与 ShortLex 缩减引擎**：输入为紧凑字节流带 `Tape`，提供 `drawU64`/`uintRange`/`bytes`/`ascii`/`utf8` 抽取方法；失败时通过分块删减、归零、二分与邻交换自动缩减至最小反例并编码为 `bt1_<base32>` 令牌，支持命令行 `--replay bt1_...` 原样重放。
    2. **SIMD 标量参考差分对拍（`compare`）**：对 `std:json`、`std:csv`、`std:bytes`、`std:compress`、`std:regex` 中已落地的 SIMD 热路径，在各自测试目录配对标量参考实现与 `compare` 属性对拍，用随机长度（覆盖 0/1/15/16/31/32/63/64/65 等矢量边界）自动取代有限手写用例。
    3. **有限状态机探索与变异门禁**：纯 ZX 实现 `Explore`（BFS 遍历 `Model` 状态转移、检验 `*.state.zx` 多 slice 原子提交与 `GW` 协议不变量）、`ReachTracker`（确保关键分支真正被触发而非空过）与 `breaks` 变异门禁（验证故意植入 bug 的变体必被测试抓获）。

#### `BT-8`：跨平台 `IoKind` 细粒度错误分类、原始字节路径保真与抗 HashDoS `SecureMap`

- **目标文件**：`packages/std/src/sys/{io_files,io_dirs,io_meta,io_paths,http,process}.zig`、`packages/std/src/fs_std/`、`packages/std/src/path/`、`packages/std/src/hash/`、`packages/std/src/secure_map/`、`packages/std/src/gateway/`、`packages/genz/src/analysis/map_runtime/declarations/hash/key.zx`。
- **三项具体落地**：
    1. **平台无关 `IoKind` 细粒度错误**：在 `std:sys/*` 停止把几十种底层系统错误折叠成模糊错误；按 `std:fs` / `std:http` / `std:process` 导出统一枚举 `IoKind`（`NotFound`、`PermissionDenied`、`BrokenPipe`、`WouldBlock`、`AlreadyExists`、`InvalidInput`、`TimedOut`、`IsDirectory`、`NotEmpty`、`Unexpected`），OS 差异严格封装在 `sys/*.zig` 内，应用层零平台判断。
    2. **原始字节路径保真补齐**：在已有 `statBytes` / `readdirMetadataBytes` 基础上，补齐 `std:fs` 的 `readFileBytes` / `writeFileBytes` / `renameBytes` / `unlinkBytes` 等原始 `u8[]` 路径入口（规避非 UTF-8 POSIX 路径被有损替换导致文件碰撞），并与 `std:cli` 原始字节参数链路贯通。
    3. **抗 HashDoS `std:secure_map`**：核实当前 `packages/genz/src/analysis/map_runtime/declarations/hash/key.zx` 为内建 `Map`/`Set` 生成的是无随机种子的 `std.hash.Wyhash`（快且确定性，但不防恶意碰撞）。保留内建 `Map` 高性能定位并在文档明示安全边界；新增纯 ZX `std:secure_map`（基于 `std:crypto` SipHash-1-3 与 `std:random` 随机种子，支持测试固定种子），并对 `packages/std/src/gateway/` HTTP 请求头与路由表解析做专项审计与 `max_header_bytes` 加固。

#### `BT-9`：5 级测试纯度自动分级缓存（`TestTier`）与 1-Hop 增量路由

- **目标文件**：`packages/compiler/src/rx/analysis/context/`（计算测试入口静态纯度分级）、`packages/cli/src/cli/compilation/cache/`、`packages/test/`。
- **缓存键与分级规则**：
    - 严格遵守 `The Zero Way` “缓存命中必须由完整依赖与配置身份证明”：`cache_key = hash(compiler_digest, target_triple, opt_mode, transitive_ir_digest, provider_bindings_digest)`；其中 `provider_bindings_digest` 按 `<Provider>` 嵌套层级严格保序生成，并对目标方法（含 `cap.method`）及 `args={{ ... }}` 表达式敏感，避免洋葱包装层顺序或参数变化误命中旧缓存。
    - **自动分级**：
        - `Pure`：effect 行为空、无 `<State>`、未引 `std:os` → 跨平台/跨机缓存，源码未变直接跳过；
        - `TargetPure`：仅多读取了只读 `std:os` → 按 `(target_triple)` 分桶缓存；
        - `Sandboxed`：全部外部能力均已被 `<Provider>` 替换为 `std:test/*` 纯内存替身且无原生 FFI → 同机按完整签名缓存；
        - `HostEffectful`：触及真实 `std:fs`/`std:http`/`std:process`/`c:` 或自定义外部状态 → **永不缓存**，每次必实跑。
    - **增量选测**：局部修改源码后，`zxc test` 默认仅执行受影响包内测试与 1-hop 调用方测试；提供 `--all-reaching` 与 `--no-test-cache` 全量兜底。

---

### 第三阶段：长期编译器内核与战略合流（衔接 `DX-32`/`DX-33`/`AR-1`/`AR-16`/`CB-3`/`.px`）

#### `BT-10`：`genz` 字段级读写效应摘要与分支早退释放借用（零新语法零拷贝深化）

- **前置条件**：`DX-32`（返回自别名 `.cap = 0` 降级）、`DX-33`（静态分析收敛与 128 层上限）、`AR-1`（前端所有权诊断前移）。
- **目标文件**：`packages/genz/src/analysis/uniqueness/function/summary/`、`packages/genz/src/analysis/state/borrowing/`、`packages/genz/src/analysis/loop_copy/`、`packages/genz/src/analysis/iteration/workflow/execute/`。
- **核心算法细节**：
    1. **字段级读写掩码摘要**：为每个内部/导出函数生成输入/输出槽位的 `read_fields_mask` 与 `write_fields_mask`（64 位静态位图 + 超宽结构体退化整对象位）；当外层借用 `s.a` 而子函数仅改写 `s.b`（如 `write_fields_mask & read_mask == 0`）时，保持 `s.a` 的 `*const` 零拷贝借用并放行 `s.b` 原地写入，无需用户写 `copy(s)`。
    2. **Polonius 式控制流早退释放借用**：在 `<If>`/`if` 一侧分支早退返回借用视图后，另一侧未走该分支的路径立即解除对应容器槽位的只读锁，恢复后续 `push`/`reserveExclusive` 原地更新能力。
- **验收**：实测全仓现有 `.zx`/`.rx` 中可进一步撤除的冗余 `copy(...)` 数量、生成 Zig 中 `_memcpy` 字节数下降，且所有权反例零漏报。

#### `BT-11`：签名/函数体双层增量指纹分离与预编译只读 `std.zxcir` 分发

- **前置条件**：`SH-3.2`（`semantic_cache` 自举）与 `FS-5` 协同落地。
- **目标文件**：`packages/compiler/src/zx/modules/semantic_cache/`、`packages/compiler/src/backends/zig/fingerprint/`、`packages/compiler/src/library/`、`packages/std/modules.json`、`packages/cli/build/`。
- **核心工程设计**：
    1. **保留文件路径，只分双层哈希**：严格守住 `The Zero Way` 不放弃文件路径与名义类型；将模块缓存身份拆为 `interface_digest`（`Input`/`Output`/导出类型/推断 effect 行/字段读写摘要）与 `body_digest`（函数体 IR）。当修改函数体但 `interface_digest` 不变时，上游调用方免重新做类型推导与 RX 摘要检查。
    2. **预编译 `std.zxcir` 随 `zxc` 分发**：利用 `zxc` 已有的 `.zxcir` 库机制，在发布构建期一次性将 `packages/std` 编译为只读 `std.zxcir` 与分发目录随 `zxc` 一起安装，用户工程冷构建跳过全部标准库前端解析与类型分析（支持 `--no-std-bundle` 回退源码重编）。

#### `BT-12`：纯 ZX 零 SMT 确定性边界/溢出证明核（`Infer`/`Check` + 零搜索回放核）与 `CB-3` 双后端差分门禁

- **前置条件**：`AR-16`（`bounds/` 符号索引与区间推导）、衔接 `CB-3d` 与 [形式化证明方案 PX](zx_formal_verification_plan.md)。
- **目标文件**：`packages/genz/src/analysis/bounds/`（升级现有 26 个 `.zx` 文件：`prove.zx`、`fact_upper.zx`、`invariant.zx`、`slice_order.zx`、`subtraction_bound.zx`、`unsigned.zx`、`replay_bound.zx` 等）、`packages/cli/src/cli/build/`。
- **实现细节**：
    1. **`Mode.Infer` + `Mode.Check` + 零搜索回放核 `bounds/witness.zx`**：
        - 规划阶段（`Mode.Infer`）：用受控预算的无符号区间域与差分约束表（`u - v <= c`），在循环归纳变量与前置守卫（如 `at <= len` 后接 `len - at`）下批量消除数组越界、无符号饱和/下溢与整数窄化检查，生成静态证明证书（零外部 Z3 进程延迟）；
        - 发射校验阶段（`Mode.Check`）+ 独立小内核 `bounds/witness.zx`（无搜索、无递归、零堆分配、不反向依赖推理器）：在生成 Zig 前独立重放并验证每条被消除的检查确实有合法证书支撑，**严禁设置 `--no-prove` 或 `assume` 绕过开关**；
        - 战略复用：待未来启动 `.px` 形式化验证专项时，`witness.zx` 可平滑演进为 `.px` 规划中的 V8 证书检查小内核底座。
    2. **`ZXC_BACKEND_DIFF=1` 双后端差分验收门禁（服务 `CB-3d`）**：在 `FS-5` 后推进 `CB-3` 快通道原生后端（Copy-and-Patch / TPDE）时，内置一键双后端对拍模式——对同一输入分别运行快通道与 Zig/LLVM 通道，严格比对标准输出、退出码与 trap 状态，确保快速冷编译绝不引入静默代码生成缺陷。

---

## 5. 27 项纯非 SIMD 通用基准实测、硬件根因剖析与绑定达标体系（`BT-12..21`）

为了剥离 SIMD 专项内核光环、直面**所有普通业务代码与编译器数据结构**在硬件缓存、内存布局与代码生成上的真实表现，我们沉淀了可长期复跑的 **[Blood as teacher（以 Blood 为师）Skill](../skills/blood-as-teacher/SKILL.md)**，在同机（macOS arm64）对官方 `blood v0.0.19` 与 `zxc`（`--optimize fast` / `--optimize safe`）完成 **27 项 100% 纯标量、零 SIMD 特调** 的同构对照实测。

- **测试组成**：直接从 [blood/bench/bvr](../blood/bench/bvr/) 移植 **26 项纯非 SIMD 核心工作负载**（含运行时防常量折叠 `opaque` 屏障），叠加 1 项严格对齐 [forest.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/store_v2/forest.blood) + [blobs.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/query/cache/blobs.blood) 的 `forest_lru_64x64`。全部 27 项在 `/usr/bin/time -l` 下逐项顺序孤立采集，**三方 `u64` 校验和 `0` 偏差，25 项官方 BVR 黄金校验和 100% 吻合**。

### 5.1 27 项纯非 SIMD 基准全量对照表

| 工作负载             | Blood 中位耗时 | `zray fast` 中位耗时 | `fast / Blood` | `zray safe` 中位耗时 |  Blood RSS | `zray fast` RSS | `zray safe` RSS | 一致 `u64` 校验和      |
| :------------------- | -------------: | -------------------: | -------------: | -------------------: | ---------: | --------------: | --------------: | :--------------------- |
| `vec_sum_i64`        |       0.327 ms |             0.897 ms |          2.74x |             0.897 ms |  32.48 MiB |       32.45 MiB |       32.64 MiB | `4345562413545316847`  |
| `vec_index_write`    |       0.883 ms |         **0.882 ms** |      **1.00x** |             0.882 ms |   2.00 MiB |        2.03 MiB |        2.20 MiB | `585`                  |
| `vec_push_pop`       |       1.961 ms |            19.518 ms |          9.95x |            20.126 ms | 186.48 MiB |      117.59 MiB |      117.77 MiB | `7999998000000`        |
| `vec_push`           |       1.921 ms |            17.624 ms |          9.17x |            18.595 ms | 186.48 MiB |      117.61 MiB |      117.80 MiB | `511`                  |
| `bytes_push`         |       0.910 ms |            17.965 ms |         19.75x |            18.799 ms |   6.95 MiB |       21.34 MiB |       21.50 MiB | `4000128`              |
| `str_push`           |       0.450 ms |             5.207 ms |         11.57x |             5.259 ms |   1.97 MiB |       42.61 MiB |       42.78 MiB | `203624`               |
| `u64_to_str`         |      17.172 ms |            58.377 ms |          3.40x |            67.163 ms |  32.47 MiB |       32.50 MiB |       32.67 MiB | `8048202122250759841`  |
| `vec_sort_u64`       |       0.606 ms |             4.989 ms |          8.24x |             8.389 ms |   2.09 MiB |       12.73 MiB |       12.89 MiB | `16704508262310475366` |
| `vec_sort_str`       |       1.298 ms |         **0.998 ms** |      **0.77x** |             1.117 ms |   2.03 MiB |        6.23 MiB |        6.42 MiB | `7950942634379697200`  |
| `heapsort`           |      48.318 ms |        **46.968 ms** |      **0.97x** |            48.894 ms |   9.97 MiB |       25.97 MiB |       26.14 MiB | `12501212581290341983` |
| `particles`          |      85.357 ms |        **59.671 ms** |      **0.70x** |            65.355 ms |   2.08 MiB |        2.34 MiB |        2.52 MiB | `3184925146738312960`  |
| `nbody`              |      54.881 ms |            68.690 ms |          1.25x |            69.140 ms |   1.94 MiB |        1.97 MiB |        2.14 MiB | `7590811516298630182`  |
| `hashmap`            |       2.510 ms |             2.960 ms |          1.18x |             2.940 ms |  20.03 MiB |       86.02 MiB |       86.19 MiB | `14051425449198887717` |
| `map_u64_lookup`     |       0.309 ms |             1.787 ms |          5.79x |             2.147 ms |   9.11 MiB |       16.14 MiB |       19.23 MiB | `13369913820321557215` |
| `map_insert_u64`     |      12.448 ms |           116.639 ms |          9.37x |           103.293 ms |   2.34 MiB | **1318.27 MiB** | **1385.31 MiB** | `4199424`              |
| `map_str_insert`     |       0.902 ms |             5.535 ms |          6.14x |             5.529 ms |  22.69 MiB |       58.95 MiB |       72.34 MiB | `6898234883196532076`  |
| `map_count_words`    |       5.578 ms |            54.026 ms |          9.68x |            52.696 ms |   2.08 MiB |        2.05 MiB |        2.20 MiB | `8069`                 |
| `nested_map_vec_mut` |       3.560 ms |            20.555 ms |          5.77x |            23.296 ms |   7.38 MiB |  **597.59 MiB** |  **597.81 MiB** | `11007074721065753643` |
| `ast_enum_fold`      |       2.535 ms |             3.266 ms |          1.29x |             3.171 ms |   4.25 MiB |        5.56 MiB |        5.75 MiB | `8146892985291328775`  |
| `closure_hof_chain`  |       0.663 ms |             3.777 ms |          5.70x |             4.164 ms |   5.78 MiB |       33.17 MiB |       33.34 MiB | `512388086628231246`   |
| `fails_propagate`    |       1.685 ms |             5.557 ms |          3.30x |             6.083 ms |   1.92 MiB |        1.97 MiB |        2.14 MiB | `6118373315698586992`  |
| `diff_10k`           |       1.935 ms |             2.562 ms |          1.32x |             2.764 ms |   8.30 MiB |       32.28 MiB |       32.45 MiB | `8842405553188482456`  |
| `bitset_and`         |       0.048 ms |             0.084 ms |          1.76x |             0.092 ms |   5.58 MiB |        7.94 MiB |        8.12 MiB | `2502005`              |
| `arena_alloc_20k`    |       0.295 ms |         **0.313 ms** |      **1.06x** |             0.297 ms |   2.58 MiB |        3.81 MiB |        4.00 MiB | `4157623800711223101`  |
| `str_join`           |      11.087 ms |        **11.314 ms** |      **1.02x** |            12.501 ms |   1.94 MiB |       65.58 MiB |       65.77 MiB | `1578049624353074157`  |
| `alloc_churn_mixed`  |      15.181 ms |        **12.954 ms** |      **0.85x** |            16.319 ms |   2.53 MiB |  **709.95 MiB** |  **710.12 MiB** | `9191024116632253036`  |
| `forest_lru_64x64`   |      12.876 ms |     **3,101.604 ms** |    **240.88x** |         3,979.322 ms |  17.64 MiB |       87.39 MiB |       88.83 MiB | `12251306639844429737` |

> **最新实测进展状态（`MVS-6` 隔离验收，vs 同机 `blood v0.0.19`）**：上述 §5.1 为早期初始摸底基线（历史档案）。在落地无指针 `mut` 值语义、单次探测 Map 槽位投影与单一所有者 24B ABI + 确定性 `zx.drop`（`MVS-0..6`）后，已验证关键工作负载隔离复测全面跨过达标线：`nested_map_vec_mut` **`0.40x`**（RSS **`10.34 vs 7.64 MiB`**，原 `5.77x` / `597.59 MiB`）、`alloc_churn_mixed` **`0.76x`**（RSS **`2.84 vs 2.61 MiB`**，原 `709.95 MiB`）、`map_insert_u64` **`0.79x`**（RSS **`2.22 vs 2.41 MiB`**，原 `9.37x` / `1,318.27 MiB`）、`str_push` **`1.00x`**（RSS **`2.06 vs 2.02 MiB`**，原 `11.57x` / `42.61 MiB`）、`forest_lru_64x64` **`0.67x`**（RSS **`22.38 vs 17.72 MiB`**，原 `240.88x`）、`interner_100k` **`0.81x`**（RSS **`12.59 vs 8.45 MiB`**）、`map_count_words` **`0.96x`**（RSS **`2.14 vs 2.16 MiB`**，原 `9.68x`）、`brc_10m` **单线程 `1.04x` / 并行 `0.81x`**；同时隔离实测产物体积与符号数：BVR 套件 `zray_fast` **`679,672 B`**（`1,075` 符号）vs `blood_bench_bin` **`565,948 B`**（`47` 符号，`zray_safe` `848,344 B` / `1,407` 符号），Subsystems 套件 `zray_sub_fast` **`718,560 B`**（`1,149` 符号）vs `blood_sub` **`566,438 B`**（`51` 符号，`zray_sub_safe` `889,744 B` / `1,484` 符号）；自举编译器产物 `zxc-bootstrap` 体积 **`14.29 MiB`**，三轮 `smoke_stage1` 空闲耗时 **`10.04–10.09s`**、峰值内存 **`253–254 MB`**。

### 5.2 第一性原理归因：9 类表象背后的 4 个本质根因与底层事实

直觉上我们看到 9 处不同的慢点和内存暴涨，但如果逐点打补丁（“头疼医头”）只会把编译器写成特例垃圾场。从第一性原理做归因，**27 项基准暴露出的全部差距，其实只归结为 4 个语言运行时与编译器中端的结构性本质根因**：

| 本质根因                                                         | 覆盖的表象与实测用例                                                                                                                                                                     | 必须禁止的“头疼医头”假改法                                                        | 第一性原理本质解法（对应 `BT-*`）                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| :--------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **A. 内存生命周期模型单一**：函数级单调 `Arena` 无确定性回收点   | `map_insert_u64`（`1,318 MiB`）、`alloc_churn_mixed`（`710 MiB`）、`nested_map_vec_mut`（`598 MiB`）、`str_join`（`65.6 MiB`）、`str_push`（`42.6 MiB`）                                 | 只针对模板字符串、某种单循环或某个基准手工插特化复用池                            | 建立**“逃逸分层 + 线性所有权确定性释放”**统一模型：非逃逸区域走循环 Scratch 帧、线性独占值覆写或离域时确定性 Drop 回收到分级线程本地 Slab/空闲链表、仅逃逸结果走调用方区域（收口 **`BT-17`**）                                                                                                                                                                                                                                                                                     |
| **B. 中端直译源码：缺统一布局/ABI、静态证明与通用去中间化 pass** | `closure_hof_chain`（`5.70x`）、`u64_to_str`（`3.40x`）、`fails_propagate`（`3.30x`）、`vec_sum_i64`（`2.74x`）、`bitset_and`（`1.76x`）、`ast_enum_fold`（`1.29x`）、`nbody`（`1.25x`） | 只特判 `.filter().map().reduce()` 三件套、或只对单变量 `` `${n}` `` 跳过 `concat` | 补齐三项通用中端 pass：① **统一值表示与 ABI 规划器**（保持对外 16B 零拷贝 `string` 切片 + `Map` 内部 16B `UmbraStr` 前缀内联键槽 + 48-bit niche + 紧凑联合体 + `<=16B` 寄存器 ABI + 纯函数裁剪死 `Allocator` + 封闭作用域自动 SoA，收口 **`JU-2`/`BT-14`/`BT-15`/`BT-19`**）；② **全函数区间/差分静态证明器**（自然释放 LLVM 向量化，收口 **`AR-16`+`BT-12`**）；③ **通用单消费流式去中间化 Deforestation**（一切纯生产者接单一非逃逸消费者自动融合，收口 **`BT-20`** 与模板降级） |
| **C. 独占所有权在“容器/路径边界”中断**                           | `nested_map_vec_mut`（`5.77x` / `598 MiB`）、`map_count_words`（`9.68x`）、`forest_lru` 节点改字段整行读写                                                                               | 只针对 `Map<string, u64[]>` 或某种嵌套结构加专用 API                              | 打通**路径级线性独占穿透**：只要外层容器处于线性独占，内层路径 `a[i].f` 与 `m[k]` 同样持有独占借用权——`a[i].f = v` 直写单字段、`Map` 同键读改写折叠为单次探测就地修饰，并以值语义 `upsert` 暴露统一句柄（收口 **`BT-10`+`BT-21`**）                                                                                                                                                                                                                                                |
| **D. 内建原语渐近复杂度与硬件契约失配**                          | `forest_lru_64x64`（`240.88x`）、`bytes_push`（`19.75x`）、`str_push`（`11.57x`）、`vec_push*`（`~9-10x`）、`vec_sort_u64`（`8.24x`）、`map_u64_lookup`（`5.79x`）                       | 把业务/基准源码改写成扭曲定容手写循环来避开内置容器                               | 从第一性原理校准语言内建原语（`Slice`/`Map`/`Set`/`sort`）：真 `O(1)` 删除、`& mask`、分类哈希、合并控表 `64 B` 对齐、内联容量快路径与 `2x` 扩容、整数 `O(N)` 基数排序，再在此底座上构建编译器 64×64 森林与 `O(1)` LRU（收口 **`BT-16`+`BT-13`**）                                                                                                                                                                                                                                 |

以下为生成 Zig 源码核查到的具体实证细节：

1. **`forest_lru_64x64`（`240.88x`）**：`zx.Map.delete` 对每次删除做 `O(N)` 数组左移搬移 + `O(B)` 全桶线性扫描 `slots[bi] -= 1`，把九万次 LRU 淘汰变成数十亿次遍历。
2. **`bytes_push`（`19.75x`）/ `str_push`（`11.57x`）/ `vec_push_pop`（`9.95x`）/ `vec_push`（`9.17x`）**：`zx.reserveExclusive` 与 `reserveExclusiveRaw` 硬标 `noinline`，每次写入都穿透两层不可内联调用，叠加 `1.5x` 增长倍率。
3. **`map_*` 家族（`map_insert_u64` `9.37x` & `1,318 MiB` RSS、`map_count_words` `9.68x`、`map_str_insert` `6.14x`、`map_u64_lookup` `5.79x`）**：`zx.Map` 全部用 `@rem(h, bcount)` 硬件取模替代 `& bucket_mask`；无视键类型一律跑 `Wyhash`；`entries/ctrl/slots` 三块分离分配；函数内短生命周期 `Map` 在 `ArenaAllocator` 中永久驻留导致 1024 轮累积到 `1.3 GB`。
4. **`vec_sort_u64`（`8.24x`）**：`u64[].sort()` 调用比较排序 `std.mem.sortUnstable(..., zx_compare_5)`，而 Blood 对整数切片直接跑 `O(N)` 8-bit MSD 基数排序。
5. **`closure_hof_chain`（`5.70x` / `33.17 MiB` vs `5.78 MiB`）**：`.filter().value.map().value.reduce().part` 在 `closure_hof_chain.zig` 生成三个串行循环与两次中间 `reserveExclusive` 堆分配，未能像 Blood `filter_map_fold` 单遍流水线融合执行。
6. **`nested_map_vec_mut`（`5.77x` / `597.59 MiB` vs `7.38 MiB`）与 `map_count_words`**：缺乏 `Map` 原地 upsert/modify 降级，每次更新桶都走 `m.get(k)` + `zx.copy` 整表克隆 + `m.set` 二次 `Wyhash` 与二次 `@rem` 探测，并把所有旧切片泄留在 Arena 中。
7. **`u64_to_str`（`3.40x`）**：虽已通过 `zx_iteration_arena.rewindRetainingCapacity()` 稳住 RSS（32.50 MiB 对齐 Blood 32.47 MiB），但单插值模板 `` `${x}` `` 依然调用了三切片 `std.mem.concat(allocator, u8, { "", digits, "" })` 与虚表分发拷贝。
8. **`vec_sum_i64`（`2.74x`）与 `bitset_and`（`1.76x`）**：即使循环上界已绑定 `min(n, words.len)` 且开启 `--optimize fast`，循环内仍保留显式 `if (i >= words.len) return error.IndexOutOfBounds` 早期退出分支，阻断 LLVM 自动向量化与循环展开。
9. **值包装与回收策略（`alloc_churn_mixed` `710 MiB`、`str_join` `65.6 MiB`、`fails_propagate` `3.30x`、`ast_enum_fold` `1.29x`、`diff_10k` `1.32x`）**：函数级单调 Arena 不回收环形替换淘汰的死块；缺 `24 B` SSO、`CAP_LIMIT` niche、`packed_variants`、以及 `<= 16 B` 小参数/小联合体寄存器直传 ABI（`fails_propagate` 每层按值传递 `24 B` 结构体外加未使用的 `Allocator`）。

### 5.3 第四阶段：硬件级内存布局、叶子内联、硬件密码与子系统并发/流式蓝图（`BT-13..25`）与基准绑定门禁

以下全部严格遵守 zray 8 条设计原则与第一性原理原则（解决编译器/运行时/内存模型/标准库共性机制，严禁在基准代码里写绕过技巧或为单个模式打特判补丁；零用户指针、零 `mut`/`move`/`view` 注解、零运行库/GC、零模板与 `RawCode`），**且每项均绑定具体基准文件与过线条件（通过 `python3 skills/blood-as-teacher/scripts/run_bench.py --group BT-XX --assert-target` 与 `python3 skills/blood-as-teacher/scripts/run_subsystems.py --group BT-XX --assert-target` 验证：`zray fast <= 1.06x Blood` 耗时、`RSS <= 1.50x Blood`、校验和/SHA-256 100% 一致）**：

#### `BT-13`：编译器/查询层 64×64 稀疏基数森林与数组索引 `O(1)` 双向链表有界字节 LRU

- **借鉴来源**：Blood [forest.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/store_v2/forest.blood) + [blobs.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/query/cache/blobs.blood)。
- **目标文件**：`packages/compiler/src/zx/modules/semantic_cache/`、`packages/cli/src/cli/compilation/cache/`、`packages/compiler/src/library/`。
- **落地设计**：
    1. 用 **两级 64×64（4,096 桶）内容哈希稀疏基数目录**（`u64` 位图标记在场叶节点 + 偏移/长度切片引用连续不可变字节块）组织增量语义缓存与跨包 `std.zxcir` 工件，实现按需缺页切片零拷贝读取（不借助 SQLite）；
    2. 热查询缓存引入 **数组索引式 `O(1)` 双向链表 LRU（默认 256 MiB 字节上限 + `free` 槽位回收）**，配合 `BT-16` 修复为真 `O(1)` 的内建 `Map.delete`，确保全链路查找/淘汰严格 `O(1)` 且字节配额可控。
- **绑定验证**：`--group BT-13 --assert-target`（覆盖 `rows/{build_forest,forest_lru}.zx`）。

#### `BT-14`（已由 [zx_typed_json_stack_concat_umbra_plan.md](zx_typed_json_stack_concat_umbra_plan.md) `JU-1..4` 合流落地）：保持对外 `string` 16B 零拷贝切片 + 不外逃短拼接 `[128]u8` 栈缓冲与 `digits2` 查表 + `Map`/`Set` 内部 16B `UmbraStr` 键槽位 + 强类型零拷贝 `std:json`

- **架构演进与落地状态**：经第一性原理对比，全局改为 24B SSO 会使含字符串的结构体膨胀 50%、每次读取字符串指针/长度均多出 tag 分支且 `> 23B`（UUID/SHA/URL/长事件名）仍退化为堆分配；用户已正式定案**保持对外 `string` 16B `{ ptr, len }` 零拷贝切片 ABI 不变**，由已完成落地的 `JU-1..4` 四项协同闭环超越 24B SSO：（1）`std:json` 编译期单遍强类型零拷贝 `json.decode` / `json.tryDecode` / `json.encode` / `json.encodePretty`（小端整字异或前缀直匹 + `switch (len)` 长度跳表分桶，无转义长短字符串零拷贝切片且未知大载荷零分配跳过）；（2）对所有模板与 `+` 字符串拼接统一做**空字面段裁剪、单段直通、200B `digits2` 查表十进制整数格式化与不外逃 `[128]u8` 栈上小缓冲快路径**；（3）在 `map_runtime` 内部为 `Map<string, V>` / `Set<string>` 字符串键采用等宽 **16B `UmbraStr`**（`len: u32` + `4B 前缀` + `8B 内联尾字节或指针`，`<= 12B` 全内联零指针追逐且 `<State>` 晋升零字符串拷贝，`> 12B` 单条 64 位寄存器比较淘汰 >99% 哈希冲突）；（4）`zxc lint` 启用 `prefer-typed-json-decode` 提示规则，CLI 静态结构 JSON 编解码与官网四语种文档及防漂移测试同步收口。
- **目标文件**：`packages/genz/src/analysis/{templates,operators,map_runtime,json_codec}/`、`packages/std/src/json/`、`packages/compiler/src/zx/analysis/`、`packages/lint/src/semantic/pitfalls/source/`、`packages/cli/src/`。
- **绑定验证**：`--group BT-14 --assert-target`（覆盖 `rows/{u64_to_str,str_push,str_join,vec_sort_str,map_str_insert,nested_map_vec_mut}.zx`）。

#### `BT-15`：`CAP_LIMIT`（`1 << 48`）切片容量 Niche 压缩与 Tagged Union 紧凑布局 / 统一 ABI 规划

- **借鉴来源**：Blood [layout.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/codegen/layout.blood) `CAP_LIMIT`、`EnumLayout.packed_variants` 与 `AbiMemo.struct_small/enum_small`。
- **目标文件**：`packages/genz/src/analysis/types/{layout,definitions/fields}.zx`、`packages/genz/src/analysis/slice_runtime/`、`packages/genz/src/analysis/functions/`。
- **落地设计（统一 ABI 与布局规划 pass）**：
    1. 将运行期非系统级大切片容量上限界定在 48 位（压缩 `{ ptr, len: u48, cap/flags }` 并对 `T?` 复用指针/高位/布尔空闲位域），消减 `T[]?`、`string?`、`Node?` 等可空容器的额外字对齐膨胀；
    2. 为 `enum` / 标签联合补齐最小承载位宽选择与变体标签+无额外对齐冗余的紧凑打包，并建立统一的**调用 ABI 规划 pass**：`<= 16 B` 小值优先按寄存器直接传递/返回、字段按自然对齐重排缩减填充，并按全局可达效果自动裁剪纯计算函数链条上未使用的 `allocator` 胖指针。
- **绑定验证**：`--group BT-15 --assert-target`（覆盖 `rows/{ast_enum_fold,eval_ast,fails_step,fails_propagate,diff_10k}.zx`）。

#### `BT-16`：修除 `genz` 容器/哈希表/排序隐形退化，引入 64B 缓存行对齐与真 `O(1)` 删除

- **借鉴来源**：Blood [layout.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/codegen/layout.blood) `BUF_DATA_ALIGN = 64`、`O(1)` `Map.remove`、`std/slice.blood` MSD 基数排序与快速探测。
- **目标文件**：`packages/genz/src/analysis/map_runtime/`、`packages/genz/src/analysis/slice_runtime/`、`packages/genz/src/analysis/growth/`、`packages/genz/src/analysis/object_update/`。
- **落地设计（直接解决 `240x` / `19.75x` / `9.37x` / `8.24x` 头号瓶颈）**：
    1. **真 `O(1)` `Map.delete`**：改为末尾条目 swap-remove + 单桶修正 + 可控 tombstone 删除，消灭 `O(N + B)` 退化；
    2. **2 的幂 `& mask` 与分类哈希**：桶定位改用 `h & bucket_mask`；整数/枚举键直走单次混合哈希；合并 `ctrl + slots` 并与容器 data buffer 一并做 `64 B` 缓存行对齐；加 `<= 16` 小表线性快路径；
    3. **取消 `reserveExclusive` 硬 `noinline` 诅咒 + 整数 MSD 基数排序**：拆为内联 `if (len < cap)` 快路径 + `2x` 冷扩容 + 单字段直写；对 `u32`/`u64` 等定宽纯标量切片的无参 `.sort()` 自动降级为 8-bit MSD 基数排序。
- **绑定验证**：`--group BT-16 --assert-target`（覆盖 `vec_push_pop`、`vec_push`、`bytes_push`、`str_push`、`vec_sort_u64`、`forest_lru_64x64`、`map_u64_lookup`、`map_insert_u64`、`map_str_insert`、`map_count_words`、`nested_map_vec_mut` 共 11 项）。

#### `BT-17`：统一逃逸分层与线性所有权确定性 Drop 内存模型（降 `1.3 GB` / `710 MiB` 峰值 RSS）

- **借鉴来源**：Blood 线性/区域所有权确定性析构与分级线程本地 allocator 思路，结合 zray 无 GC / 无隐藏运行库红线。
- **目标文件**：`packages/core/src/memory/arena.zig`、`packages/genz/src/analysis/arena_runtime/`、`packages/genz/src/analysis/state/borrowing/`。
- **落地设计（根本解决 Arena 单调膨胀，禁止对单类对象做局部修补）**：在编译器建立通用的**三层内存生命周期统一划分**——（1）**不逃出当前作用域/单次循环迭代的任意局部与中间值**（含短寿命 `Map`、临时切片、拼接串等所有对象类型）统一划归随作用域/循环迭代确定性 rewind 的次级 Scratch 帧；（2）**跨越循环步但仅由单一线性所有权持有的容器与对象**（如环形槽位 `ring[idx] = next` 或 `s.buf = []` 覆写），在覆写或离域位置由编译器自动发射确定性 Drop，直接把旧块交还**分级线程本地小块复用器**（`32 B`/`64 B` 走线程本地 `16 KiB` slab，`<= 4 KiB` 走每线程空闲链表，分配/释放内联成数条指令）；（3）真正逃出函数边界的返回值才走调用方主 Arena，使所有工作集的峰值 RSS 自然贴近真实活跃内存。
- **绑定验证**：`--group BT-17 --assert-target`（覆盖 `alloc_churn_mixed`、`str_join`、`str_push`、`bytes_push`、`map_insert_u64`、`u64_to_str`、`diff_10k`、`nested_map_vec_mut` 共 8 项）。

#### `BT-18`：固化 `blood/bench/` 全量可比基准回归基线（41 项 `BVR`+森林 + 5 组独立子系统套件）

- **目标文件**：[skills/blood-as-teacher/](../skills/blood-as-teacher/SKILL.md)（`blood_bench/` + `zray_bench/` + `subsystems/` + `scripts/run_bench.py` + `scripts/run_subsystems.py`）。
- **落地设计**：已完成对 `/Users/xwd/Documents/MatrixAges/blood/bench/` 全目录盘点与验证——**40 项官方 `BVR` 工作负载 + `forest_lru_64x64`** 与 **5 组独立子系统套件**（`tasks_par`、`compress_gzip`、`wasm_kernels`、`zoekt_trigram`、`brc_10m`）全部固化为长期可复用回归门（依赖 C FFI/UI/绿色协程/zstd/external stubs 等不可直测目录已在 `SKILL.md` 中列明排除），每次 `BT-*`/`ZC`/`AR` 优化后须跑通对应校验和、SHA-256 与性能/RSS 门槛。
- **绑定验证**：`python3 skills/blood-as-teacher/scripts/run_bench.py --assert-target` 与 `python3 skills/blood-as-teacher/scripts/run_subsystems.py --assert-target`。

#### `BT-19`：编译器自动列式 SoA 布局与业务可复用扁平索引池 / 有界 LRU

- **借鉴来源**：Blood 数组索引池（`nodes[] + free` 栈）、[blobs.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/query/cache/blobs.blood) 双向链表 LRU 及 `@derive(std.SoA)` 拆列布局思想。
- **目标文件**：`packages/genz/src/analysis/types/`、`packages/genz/src/analysis/collections/`、`packages/genz/src/analysis/iteration/`、`packages/std/`。
- **落地设计（零 `@derive` 宏、零指针、衔接 `M4-轻`）**：对封闭作用域内非逃逸结构体数组自动做 SoA 多列拆列（按列 64B 对齐）；并在标准库/内建容器中提供可复用的整数索引对象池与按字节上限淘汰的 `O(1)` 双向链表 LRU。
- **绑定验证**：`--group BT-19 --assert-target`（覆盖 `particles`、`nbody`、`arena_alloc_20k`、`forest_lru_64x64`、`ast_enum_fold`）。

#### `BT-20`：通用单消费流式去中间化（Deforestation）与管道融合降级

- **实测依据**：`closure_hof_chain` 在生成代码中连续产生 3 个循环和 2 次中间 `reserveExclusive` 堆分配（`3.777 ms / 33.17 MiB` vs Blood `0.663 ms / 5.78 MiB`，`5.70x`）。
- **目标文件**：`packages/genz/src/analysis/collections/`（高阶方法降级）与 `packages/genz/src/analysis/iteration/`。
- **落地设计（通用流式融合，而非特判 `filter+map+reduce` 三件套）**：抽象出统一的**序列生产者—消费者代数**（凡任意多段 `.filter`/`.map`/`.slice`/`.concat` 构成的 DAG 只被单一末端消费者 `.reduce`/`.every`/`.some`/`.find`/`.length`/`loop` 消费且中间集合不逃逸时，全部通过同一变换消去中间集合分配，降级成单一流水线状态机），彻底消除非必要中间数组与多遍 L3 缓存扫描。
- **绑定验证**：`--group BT-20 --assert-target`（覆盖 `rows/closure_hof_chain.zx`）。

#### `BT-21`：路径级线性独占穿透：`Map` / 嵌套容器就地修改与单次探测 `upsert`

- **实测依据**：`nested_map_vec_mut`（`5.77x` & `597.59 MiB` vs `7.38 MiB`）与 `map_count_words`（`9.68x`）揭示独占所有权在穿过 `Map` 边界后中断，导致每次更新都退化成 `m.get(k)` + `zx.copy` + `m.set(k, updated)` 二次哈希和整桶泄漏。
- **目标文件**：`packages/genz/src/analysis/map_runtime/`、`packages/genz/src/analysis/state/`、`packages/compiler/src/zx/analysis/`。
- **落地设计（与 `BT-10` 字段穿透一体打通，不为嵌套容器堆特化 API）**：在零 `mut`/`view` 语法前提下，把线性独占从“变量根级别”统一下推到**路径与槽位级别**——（1）在 `genz` 对独占 `Map`/`Array` 上的“同键/同下标读取→消费式修改→原地回写”模式直接颁发一次性槽位独占写入权（免 `zx.copy` 且只做单次桶探测，统一服务 `m[k].push`、`m[k] += 1`、`a[i].f = v`）；（2）同步在语言层面补充纯值式 `m.upsert(k, init, v => ...)` 语义原语作为统一底层入口。
- **绑定验证**：`run_bench.py --group BT-21 --assert-target`（`rows/{nested_map_vec_mut,map_count_words,interner_100k}.zx`）与 `run_subsystems.py --group BT-21 --assert-target`（`subsystems/zray_sub/rows/brc_10m.zx`）。

#### `BT-22`：纯叶子函数自动内联与循环不变 SIMD 查表常量提升

- **实测依据**：`utf8_validate_16mb`（`1.590 vs 1.047 ms` = `1.52x`）、`hex_decode`（`0.701 vs 0.255 ms` = `2.75x`）、`str_to_u64`（`1.670 vs 0.754 ms` = `2.22x`）与 `gzip_dec_text`（`inflateBlockFast` `3.29x`）显示 `genz` 对纯计算/SIMD/解码叶子函数未发射 `inline` 且经 `*const` 传帧，导致循环每 64 B 反复重建 `Vec<u8, 16>` 查表常量并阻碍 LLVM SROA。
- **目标文件**：`packages/genz/src/analysis/functions/`、`packages/genz/src/analysis/inlining/`。
- **落地设计**：在通用内联与 ABI 规划中识别无逃逸纯计算/SIMD 叶子函数（消除死 `Allocator` 并自动标 `inline`），把循环不变查表常量天然提升至寄存器。
- **绑定验证**：`run_bench.py --group BT-22 --assert-target` 与 `run_subsystems.py --group BT-22 --assert-target`。

#### `BT-23`：硬件密码与多块 SIMD 原语接入 `genz` / `std:simd`

- **实测依据**：`sha256_16mb`（`29.404 vs 4.802 ms` = `6.12x`）与 `blake3_16mb`（`7.321 vs 4.206 ms` = `1.74x`）显示 `std:crypto.sha256` 仍走软件 64 轮标量循环，`std:crypto/blake3` 缺 4-chunk 并行 SIMD 压缩。
- **目标文件**：`packages/std/src/{crypto/hash,crypto_blake3,simd}/`、`packages/genz/`。
- **落地设计**：纯静态按编译目标提供 ARMv8 `FEAT_SHA256` / x86 `SHA-NI` 硬件压缩原语（自动回退纯 ZX 标量）与 4-chunk 并行 NEON/AVX2 BLAKE3 原语，零动态分发、零运行库。
- **绑定验证**：`run_bench.py --group BT-23 --assert-target`。

#### `BT-24`：`parallelMap` 持久工作窃取池、每线程并发回收、`[][]T` 循环复用与唯一命名修复

- **实测依据**：`tasks_par_packed`（`1.251 vs 1.045 ms`，`34.50 vs 15.11 MiB` = `2.28x` RSS）、`brc_10m_par`（`65.8 vs 14.0 ms` = `4.70x`）、同模块多/嵌套 `.parallelMap` 发射重名 `fn __zx_pm_work_1`，以及 `brc_10m.zig:60-89` 对 `[][]T` 循环每步重建外层 `Slice` 描述符。
- **目标文件**：`packages/genz/src/analysis/{parallel_map_runtime,parallel_map,collections}/`。
- **落地设计**：（1）懒初始化进程级持久工作窃取线程池（caller 同步参与），消除逐次拉起/销毁线程开销与嵌套线程爆炸；（2）每个工作线程持有独立无锁 Slab/Arena，消除单把自旋锁 `SyncedAllocator` 争用与跨轮内存滞留，结果按线性所有权归并；（3）修复 `[][]T` 循环视图复用与模块级唯一 `__zx_pm_work_<id>` 计数。
- **绑定验证**：`run_subsystems.py --group BT-24 --assert-target`。

#### `BT-25`：只读零拷贝文件映射、ASCII 边界零校验 `string.slice` 与标准库流式零物化快路径

- **实测依据**：`brc_10m_single`（`374.3 vs 39.2 ms` = `9.55x`，热循环 **2,000 万次** `InvalidUtf8Boundary` 检查 + `138 MB` `readText` 堆拷贝）、`csv_parse_18k`（`2.86x` / `3.60x` RSS，仅两阶段 DOM 分配 ~6 MB 无法无拷贝折叠原始 span）、`json_ndjson_64k`（`2.31x`，逐行 Stage-1 Arena 分配）、`gzip_dec_text`（`3.29x` / `2.18x` RSS，忽略 RFC 1952 `ISIZE` 与 `dist < 16` 逐字节拷贝）。
- **目标文件**：`packages/std/src/{fs_std,csv,json/ondemand,compress}/`、`packages/genz/src/analysis/{collections/slice,bounds}/`。
- **落地设计**：（1）`std:fs` 补齐只读零拷贝 `mmap` 视图（Blood `std.ReadMap` 同级能力），并在编译器对已由 ASCII 分隔符（`';'`/`'\n'`/`'"'`）相等性证明的 `string.slice` 下标自动免除 `InvalidUtf8Boundary` 分支；（2）`std:csv` 补齐单遍零分配流式 `forEachField`/`forEachRow`（支持保留原始 span），`std:json/ondemand` 支持无每行重分配的单遍游标/复用草稿，`std:compress/inflate` 读取 `ISIZE` 并用多字节重叠复制替换短距逐字节循环。
- **绑定验证**：`run_subsystems.py --group BT-25 --assert-target`。

（注：`BT-1..11` 主要强化工具链 Lint、自观测 CLI、包安全、测试架构与编译前端增量指纹，由各自单元测试、E2E 快照及冷构建回归负责（其中 `BT-10` 同步绑定 `zoekt_q8`）；`BT-12` 到 `BT-25` 全部绑定到 [skills/blood-as-teacher/SKILL.md](../skills/blood-as-teacher/SKILL.md) 中 `run_bench.py` 与 `run_subsystems.py` 的可独立复跑硬基准与通过标准。）

---

## 6. 第五阶段：双层编译器后端与极速构建链路深度借鉴（`BT-26..29`，协同 `CB-3a..g`）

> **架构单点事实源**：与终局 `< 10s` 冷构建直接耦合的后端分步实施细节统一汇总在 [冷构建 < 10s、`packages/simd` 与双层原生后端执行方案](zx_cold_build_10s_simd_backend_plan.md)（§2.4、§5.2.3、§5.3）；本节给出从 Blood 后端源码（非测试共 **301 文件 / 173,167 行**）提炼出的 **6 项核心借鉴机制**、zray 结构性减负边界与 `BT-26..29` 验收契约。

### 6.1 Blood 后端实测源码规模与 zray 的取舍边界

| Blood 后端目录                                     | 非测试文件 / 行数 | 核心职责                                                                                          | zray 吸收与裁剪决策                                                                                                                                              |
| :------------------------------------------------- | ----------------: | :------------------------------------------------------------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `compiler/codegen/`                                |   `17f / 10,655L` | 跨后端唯一 `TypeLayout`（SSO / 48-bit niche / 紧凑枚举）与 `FnAbi` 决策                           | **全量吸收思想（→ `BT-26`）**：建立前中端唯一只读 `LayoutAbiTable`，双后端严禁各算各的偏移。                                                                     |
| `compiler/asm/`                                    |   `23f / 12,300L` | 单趟 `BIR -> ARM64 / x86-64` 机器码编码、Mach-O 64 与 ELF 64 `.o` 写出                            | **吸收精髓并大幅减负（→ `CB-3b/c`）**：zray 全局无环、无递归、无闭包跳板 `NativeThunk`、无后端 `defer` 栈展开，所有权已在前中端消解，实现体量可压缩至 ~1/3–1/2。 |
| `compiler/dev*`（`dev` + `dev_arm64` + `dev_x64`） |   `38f / 12,093L` | 预留槽位 `MH_EXECUTE` / `ELF64` 可执行映像直出、函数级原地热补丁与 137L 零页缓存苹果自签名        | **吸收槽位热补丁与页签名（→ `BT-29` / `CB-3d`）**：跳过外部 `ld` 把 `--dev`/`--watch` 单函数重编压入 `< 20 ms`；剥离运行时 VM 耦合。                             |
| `compiler/emit/`                                   |  `104f / 56,677L` | 分片规划、`std_archive`（`1,322L`）预编静态库、`libllvm.blood`（`~900L`）进程内按需加载与冷热分档 | **精准吸收三大核心件（→ `BT-27` / `BT-28` / `BT-29`）**：预编 `libzxc_std.a` 反向裁剪、`Const/Cold/Hot` 三档分片优化、以及 `CB-3f` 可选进程内 `libLLVM 18+`。    |
| `compiler/llvm/` + `compiler/link/`                |  `119f / 71,442L` | 20 平台全量 LLVM IR 发射、C-ABI 细节、Wasm 页运行时、Sanitizer 与链接准备                         | **自举前坚决不重复造轮子**：现阶段继续借力 `genz -> Zig -> LLVM` 兜底全平台，仅在 `FS-5` + `CB-3a..e` 稳定后按结构化 IR 演进 `CB-3f` `libLLVM` 通道。            |

### 6.2 `BT-26..29` 分项执行规格与量化验收标准

#### `BT-26`：双后端共享唯一 `LayoutAbiTable`（`TypeLayout` + `FnAbi` 单一事实源）

- **借鉴来源**：Blood [layout.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/codegen/layout.blood) + [abi.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/codegen/abi.blood) + [compiler/llvm/AGENTS.md](file:///Users/xwd/Documents/MatrixAges/blood/compiler/llvm/AGENTS.md) 第一条铁律（“Layout is decided once in `codegen/layout.blood`”）。
- **前置条件**：`MVS-5`（单一所有者 24B 容器统一布局）与 `BT-15`；**先于 `CB-3` 落地**。
- **目标文件**：`packages/core/src/type_table/`、`packages/genz/src/analysis/types/layout/`、`packages/genz/src/analysis/functions/`。
- **落地设计**：一次性计算并冻结每个具体类型的字节尺寸、自然对齐、字段重排偏移、16B 零拷贝 `string` 切片 / `Map` 16B `UmbraStr` 键槽 / 48-bit Slice niche 位掩码、紧凑联合 `tag_width`/`payload_offset`，以及每个函数的参数/返回值传递形态（`DirectReg` `<= 16 B` / `ConstPtrBorrow` / `MutPtrInPlace` / `SretOutPtr`）与纯计算死 `Allocator` 裁剪位；在测试/调试态自动发射 Zig `comptime` `@sizeOf`/`@alignOf`/`@offsetOf` 静态断言锁死物理一致性，供现有 `genz` 与未来 `CB-3` 原生/`libLLVM` 后端只读共享。

#### `BT-27`：预编译只读标准库静态归档 `libzxc_std-<target>-<digest>.a` 与反向 BFS 调用图裁剪

- **借鉴来源**：Blood [std_archive.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/std_archive.blood)（`1,322L`）。
- **前置条件**：`BT-11` `[x]`（前端 `std.zxcir`）、`MVS-5` 与 `BT-26`；**先于 `CB-3` 落地，并在 `CB-3c` 直接复用**。
- **目标文件**：`packages/compiler/src/backends/zig/library/`、`packages/compiler/src/library/`、`packages/cli/src/cli/build/`、`packages/cli/build/`。
- **落地设计**：补齐 `BT-11` 尚未覆盖的**后端机器码预编译闭环**——随 `zxc` 按目标平台生成并封存只读 `libzxc_std-<target>-<digest>.a` 与自认证依赖索引 `index.zxcpack`（含每个归档 `.o` 分桶的导出符号与跨桶传递依赖 `deps[]`）；用户执行 `zxc build` 时经 `O_NOFOLLOW` 固定目录链与流式 `SimdBlake3` 校验归档完整性，按用户可达调用图反向裁剪所有已被归档覆盖的 `std:*` 单元（零 `.zig` 生成、零标准库 `.o` 重编），直接将用户业务 `.o` 与 `libzxc_std.a` 交系统链接器（提供 `--no-std-archive` 回退开关）。
- **量化验收**：暖工具链下 2 文件样例 `calc.zx --no-cache` 端到端全冷构建从 `~4.0s` 压降至 **`< 0.5s`**，且与 `--no-std-archive` 全量源码重编产物运行行为 100% 一致。

#### `BT-28`：编译分片 `Const / Cold / Hot` 三档优化分层与冷桶物理隔离

- **借鉴来源**：Blood [libllvm.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/libllvm.blood)（`LIBLLVM_RECIPE` v22、`LIBLLVM_LEVEL_COLD`、`COLD_PREFIXES` 与 `emit_ir_all_cold`）。
- **前置条件**：`CB-1a` `[x]`（自适应分区）；**可独立于 `CB-3` 在现有 `Zig/LLVM` 分区构建中先行落地，并在 `CB-3f` 复用同一分层表**。
- **目标文件**：`packages/genz/src/analysis/partition/`、`packages/compiler/src/backends/zig/output/`、`packages/cli/src/cli/build/`。
- **落地设计**：严格依据结构化 IR 事实（是否存在循环回边、`Vec<T, N>` SIMD 指令、热调用锥 vs 纯静态常量表 `*.const.zx`、单次启动入口、`std:cli` 参数/帮助渲染、错误诊断格式化分支，严禁回扫生成源码文本）将编译单元分入 **3 类物理隔离分片池**：`ConstShard` 走 `-O0` 零优化开销；`ColdShard` 独立成桶走轻量优化（禁自动循环展开与 SLP，仅做基础内联 + SROA + CSE + DCE，穿透私有冷辅助标识防“单函数污染整桶”）；`HotShard` 保持完整 `-OReleaseFast`/`-OReleaseSmall` 向量化与循环优化。
- **量化验收**：自举与大型工程发布态后端编译总 CPU 耗时下降 **`>= 25%`**，且 `Blood as teacher` 41+5 基准套件运行耗时零回退（波动 `<= +1%`）。

#### `BT-29`：`CB-3` 终局后端三项 Blood 内核机制（槽位增量热补丁 + 页哈希苹果自签名、`NativeGap` + 三路差分 Oracle、可选进程内结构化 `libLLVM 18+`）

- **借鉴来源**：Blood [incremental.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/dev_arm64/incremental.blood)、[codesig.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/dev_arm64/codesig.blood)（`137L`）、[macho.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/dev_arm64/macho.blood)、[native.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/asm/native.blood)、[libllvm.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/libllvm.blood)（`~900L`）。
- **前置条件**：**全栈完全自举 `FS-5` `[x]` + `BT-26..28` `[x]`**，随 `CB-3d`、`CB-3e`、`CB-3f` 一体推进（全纯 RX/ZX + `FS-2` 原语实现，详见 [zx_cold_build_10s_simd_backend_plan.md §5.3](zx_cold_build_10s_simd_backend_plan.md#53-阶段三cb-3ag--双层原生后端槽位增量热补丁与可选进程内-libllvm严格排在-fs-5-之后)）：
    1. **开发态预留槽位二进制热补丁 + 零页缓存苹果自签名（`CB-3d`）**：直出带固定间接跳板表与 `.text` 尾部预留空间的 `MH_EXECUTE` / `ELF64`；macOS arm64 内置纯 ZX 4 KiB 页 SHA-256 Ad-hoc 签名器（未写预留全零页直填 `ZERO_PAGE_SHA256` 常量免哈希，脏页 `>= 64` 页并行哈希），单函数编辑仅重编变更函数、原地覆写槽位并重签脏页后原子替换，免调 `ld`，单函数热重编 **`< 20 ms`**。
    2. **结构化 `NativeGap` 显式回退 + 三路无缓存差分 Oracle（`CB-3e`）**：冷门未覆盖指令返回强类型 `NativeGap`（开发态平滑回退 LLVM，CI `ZXC_BACKEND_STRICT=1` 严禁退化）；`ZXC_BACKEND_DIFF=1` 在无裁决缓存下对 `LLVM 参考通道 / Fast Native 全冷直出 / Fast Native 函数编辑增量补丁` 三路独立编跑并逐字节校验 `stdout`/`stderr`/退出码/trap 信号。
    3. **可选进程内按需动态加载 `libLLVM 18+`（`CB-3f`，后置于 `CB-3a..e` 稳定之后）**：严守 **`P3`（用户编译产物 100% 静态链接零运行库，`zxc` 本体零静态 LLVM 依赖，仅编译器宿主编译期按需 `dlopen` `libLLVM`，缺失时平滑回退 `Zig -> LLVM`）** 与 **`P5`（由 `core` IR 构造强类型结构化 LLVM IR 节点 + 统一 `llvm_printer` 输出内存缓冲，严禁字符串拼接模板或回扫生成文本）**；每 worker 线程在 `1 GiB` 预算内持有独立 `LLVMContext` 与 7 档 `LLVMTargetMachine`（含 `BT-28` `LEVEL_COLD`），内存直吐 `.o` 字节流（零 `.zig`/`.ll` 落盘、零子进程）。

---

## 7. 第六阶段：内置 `Map<K, V>` / `Set<T>` 默认列式拆列与零仪式 `.values` / `.keys` 快乐路径（`BT-30`，协同 `CM-1..4`）

> **架构单点事实源**：完整物理布局、三档 `UmbraStr` 键视图安全降级、借用别名保护与四阶段并发轨道详见 [内置 `Map<K, V>` / `Set<T>` 默认列式存储、零拷贝 `.values` / `.keys` 视图与全表扫描融合方案（`CM-1..4`）](zx_columnar_map_views_plan.md)。

#### `BT-30`：单块 64B 对齐列式 `Map`/`Set` + ZX/RX `.values`/`.keys` 零拷贝切片视图 + `.filter(pred).value.length` 零分配无分支 SIMD 计数（`CM-1..4` 已落地）

- **借鉴来源与超越点**：借鉴 Blood [std/map.blood](file:///Users/xwd/Documents/MatrixAges/blood/std/map.blood) 将紧凑键值表拆为平行连续列（`keys` + `values` + 按需 `hashes: u32` / `val_caps: usize`）的设计，使全表扫描 `values` 时缓存有效载荷从行式 `Entry`（24B/40B）的 `33%` 提升至 **`100%`**（32,508 用户时间戳仅 `254 KiB` 连续 `u64` 稳驻 L2 并直通满宽 SIMD）；同时剥离 Blood 要求用户手写 `move` 与区分 `.values()` / `.values_view()` 的表面摩擦——依托 zray `T[]` 默认 16B 只读借用切片、三档 `UmbraStr` `.keys`/`.values` 安全降级、活跃视图 `mut` `E3` 重叠借用保护与 ZX+RX 单消费 `.filter(pred).value.{length,is_empty,is_not_empty}` 零分配无分支 `@intFromBool` 计数融合（衔接 `BT-20`），让 `last_seen.values.filter(at => at >= now - 300).value.length` 最简一行写法直接生成零分配列式 SIMD 机器码。
- **落地模块**：`packages/genz/src/analysis/{map_runtime,growth/declarations,store/epoch,json_codec/codec,collections,expressions,uniqueness}/`、`packages/compiler/src/{zx/analysis,zx/ir,rx/analysis/inference/fields}/`、`skills/blood-as-teacher/`。
- **绑定验证与空载隔离实测（`[x] BT-30` 已全量过线，`failures=0 checksum_mismatches=0 golden_mismatches=0`）**：`python3 skills/blood-as-teacher/scripts/run_bench.py --zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --group BT-30 --assert-target`

| 工作负载                 | Blood 中位耗时 | `zray fast` 中位耗时 | `fast / Blood` | `zray safe` 中位耗时 | Blood RSS | `zray fast` RSS | 一致 `u64` 校验和      |
| :----------------------- | -------------: | -------------------: | -------------: | -------------------: | --------: | --------------: | :--------------------- |
| `gh_archive_online_scan` |       8.699 ms |         **5.608 ms** |      **0.64x** |             5.711 ms |  9.86 MiB |    **8.41 MiB** | `7598850805868259483`  |
| `map_u64_lookup`         |       0.302 ms |         **0.212 ms** |      **0.70x** |             0.228 ms |  9.22 MiB |        9.58 MiB | `13369913820321557215` |
| `map_insert_u64`         |      12.182 ms |         **9.795 ms** |      **0.80x** |            12.475 ms |  2.45 MiB |    **2.22 MiB** | `4199424`              |
| `map_str_insert`         |       0.943 ms |         **0.566 ms** |      **0.60x** |             0.464 ms | 22.83 MiB |   **11.22 MiB** | `6898234883196532076`  |
| `map_count_words`        |       6.605 ms |         **4.885 ms** |      **0.74x** |             5.134 ms |  2.22 MiB |    **2.11 MiB** | `8069`                 |
| `nested_map_vec_mut`     |       3.613 ms |         **2.940 ms** |      **0.81x** |             3.576 ms |  7.47 MiB |    **6.38 MiB** | `11007074721065753643` |
| `interner_100k`          |       0.455 ms |         **0.318 ms** |      **0.70x** |             0.309 ms |  8.50 MiB |       10.09 MiB | `335537939388404528`   |
| `forest_lru_64x64`       |      12.467 ms |         **8.229 ms** |      **0.66x** |             8.635 ms | 17.73 MiB |       18.14 MiB | `12251306639844429737` |
