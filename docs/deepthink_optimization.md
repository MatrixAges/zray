# zray 自举架构深度复盘、性能优化方案与原语演进蓝图

> 基线状态：Wave 141 收口态（对照 Wave 137 里程碑实测数据）  
> 核心前提：严格恪守 zray 语言设计宪法——**零运行时（Zero Runtime）、静态原生编译、纯 `const` 不可变值语义、一文件一函数、全局严格无环（零递归）、无用户自定义泛型、固定 20 个 RX 标签、`std:*` 零不透明句柄**。一切架构收敛与特性增强均在此边界内完成。

---

## 核心诊断摘要：在严守语言宪法的前提下，当前症结在哪里？

`zray` 通过极简、受限的语法表面积（RX 静态无环编排 + ZX 单文件纯值函数 + `<Store>` 显式共享内存）换取了极高的静态可验证性与 AI 可组合性。当前自举推进中暴露出的代码膨胀与性能压力，并非源于上述设计宪法本身，而是源于以下三处**工程落地偏差**：

1. **用 `<Store>` 事务钩子伪造宿主系统调用**：为规避 `.d.zx` 与 `mutable_opaque` 门禁，代码库未能坚持“纯值计划计算 + 显式帧栈 `<Loop>` + 标准 `std:*` 受控 I/O”的正统路径，而在 Zig 侧演化出 75+ 处自定义 `pub fn commit(pending)` 操作码分派循环，使非 CLI `.store.rx` 膨胀至 102 个。
2. **Zig↔ZX 跨边界粒度过碎与 76 列超宽扁平 SoA**：`entries.zig` 将 537 个细碎内部函数直接暴露给 Zig 宿主逐次封送调用（甚至在单次表达式降级与多线程抢任务循环内跨 ABI 调用），叠加 `Expressions` 拆成 76 个平行切片导致的随机访问 Cache/TLB 抖动与 `1.65 GiB` 冷生成内存峰值。
3. **后端优化器尚未完全吃掉“纯值 + 一文件一函数”的抽象成本**：既然源码层坚持纯不可变对象组装、二元组返回 `[新列表, 结果]` 与一文件一函数，性能保障就应当由 `genz` 编译器的**跨文件内联、聚合标量替换（SROA）、小值寄存器拆箱与流融合（Stream Fusion）**来承担，而目前这些后端消除能力仍有明显缺口。

改进总方针：**源码层严守极简纯值契约，边界层大幅收粗生成入口，底座层压紧 IR 内存布局，后端层消除不可变组合开销。**

---

## 一、架构与工程设计缺陷：逐项整改方案（A1–A5）

### A1. 清退 `<Store>` 伪系统调用与 `commit()` 操作码解释器反模式

#### 现状与病灶定位

按 `docs/rx_design_doc.md` 与 `packages/core/IR契约.md` 定义，`<Store>` 是应用生命周期内跨调用保留的共享内存状态，满足“函数内暂存写入、成功返回前一次性原子提交”。但在当前自举代码中：

- `packages/compiler/src` 存在 **50+ 处**、`packages/genz/src` 存在 **26 处**、`packages/cli/src` 存在 **3 处**自定义宿主 `pub fn commit(...)`；非 CLI `.store.rx` 膨胀至 **102 个**，配套 `void` setter 函数达 **165 个**。
- **典型反模式 1（操作码分派解释器）**：`packages/compiler/src/rx/analysis/program/statements.zig`（`TraversalHost.apply`）在 `commit` 内对 `.Reserve` / `.Publish` / `.SelectWriter` / `.EvaluateValue` / `.DefineTask` 做 `switch (effect.step)`，修改 Zig `Builder` 后把返回值塞入 `reply` 覆写 `store_0`；同类写法亦见于 `packages/compiler/build/generate_parser.zig`（`GenerationStore.commit` 分派 `.Read` / `.Compile` / `.Restore`）与 `packages/compiler/src/backends/zig/modules.zig`（`Sources.Workflow.commit` 分派 `.Fetch` / `.Copy` / `.Record` / `.Generate` / `.Commit`）。
- **典型反模式 2（重入式降级钩子）**：`packages/genz/src/zx/invocation/execute.zig`（`ArgumentHost.commit`）与 `packages/genz/src/zx/functions/requests.zig`（`Publisher.commit`）在提交钩子内递归回调 Zig `lowerOperand` 并把生成的 `StateConversion` 塞回 Store 槽位。

#### 逐项落地动作

1. **三分类清退编译器内部伪 `.store.rx`**：
    - **第 1 类：单次编译流程内的临时累积/游标状态**（如 `body_work.store.rx`、`body_metrics.store.rx`、`progress.store.rx`、`regular_calls/operation.store.rx`、`invocation/execution/argument.store.rx`）→ **物理删除 `.store.rx`**，统一改为普通 RX `$in` / `$ctx` 数据流与 `<Loop>` 状态对象传递。
    - **第 2 类：借道 Store 触发文件读写、哈希或子进程 I/O**（如 `generate_parser.zig` 的源码读取、`modules.zig` 的缓存落盘）→ 直接在 RX/ZX 中调用标准库 `std:fs`、`std:crypto`、`std:child_process` 受控接口，或采用 **“ZX 纯函数一次性返回完整批处理计划（Output）→ 外层宿主顺序执行”** 的单向流水线，严禁在 `commit()` 中做 `switch (op.step)` 并向 `store_0` 回塞响应。
    - **第 3 类：真正跨请求持续存在的编译缓存池**（如常驻模式下的文件摘要表、解析缓存、语义缓存，全仓控制在 5 个以内）→ 保留为合法的顶层 `<Store>`。
2. **收紧代码生成器的 `Store` 提交语义**：
    - `genz` 生成的 `commit(pending)` 仅用于单向原子发布新快照，禁止宿主在 `commit` 内篡改未提交槽位充当同步 RPC 返回值通道。

---

### A2. 消除跨边界 `*anyopaque` 暗箱互递归，全面贯彻拓扑遍与显式帧栈

#### 现状与病灶定位

- 在 `packages/genz/src/zx/expressions/evaluate.zig` 中，Zig 将 `*Lower` 擦除为 `*anyopaque`（`input.frame = @ptrCast(self)`）传入生成代码，生成代码再通过 `lowering_host` 回调 `Native.lowerExpression` / `Native.lowerTerm` 重入 Zig，绕过了 zray 的无环约束与所有权检查。
- 部分词法与语法扫描使用无法提前终止的 `reduce`（如 `packages/compiler/src/zx/frontend/lexer/bytes.zx`），在遇到非法输入后仍空跑完整个剩余数组。

#### 逐项落地动作

1. **利用 IR 拓扑序不变量改写为单趟线性迭代**：
    - `packages/core/IR契约.md` 已强制规定 **“每个子 `ExprId` 必须早于引用它的节点”**，即 `0 .. expressions.count()` 天然是合法的自底向上拓扑序（Topological Order）。
    - 对于类型映射、所有权摘要、无短路表达式预降级等遍（Pass），完全不需要父节点递归调用子节点，直接在 ZX `loop` 中按 `0 .. count` 顺序推进一次即可算出整表结果，彻底拔除 `Native.lowerExpression` 的 `*anyopaque` 重入回调。
2. **树/控制流遍历统一采用“显式帧栈 + RX `<Loop>` / ZX `loop`”**：
    - 严格遵循 `WAY.md` 的无递归范式，对语法解析、类型合一（Unification）与含短路分支（`Conditional`、`Match`、`&&`、`||`）的 AST 发射，统一建模为显式工作帧数组（`Frame[]`）驱动的 `loop(initial, step)` 状态机，保证 100% 静态无环、栈空间常数有界。

---

### A3. 收敛 `entries.zig` 537 个微入口为粗粒度门面，消除手工构建白名单

#### 现状与病灶定位

- `packages/compiler/build/entries.zig` 手工罗列了 `main`、`execution`、`collections`、`growth`、`host` 等 8 组共 **537 个生成入口**（编译期展开需设 `@setEvalBranchQuota(10_000)`）；`packages/compiler/build/parser.zig` 手工硬编码了 40 余条 `addSubtree(...)` 目录追踪与 `.d.zx` 文本拼接。
- 源码中残留如 `packages/compiler/src/zx/analysis/semantic/produce.rx`（仅一行 `<Module fn="types/nominal/produce" />`）的纯转发壳。

#### 逐项落地动作

1. **保持源码“一文件一函数”，但将 Zig 宿主绑定收敛为 ≤ 25 个子系统门面（Subsystem Facade）**：
    - 源码层继续严格执行每个 `.zx` 文件仅一个默认导出函数、与 `.rx` 围绕职责分形组织；
    - 但在编译构建边界上，不再把内部几百个 20 行的中间 `.zx`/`.rx` 逐一注册进 `entries.zig` 供手写 Zig 调遣，而是按子系统（如 `lexer`、`zx_parser`、`rx_parser`、`rx_project_infer`、`zx_semantic_analyze`、`ir_validate`、`semantic_cache`、`genz_uniqueness`、`genz_lower`、`genz_printer`、`zig_backend`、`smt_verify`、`verilog_emit`、`lint`）只暴露 **≤ 25 个顶层 RX 门面入口**。子系统内部百余个文件完全在 zray 世界内通过 `import` 与 `<Call>` 静态联结，一次性砍掉 90% 的 Zig 封送胶水。
2. **以自动闭包依赖推导替代 `parser.zig` 手工 `addSubtree`**：
    - 从少量顶层门面入口沿 RX/ZX 静态依赖图自动收集输入文件集合并生成构建 depfile，彻底删除 `parser.zig` 中手工维护的 40 多条子目录白名单。
3. **清理无实质编排的单行转发壳**：排查并消除仅做原样透传的 `<Module fn="..." />` 冗余包装，由上游调用方直接指向目标模块。

---

### A4. 封存只读引导快照，一次性退役 265 个 `*seed*.zig` 与 `@ptrCast` 胶水

#### 现状与病灶定位

- 源码树内长期并存 **265 个 `*seed*.zig`（约 20,932 行）** 及大量 `if (comptime !generated)` 双轨分支，双轨语义已多次发生漂移（如 Wave 141 中 `stage0=""` 因缺少新生成的 `State` 类型导致 CLI 构建失败）。
- 全仓残留 **4,000+ 处 `@ptrCast` / `anyopaque`**；`packages/core/src/memory/column_transfer.zig` 的 `erase()` 将 `*std.ArrayList(T)` 强转为 `*std.ArrayList(u8)` 直接改写长度；`packages/core/src/memory/rows.zig` 大量使用 `*align(1) const T` 裸字节偏移强转；宿主侧普遍使用 `comptime @hasField` 靠字段名反射猜类型。

#### 逐项落地动作

1. **冻结受控引导种子，清空主线源码树双轨分支**：
    - 参考 Zig 与 Rust 的标准自举工程实践：将通过 Tier 2 清缓存三阶段逐字节一致性校验的引导产物独立封存为受控只读种子包，随后在 `packages/{compiler,genz,lint}/src` 中**一次性物理删除全部 265 个 `*seed*.zig` 并移除所有 `if (!generated)` 分支**，让日常迭代回归 100% 单轨架构。
2. **统一生成 ABI 与强类型切片接口**：
    - 在收敛门面入口后，消除 `main` / `execution` / `collections` / `growth` 分裂的多套同名 `types.zig`，共享单一规范 ABI 模块；废除 `column_transfer.zig` 对 `std.ArrayList` 内部布局的 `@ptrCast` 强转及 `comptime @hasField` 鸭子类型猜测。

---

### A5. 修正 `audit_wave.py` 自动化门禁的逆向激励

#### 现状与病灶定位

`skills/codex-executor/scripts/audit_wave.py` 强制要求每波达成 `EFF_RX_ZX >= +1,500`、`PROD_ZIG_NET <= -1,000` 与单文件 Zig 净增 `<= +50`，诱使智能体回避 `analyzer.zig`（3,186L）等核心大文件，并通过堆砌冗长对象字面量和新建 `.store.rx` 凑足有效行数。

#### 逐项落地动作

1. **废除 `EFF_RX_ZX >= +1,500` 最小行数硬门槛**：用精炼紧凑的纯 RX/ZX 替代大块手写 Zig 是正向收益，不应强迫凑够 1,500 行才放行。
2. **新增 4 条架构防退化硬阻断（`HARD_FAIL`）**：
    - 新增自定义 `pub fn commit(` 数量 `> 0` → **立即阻断**；
    - `packages/{compiler,genz}` 下 `.store.rx` 总数净增 `> 0` → **立即阻断**；
    - `OP_SWITCH_RE`（Zig 侧对 `.step`/`.operation`/`.kind` 做分派解释）净增 `> 0` → 从 `warn` 升级为 **立即阻断**；
    - `compiler/build/entries.zig` 注册入口总数净增 `> 0` → **立即阻断**。
3. **设立核心大文件破壁专项豁免**：主攻 `analyzer.zig`、`parser.zig`、`uniqueness/function.zig` 等千行大文件且实现 `entries.zig` 与 `.store.rx` 净降时，豁免过渡桥接文件单波 `+50` 行上限（收口波统一删除）。

---

## 二、编译期与运行期性能隐患：逐项优化方案（P1–P7）

### P1. 将 76 列超宽扁平 SoA 收敛为“5 数组紧凑混合 IR（Zig ZIR 模式）”

#### 性能根因

`packages/core/interfaces/memory/function_descriptors.d.zx` 将 `Expressions` 拆为 **76 个独立平行数组**（`Control` 拆为 27 个数组）。编译器核心分析按 `ExprId` 随机寻址时需跨 5–8 个离散内存页，伴随 `rows.zig` 的乘法偏移与边界检查，造成严重 L1/L2 Cache Miss 与 D-TLB 抖动，且每次跨边界调用需封送 70 余列切片描述符。

#### 优化方案

在完全保持纯数组列（`u8[]` / `u32[]`）无指针、纯值可验证的前提下，将 `Expressions` 压缩为 **5 个高局部性紧凑列**：

1. `tags: u8[]`（1B/节点：`ExpressionKind`，极利于顺序扫描与 SIMD 过滤）；
2. `types: u32[]`（4B/节点：结果 `TypeId`）；
3. `lhs: u32[]` 与 `rhs: u32[]`（合 8B/节点：定长双字主载荷，直接内联表达 >85% 的一元/二元/引用/投影/普通调用/常量池索引；变长节点存放 `{ extra_start, extra_len }`）；
4. `extra: u32[]`（统一紧凑变长索引池：按需连续存放对象字段列表、`match` 分支、并发列表、Store 槽映射）；
5. `spans: u64[]`（冷热分离：高低 32 位打包起止偏移，仅在生成诊断或源码映射时按需读取，热分析期完全不污染 CPU Cache）。

#### 预期收益

热路径单节点仅占 **13 字节**（单条 64B Cache Line 可装入近 5 个完整节点），跨边界封送从 76 列骤降至 5 列，且语义缓存与编译库可直接按连续字节块零拷贝读写。

---

### P2. 消除逐表达式 Arena 拆建与多线程热循环微调用

#### 性能根因

1. `packages/genz/src/zx/expressions/evaluate.zig` 与 `invocation/execute.zig` **每降级单个 `ir.ExprId`** 都重新 `borrow` 全套 Program 列视图，并初始化/销毁一次 `std.heap.ArenaAllocator`（带线程安全原子开销）+ 512B 栈缓冲。
2. `packages/compiler/src/backends/zig/modules.zig` 的 `Sources.runWorker()` 在多线程抢任务 `while` 热循环内逐行调用 `generated_function_source_worker.executeIn` 计算简单数组偏移。

#### 优化方案

1. 立即移除 `Sources.runWorker` 循环内的单行 `executeIn` 调用，改为进入多线程前一次性预生成路由表或直接按切片下标寻址；
2. 将临时分配器统一替换为 `packages/core/src/memory/arena.zig` 的单线程无锁 `zx.Arena` 并提升至 `Lower` / Worker 实例级，仅在整函数降级完成后调用一次 `rewindRetainingCapacity(checkpoint)`。

---

### P3. 消除生成源码三次复制，将 `1.65 GiB` 峰值 RSS 压至 `600 MiB` 内

#### 性能根因

Wave 137 冷生成 `main` 清单（10,357 个 Zig 文件）峰值 RSS 达 **`1.648 GiB`**。一方面，`modules.zig` 的缓存路径经历了 `scratch` 生成 → `smp_allocator.dupe` → `Frame.copy` `std.mem.concat` **三次全量源码字节复制**；另一方面，前端源码缓冲、XML/ZX AST、中间类型表、IR 与上万份生成代码字符串直到全流程末尾才集中释放。

#### 优化方案

1. **单次生成零拷贝共享块**：`printer` 输出至固定分块只读缓冲并同步完成 SHA-256 计算，`GenerationCache` 与分区写出器直接借用同一不可变切片（或流式 `writev` 落盘），彻底删除中间 `dupe` 与 `concat`；
2. **阶段可达性内存截断**：落实 `docs/所有权推导论文.md` 中 _When Lifetimes Liberate_ 的阶段回收原则——模块 AST 完成 IR 转换并将标识符驻留至字符串池后，立即释放 AST 与 Token Arena；后端按分区流式降级、打印落盘并即刻复用 AST 构建区。

---

### P4. 唯一性分析（`uniqueness/function.zig`）升级为稀疏增量不动点

#### 性能根因

`packages/genz/src/zx/uniqueness/function.zig` 的 `close()` 在循环携带状态不动点迭代中，每轮只要有 1 个槽位变化就执行 `@memset(self.levels, .unknown)` 抹除整张函数的表达式槽位缓存从头重算，且 `arguments()` 为每个调用点单独堆分配 `Level` 小切片。

#### 优化方案

1. 在 `Order` / `Sites` 阶段建立循环携带符号到下游表达式的稀疏 Def-Use 索引，不动点迭代仅将格值变弱（`next != old`）的槽位推入工作队列局部重算，复杂度由 $O(\text{轮数} \times \text{总槽数})$ 降至 $O(\text{实际受影响边数})$；
2. 将调用点 `Contribution` 合并为单块预分配扁平数组，消除逐调用点的堆分配与释放循环。

---

### P5. 拆分单一巨型 `types.zig` 分片 ABI，修复受控 `--serve` 守护进程

#### 性能根因

1. 8 份自举清单共输出 **20,864 个 `.zig` 文件**，且所有模块统一导入单一巨型 `types.zig`（`zxc_abi`）——任意局部类型改动都会改变 `types.zig` 哈希并击穿全部 64 个编译分区的对象缓存；
2. `--serve` 驻留生成器因孤儿进程阻塞隐患被迫全局设 `ZXC_RESIDENT_GENERATOR=0` 禁用。

#### 优化方案

1. **按类型簇内容哈希分片 ABI（Content-Addressed Type Shards）**：将 `types.zig` 拆分为恒定的标量基础头与按连通类型簇哈希命名的 `abi_<hash>.zig`，使每个分区仅依赖自身实际引用的类型簇，单模块类型变更的分区缓存命中率提升至 **95% 以上**；
2. **同分区源码合流输出**：非单函数调试模式下，直接将同一分区的函数打印至单个 `part_<k>.zig`，将磁盘文件 I/O 数量级从 2 万次压缩至数十次；
3. **父管道 `EOF` 绑定 + 硬空闲超时修复 `--serve`**：守护进程监听父进程控制管道断开事件并内置 `180s` 无活动自动退出机制，根除孤儿进程残留，恢复日常毫秒级热增量生成。

---

### P6. 编译器后端全自动优化：跨文件内联、SROA、小值拆箱与流融合

既然源码层严格坚持“一文件一函数”、“纯不可变对象组装”与“`[新列表, 值]` 二元组”，提升性能的正确位置就是 **`genz` 代码生成器**，让纯函数式源码编译出零开销的机器码：

1. **小复合值寄存器拆箱（Small-Value Unboxed ABI）**：对 `sizeof(T) <= 32` 字节且无递归引用的对象、可选值与二元组（特别是高频出现的列表更新返回值 `[T[], void]` / `[T[], T?]`），生成的 Zig 函数直接**按值传参与寄存器返回（By-Value Struct）**，彻底消除小元组的 Arena 指针装箱与解引用，同时切断小返回值对调用方 Arena 生命周期的借用传染；
2. **基于全局 DAG 的跨文件内联与标量替换（Inlining + SROA）**：利用 zray 调用图 100% 无环的天然优势，`genz` 对跨 `.zx` 文件调用的中小纯函数自动内联，并将原本为了单参数契约而打包的 `{ a, b, c }` 临时输入/输出结构体直接标量替换为独立局部变量；
3. **集合链流融合（Stream Fusion）与连续 `push` 容量预留**：兑现 `docs/zx_design_doc.md` 第 8 节规划，将连续的 `filter -> map -> reduce` 融合为单次无中间切片分配的 Zig 循环，并对同一基本块内连续的独占 `push` 合并为一次 `ensureUnusedCapacity`。

---

### P7. 纯值词法与协议扫描的向量化跳步（Pure Slice + SIMD Fast-Path）

#### 性能根因

`lexer/bytes.zx` 使用 `in.source.reduce(...)` 逐字节调用 `tick`，携带 19 字段 `LexerState`，无法在注释/字符串上跨步跳跃，也无法在报错时提前停止。

#### 优化方案

严格保持纯 `const` 与无环 `loop(initial_state, step)`，结合下方 C2 的 `std:bytes` 纯值查找函数（`indexOfByte` / `indexOfAny`），在行注释、块注释、普通字符串与空白段按偏移量 `offset` 一次跨步数十至数百字节，并在产首个词法诊断时将状态置为终止态立即退出 `loop`。

---

## 三、严守设计规范下，让 zray 写编译器更“自然”、更高性能的 5 项能力支持（C1–C5）

在不引入可变变量（`let`/`var`）、不引入命令式循环或递归、不打破一文件一函数、不开放用户泛型、不新增 RX 标签的前提下，补齐以下 **5 项完全符合纯值最小语言哲学的特性与编译器优化**，即可大幅降低编写编译器自身的心智负担与样板代码：

### C1. 带载荷可区分联合类型（Tagged Union / ADT）与穷尽 `match` 窄化

- **为什么完全符合规范**：它是现有扁平 `enum` 与静态 `match` 表达式的自然正交延伸，确定性一对一映射为 Zig 原生 `union(enum)`，零运行时开销、零可变性、零指针暴露。
- **解决的核心痛点**：编译器中几乎所有核心实体（`Token`、`AstNode`、`Expression`、`TypeInfo`、以及成功/诊断二选一 `Outcome`）都是“和类型”。目前因缺少带载荷联合，只能写成包含十几个可空字段 `?` 的宽扁大对象（或拆成几十个稀疏列），既浪费内存又迫使代码到处做可空判断。
- **语法与语义设计**：
    ```ts
    export enum BinaryOp {
        Add,
        Sub,
        Eq
    }

    export union Expr {
        Literal(u64),
        Reference(u32),
        Binary({
            op: BinaryOp
            left: u32
            right: u32
        })
    }
    ```
    配合现有 `match` 表达式直接按变体解构只读 `const` 绑定，并享受**编译期穷尽性检查（Exhaustiveness Check）**——覆盖全部变体时无需冗余 `_ =>` 分支；一旦向 `Expr` 新增变体，编译器在编译期自动精确定位所有未处理的分析遍。

---

### C2. 深层不可变路径构造糖（Nested Immutable Update Sugar）+ 原地复用降级

- **为什么完全符合规范**：100% 纯 `const` 表达式（不修改原绑定，语义上等价于多层嵌套 `{ ...obj }` 展开构造），不引入任何可变引用或赋值语句。
- **解决的核心痛点**：在纯不可变 `loop` 状态机（如 `ParserState`、`AnalyzerState`）中，每步更新三层嵌套字段时不得不手写大段层层展开样板，极易漏字段并造成阅读疲劳。
- **语法与降级设计**：
  允许在对象构造字面量中书写静态点路径覆写：
    ```ts
    const next_state = {
        ...state,
        cursor: state.cursor + 1,
        scope.depth: state.scope.depth + 1,
        diagnostics.last: issue
    }
    ```
    前端将其静态等价展开为嵌套不可变对象构造；后端 `genz` 利用已有的字段级路径唯一性分析（`docs/所有权推导论文.md` 中的 MVS 路径独占证明），当检测到旧 `state` 在此后不再被读取时，直接编译为**零分配、零拷贝的底层 Zig 结构体深层字段原地覆写**。源码保持绝对纯函数，机器码达到手写 C/Zig 效率。

---

### C3. `std:bytes` / `std:string` 纯值批量扫描与单次拼接原语（零句柄）

- **为什么完全符合规范**：严格遵守 `AGENTS.md` 红线——`packages/std` **零 `opaque`、零 `mutable_opaque`、零状态句柄**，所有函数均为纯值输入 → 纯值输出。
- **解决的核心痛点**：补齐编译器词法扫描、二进制缓存信封（Envelope）编解码与代码打印所需的底层吞吐能力，消除逐字节 `reduce` 与多次字符串拼接拷贝。
- **纯值接口集设计**：
    1. **SIMD 加速定位**：`bytes.indexOfByte({ source, byte, start }): u64?`、`bytes.indexOfAny({ source, needles, start }): u64?`、`bytes.countLeadingAsciiWhitespace({ source, start }): u64`（底层直连 Zig 向量化查找，返回纯偏移 `u64`）；
    2. **定宽二进制无拷贝解包**：`bytes.readU32Le({ source, offset }): u32?`、`bytes.readU64Le({ source, offset }): u64?`（服务语义缓存与编译库头部校验）；
    3. **单次预计算容量拼接**：`string.concatAll(parts: string[]): string` 与 `bytes.concatAll(chunks: u8[][]): u8[]`（底层先线性累加总字节长度、一次性在目标 Arena 分配精确容量并顺序 `@memcpy`，让 `printer` 收集片段列表后一次成型，零中间扩容拷贝）。

---

### C4. 受检错误传播简写（对齐现有 `try` 与有限错误集，零异常）

- **为什么完全符合规范**：zray 已支持有限错误集与 `const [err, res] = try expr`（`IR契约.md`），不引入异常栈展开或隐藏副作用。
- **解决的核心痛点**：编译器深层校验与 I/O 链路中，连续调用多个可失败纯函数时，每一步都要写 4–5 行解构与早退返回，挤占了宝贵的 180–240 行文件预算。
- **特性设计**：
  对于返回兼容有限错误集（或统一 `Result` 联合类型）的调用，提供显式受检早退语法糖（例如 `const header = try! parseHeader(in)`）：编译期静态验证被调错误集是当前函数错误集的子集，直接降级为 Zig 原生 `try`，在保持控制流 100% 显式可见的同时将错误处理样板压缩 70%。

---

### C5. `loop` 词法只读环境零拷贝透传与尾状态投影优化

- **为什么完全符合规范**：完全复用现有 ZX `loop(initial, rule)`（两参数，回调仅接收单状态参数，外层依赖经词法作用域只读可见）与现有 RX `<Loop on={...}>` 语法，不改任何签名规则。
- **解决的核心痛点**：目前写 `loop` 或 RX `<Loop>` 时，若内层步骤需要参考大体积只读上下文（如 `TypeTable`、源码字节表），在 RX 中往往被迫将其塞进循环状态对象中随每轮状态构造反复传递描述符（如 `parser/program.rx` 中层层包裹的 `$ctx.body.body.expression.types.tree`）。
- **编译器侧优化增强**：
    1. 在 ZX `loop(initial, (state) => ...)` 中，确保词法只读引用的外层大对象/切片在 `genz` 降级时直接绑定为外层函数的只读常量指针/切片，绝不拷入循环携带状态结构体；
    2. 对 RX 顺序与分支编排，强化 `genz` 的跨 `<Call>` 死字段消除与借用穿透——即使 RX `<Loop>` 状态对象在类型契约上携带了只读上下文字段，`genz` 静态识别出循环体内恒等透传（Invariant Field）的字段后，在生成的 Zig 循环中自动将其提至循环外只读引用，不在每轮迭代中重复构造与拷贝。

---

## 四、四阶段平滑落地路线图与量化验收指标

| 阶段                                             | 核心目标                               | 关键实施动作                                                                                                                                                                                                                                                                                                                | 阶段收口硬指标                                                                                      |
| :----------------------------------------------- | :------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------- |
| **Phase 1：门禁纠偏与热路径止血**（1–2 波）      | 切断伪 Store 增量，消除低级跨边界损耗  | 1. 更新 `audit_wave.py`：移除 `+1,500` 行下限，硬禁新增 `pub fn commit`、非 CLI `.store.rx`、Zig 操作码 `switch` 与 `entries.zig` 入口；<br>2. 清理 `modules.zig` `runWorker` 热循环内的 `worker.zx` 调用及 `evaluate.zig` 逐 `ExprId` 的 `ArenaAllocator`；<br>3. 补齐管道 `EOF` 监听与空闲自退，恢复受控 `--serve`。      | 新增伪 Store = `0`；冷生成总 CPU 下降 `15%+`；日常增量生成回归亚秒级                                |
| **Phase 2：纯值表达增强与后端消税**（3–5 波）    | 严守语言规范补齐和类型与编译优化       | 1. 落地 **C1（带载荷 `union` + 穷尽 `match`）**、**C2（深层不可变路径更新糖 + 原地复用）**、**C3（`std:bytes` 纯值批量扫描）** 与 **C4（显式 `try!` 早退）**；<br>2. 在 `genz` 落地 **P6（`<= 32B` 小值结构体/二元组拆箱、跨文件 DAG 内联 + SROA、连续 `push` 预留）**。                                                    | 二元组装箱分配清零；纯值状态更新样板行数减少 `50%+`                                                 |
| **Phase 3：紧凑 5 数组 IR 与单轨收口**（5–8 波） | 重塑底座缓存局部性，清空全部 Seed      | 1. 用 **5 数组紧凑 IR（P1）** 平滑替换 76 列 `Expressions` 与 27 列 `Control`；<br>2. 升级 `uniqueness` 为稀疏 Worklist（P4），打通生成源码单次零拷贝写出与阶段 AST Arena 回收（P3）；<br>3. 封存只读引导快照，**一次性物理删除全部 265 个 `*seed*.zig`（A4）**。                                                           | `Expressions` 列数 `76 → 5`；`*seed*.zig` = `0`；冷生成峰值 RSS `<= 550 MiB`                        |
| **Phase 4：粗粒度门面与真自举收官**（收官）      | 清退 100+ 伪 Store，实现高命中分片编译 | 1. 以纯值 `<Loop>` + 显式帧栈 + `std:*` 清退非 CLI `.store.rx`（从 `102` 降至 `<= 5`）及 75+ 处宿主 `commit` 跳板，完成 `analyzer` / `parser` 收口；<br>2. 将 `entries.zig` 聚拢至 `<= 25` 个子系统门面（A3），落地 `types.zig` 按类型簇哈希分片（P5）；<br>3. 执行全清缓存 `seed -> stage1 -> stage2 -> stage3` 终局验收。 | 非 CLI `.store.rx <= 5`；生成入口 `<= 25`；冷 `main` CPU `< 6.5s`；单模块改动分区缓存命中率 `> 95%` |

---

## 五、终局图景

严格遵循这套演进方案，`zray` 无需牺牲任何一条核心设计原则，即可完成高质量自举：

- **语言契约零妥协**：依然是 100% 纯 `const` 绑定、一文件一函数、全局无环无递归、固定 20 个 RX 标签与零运行时；
- **编译器源码清晰自然**：带载荷 `union` 与穷尽 `match` 精准刻画语法树与 IR，深层不可变路径语法糖与显式帧栈 `loop` 干净表达状态演进，不再有百余个伪 `.store.rx` 与宿主 `commit` 操作码暗道；
- **底层性能一流**：13 字节紧凑混合 IR 保障极高 CPU 缓存命中率，跨文件 DAG 内联、SROA 与小元组寄存器拆箱彻底抹平“一文件一函数 + 纯不可变值”的抽象成本，按类型簇分片的 ABI 让万级函数项目的增量编译真正迈入亚秒级。
