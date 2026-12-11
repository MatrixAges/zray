# zray 自举架构深度复盘、性能优化方案与内生演进蓝图

> 基线状态：Wave 141 收口态（对照 Wave 137 里程碑实测数据）  
> 核心准则：100% 恪守 zray 设计宪法——**零运行时（Zero Runtime）、静态原生编译、纯 `const` 绑定（仅 `loop.next` 状态块允许受控状态推进）、一文件一公开函数、全局严格无环（零递归）、无用户自定义泛型、固定 20 个 RX 标签、`std:*` 零不透明句柄**。不靠放宽前端语法限制走捷径，而是把复杂度下沉到**编译器后端优化（`genz`）与数据导向架构**中解决。

---

## 核心诊断摘要：源码守极简，性能靠后端消税

`zray` 的核心哲学是**“开发者与 AI 只写高可读、无歧义、可静态验证的受限纯值代码；数据如何移动、内存如何复用、小函数如何融合，全部由编译器决定”**（见 `zx_design_doc.md` 第 8、13 节）。当前自举推进中出现的架构拧巴与性能损耗，根源在于三点错位：

1. **逃避无环数据流，拿 `<Store>` 事务钩子伪造宿主系统调用**：遇到复杂状态流转或平台 I/O 时，未能坚持“显式帧栈 `<Loop>` + 批量纯值计划 + `std:*` 原语”，反而在 Zig 侧写出了 75+ 处自定义 `pub fn commit(pending)` 操作码解释循环，导致非 CLI `.store.rx` 膨胀到 102 个。
2. **跨语言边界切得过碎 + 76 列极端扁平 SoA**：`entries.zig` 将 537 个细碎内部模块暴露给手写 Zig 逐次封送调用（甚至深入到单个 `ExprId` 求值与多线程抢任务循环内部），叠加 `Expressions` 拆为 76 个平行切片引发的随机寻址 Cache/TLB 抖动与 `1.65 GiB` 冷生成内存峰值。
3. **`genz` 尚未完全消除“极简前端范式”的抽象税**：既然源码层强制要求“一文件一函数”、“单参数对象打包”、“纯不可变展开”与“`[新列表, 值]` 二元组”，编译器后端就必须配套实现**跨文件 DAG 自动内联、聚合标量替换（SROA）、单字段包装类型零成本擦除、小元组寄存器拆箱与 RX `<Loop>` 不变字段外提**——目前正是这层编译优化缺位，才让极简规范显得“笨重且费内存”。

---

## 一、架构与工程设计缺陷：逐项整改方案（A1–A5）

### A1. 清退 `<Store>` 伪系统调用与 `commit()` 操作码解释器反模式

#### 现状与病灶定位

- `packages/compiler/src`（50+ 处）、`packages/genz/src`（26 处）、`packages/cli/src`（3 处）存在自定义宿主 `pub fn commit(...)`；非 CLI `.store.rx` 高达 **102 个**，配套 `void` setter 达 **165 个**。
- **操作码乒乓循环**：如 `packages/compiler/src/rx/analysis/program/statements.zig`（`TraversalHost.apply`）、`packages/compiler/build/generate_parser.zig`（`GenerationStore.commit`）与 `packages/compiler/src/backends/zig/modules.zig`（`Sources.Workflow.commit`），RX 每步向 `store_0` 写入 `.Reserve` / `.Publish` / `.Fetch` / `.Generate` 等枚举指令，触发 Zig `commit` 内的 `switch` 执行真正的突变，再改写 `store_0.* = &reply` 传回下一步 RX。
- **重入式降级回调**：如 `packages/genz/src/zx/invocation/execute.zig`（`ArgumentHost.commit`）在提交钩子内反向调用 Zig `lowerOperand` 并将结果塞回槽位。

#### 逐项落地动作

1. **按三类归属清退 102 个非 CLI `.store.rx`**：
    - **单次流程内的临时游标与统计状态**（如 `body_work.store.rx`、`body_metrics.store.rx`、`progress.store.rx`、`argument.store.rx`）→ **直接物理删除 `.store.rx`**，改由普通 RX `$in` / `$ctx` 数据流与 `<Loop>` 状态承接；
    - **借道 Store 触发文件读写、哈希或外部进程调用** → 改走现有的 `std:fs`、`std:crypto`、`std:child_process` 标准接口，或采用 **“前段 RX 纯计算产出完整 `Plan[]` → 单次 I/O 批量执行 → 后段 RX 纯处理 `Result[]`”** 的批量流水线（见 S8）；
    - **跨编译请求真正持久的共享内存缓存**（仅限常驻模式下的文件快照池、解析缓存池、语义缓存池，全仓 ≤ 5 个）→ 保留为合法 `<Store>`。
2. **收紧 `genz` 生成的 `commit` 契约**：`commit(pending)` 仅允许单向原子发布完整新对象，禁止宿主在单次函数执行中途篡改读取快照充当双向 RPC 邮箱。

---

### A2. 拔除 `*anyopaque` 暗箱互递归，统一收敛至拓扑扫描与显式帧栈

#### 现状与病灶定位

- `packages/genz/src/zx/expressions/evaluate.zig` 将 `*Lower` 强转为 `*anyopaque` 传入生成模块，再经 `lowering_host` 回调 `Native.lowerExpression` / `lowerTerm` 重入 Zig，破坏了全局无环与所有权可验证边界。

#### 逐项落地动作

1. **已拓扑排序 IR 直接采用单趟线性扫描**：`packages/core/IR契约.md` 硬性保证**所有子 `ExprId` 均小于引用它的父节点**。因此 `0 .. expressions.count()` 天然是自底向上的拓扑序，绝大多数表达式属性推导与非短路值准备只需在单个 ZX `loop` 中从 `0` 扫到 `count - 1` 即可一次算完，直接拔除 `Native.lowerExpression` 回调环。
2. **树与控制流降级统一采用显式工作栈 `loop`**：对未排序语法树、类型合一及短路控制流块，统一按 S3 的双阶段显式帧栈（Enter/Exit Workstack）在纯 ZX `loop` 内闭环完成。

---

### A3. 将 `entries.zig` 537 个微入口收粗为 ≤ 25 个子系统门面

#### 现状与病灶定位

- `packages/compiler/build/entries.zig` 平铺注册了 **537 个细碎生成入口**，`packages/compiler/build/parser.zig` 手工硬编码 40 余条 `addSubtree(...)` 与 `.d.zx` 拼接列表，导致跨语言封送胶水庞大且增量依赖极易漏配。

#### 逐项落地动作

1. **源码严守一文件一函数，宿主绑定收敛为子系统门面（Subsystem Facade）**：每个核心子域（`lexer`、`zx_parser`、`rx_parser`、`rx_project_infer`、`zx_semantic`、`ir_validate`、`semantic_cache`、`genz_uniqueness`、`genz_lower`、`genz_printer`、`zig_backend`、`smt_verify`、`verilog_emit`、`lint`）仅向 Zig 暴露 **1–2 个顶层 `.rx` 入口**（全仓总入口 ≤ 25 个）。子域内部数百个 `.zx`/`.rx` 文件完全在 zray 内部通过 `import` 与 `<Call>` 静态联结，使 `genz` 得以实施跨文件全局优化（见 S4）。
2. **自动依赖图扫描替代 `addSubtree`**：从 ≤ 25 个门面入口自动遍历静态导入闭包生成构建 depfile，彻底移除 `parser.zig` 的手工目录白名单与单行转发壳 `<Module fn="..." />`。

---

### A4. 封存只读引导快照，一次性清空 265 个 `*seed*.zig` 与高危 `@ptrCast`

#### 现状与病灶定位

- 源码树滞留 **265 个 `*seed*.zig`（2.1 万行）** 与 `if (comptime !generated)` 双轨代码；全仓存在 **4,000+ 处 `@ptrCast` / `anyopaque`**、`column_transfer.zig` 将 `*ArrayList(T)` 强转为 `*ArrayList(u8)` 的私有布局耦合，以及多处 `comptime @hasField` 字段名猜测。

#### 逐项落地动作

1. **独立归档受控引导种子，主线源码 100% 单轨化**：将通过 Tier 2 三阶段逐字节一致性校验的引导产物独立封存为只读引导归档，随后在主源码树一次性 `git rm` 全部 265 个 `*seed*.zig` 并删除所有 `if (!generated)` 分支。
2. **统一规范 ABI 模块**：收敛门面入口后合并分裂的多套 `types.zig`，废除 `erase()` 强转、`*align(1)` 裸字节算术与 `@hasField` 鸭子类型反射。

---

### A5. 修正 `audit_wave.py` 自动化门禁的古德哈特逆向激励

#### 逐项落地动作

1. **取消 `EFF_RX_ZX >= +1,500` 最小行数门槛**：鼓励用更精炼的 RX/ZX 代码替代手写 Zig，杜绝为凑行数而堆砌拆碎代码。
2. **将 4 类架构退化信号设为 `HARD_FAIL`（零容忍阻断）**：① 新增 `pub fn commit(` > 0；② `compiler`/`genz` 下 `.store.rx` 净增 > 0；③ Zig 侧 `OP_SWITCH_RE` 操作码分派净增 > 0；④ `entries.zig` 总入口数净增 > 0。
3. **增设千行核心大文件破壁豁免**：主攻 `analyzer.zig`、`parser.zig`、`uniqueness/function.zig` 等大文件且总入口数与 `.store.rx` 净降时，豁免过渡适配文件单波 `+50` 行卡点。

---

## 二、编译期与运行期性能隐患：逐项优化方案（P1–P7）

| 编号与优化项                                 | 现状瓶颈根源                                                                                               | 具体落地技术方案                                                                                                                                           | 量化预期收益                                                                      |
| :------------------------------------------- | :--------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------- |
| **P1. 紧凑 5 数组混合 IR**（替代 76 列 SoA） | `Expressions` 拆成 76 个平行切片，按 `ExprId` 随机访问跨 5–8 个内存页并需封送 70+ 列                       | 对标 Zig ZIR：压紧为 `tags: u8[]`（1B）+ `types: u32[]`（4B）+ `lhs: u32[]`（4B）+ `rhs: u32[]`（4B）+ `extra: u32[]` 变长池，并将 `spans: u64[]` 冷热分离 | 热节点仅 **13B**（单 Cache Line 容 5 节点），消除 70 列封送，支持连续块零拷贝缓存 |
| **P2. 消除逐节点 Arena 与热循环微调用**      | `evaluate.zig` 每降级 1 个 `ExprId` 都新建 `std.heap.ArenaAllocator`；`runWorker` 热循环逐行调 `worker.zx` | 移除 `runWorker` 循环内 `executeIn` 改为预计算切片；统一改用单线程无锁 `zx.Arena` 并上提至 `Lower`/Worker 级复用                                           | 消除每模块数万次分配器拆建与原子操作损耗                                          |
| **P3. 源码零拷贝流与阶段内存截断**           | `modules.zig` 生成文本经历 `scratch` → `dupe` → `concat` 三次复制；全阶段 Arena 同寿推高至 `1.65 GiB`      | `printer` 输出至只读分块缓冲并流式算哈希，缓存与落盘共享切片；模块 AST 转完 IR 驻留字符串后立即释放 AST Arena                                              | 消除 3 次全量字节拷贝，冷生成峰值 RSS 压降至 **<= 550 MiB**                       |
| **P4. 唯一性稀疏 Worklist 求解**             | `uniqueness/function.zig` 的 `close()` 每轮迭代均 `@memset` 清空整表重算，调用点逐次堆分配小切片           | 建立循环携带槽位的稀疏 Def-Use 边，仅将格值变弱槽位入队局部传播；调用点贡献合并为单块预分配扁平数组                                                        | 消除嵌套循环 $O(K \times N)$ 退化与小切片堆分配                                   |
| **P5. 类型簇分片 ABI 与 `--serve` 修复**     | 20,864 个生成文件共享单一巨型 `types.zig`，改一处类型击穿全部 64 分区；`--serve` 因泄漏隐患被禁用          | 按类型强连通簇哈希拆分为 `abi_<hash>.zig`；同分区函数合流输出至单文件；为 `--serve` 补齐父管道 `EOF` 退出与 180s 空闲超时                                  | 单模块改动分区缓存命中率 **>= 95%**，日常热生成回归毫秒级                         |
| **P6. 小复合值寄存器拆箱与流融合**           | 所有对象与 `[T[], void]` 二元组均装箱为 `*const` Arena 指针，拖累调用方生命周期                            | 对 `<= 32B` 非递归对象与二元组直接生成按值传递 Zig `struct`；连续 `filter -> map -> reduce` 流融合为单循环                                                 | 列表操作二元组零指针解引用，切断小返回值对输入 Arena 的借用传染                   |
| **P7. 词法纯值跳步扫描**                     | `lexer/bytes.zx` 用 `reduce` 逐字节推进 19 字段状态且遇错不早退                                            | 改用现有 `loop({ while, next, return })` 配合 `std:bytes` SIMD 查找按偏移跨步跳过注释/空白/字符串，首错即停                                                | 前端词法吞吐提升 **3–5 倍**，非法大文件零尾部空转                                 |

---

## 三、严守现有规范，针对全量痛点的 8 项正统更优解（S1–S8）

以下 S1–S8 完整覆盖编译器自举的所有表达与性能痛点——其中 **S2、S3、S4、S5、S8** 专门针对此前不合规方案（局部 `let`、命令式循环/递归、单文件多函数、泛型/`distinct`、新 `<Port>` 标签）背后的真实难题，在**不改破任何一条现有语言规则**的前提下给出更彻底的原生解法：

### S1. 带载荷可区分联合类型（Tagged Union）与穷尽 `match` 窄化

- **合规性**：现有扁平 `enum` 与 `match` 表达式的静态延伸，确定性映射为 Zig `union(enum)`，零运行时、零指针、零可变性。
- **方案设计**：支持在纯类型定义中声明带载荷变体（如 `Literal(u64)`、`Binary({ op: Op, left: u32, right: u32 })`、`Diagnostic(Issue)`），并在 `match` 分支中绑定只读载荷与执行**编译期穷尽性检查**，彻底消灭全仓用十几个可空字段 `?` 拼“上帝对象”与运行期 `.?` 解包的隐患。

---

### S2.（替代局部 `let`）深挖现有 `loop.next` 状态块投影 + 纯对象静态路径展开 + 跨调用原地线程化

- **痛点回顾**：普通绑定强制 `const` 下，`state.rows = state.rows.push(x)[0]` 二元组样板繁琐；而当 `loop.next` 把复杂步进拆给子函数 `state = step(state)`（如 `parser/body/parse.zx`）时，子函数内层层 `{ ...in, a: { ...in.a, b: v } }` 既冗长又易引发浅层结构拷贝。
- **现有规范下的更优解**：
    1. **完善现有 `loop` `next: state => { ... }` 块内的深层路径降级**：zray 现有的 `loop` 语法已支持在 `next` 块内对状态参数做受控更新（如 `state.cursor += 1`）。在此既有机制上打通深层静态路径与下标直写（如 `state.control.phase = Phase.Done`、`state.levels[slot] = met`），前端直接将其降级为现有的不可变 `object_update` / `list_update` IR 节点，无需在 `loop` 外引入任何 `let`/`var` 关键字；
    2. **纯 `const` 对象的点路径展开语法糖**：在普通纯函数中支持 `{ ...in, control.phase: Phase.Done }` 静态缩写（100% 等价于嵌套不可变对象字面量）；
    3. **`genz` 跨调用状态原地线程化（In-Place State Threading）**：当 `loop.next` 执行 `state = step(state)` 时，`genz` 结合跨函数唯一性摘要证明 `state` 为线性独占输入，自动将 `step.zig` 编译为原地就地更新（Out-Pointer / In-Place Mutation），使拆出去的纯 `const` 步进函数与写在 `loop.next` 内部拥有**完全相同的零拷贝机器码**！

---

### S3.（替代 `while`/`for` 与递归）标准化“双模无环遍历架构” + `loop` 条件守卫早退优化

- **痛点回顾**：禁止 `while`/`for` 与禁止任何递归后，词法/查找难以中途早退，语法树/类型图遍历容易退化成跨语言回调或 `<Store>` 乒乓。
- **现有规范下的更优解**：
    1. **增强现有 `loop(initial, { while, next, return })` 的单步短路表达**：保持两参数 `loop` 契约不变，在 `next` 块或状态转换函数中配合 `match` 条件守卫（Guard）直接产出终止态（如 `phase: Phase.Failed`），并在 `genz` 后端静态识别“写入即令 `while` 条件恒假”的分支，直接生成 Zig `break` 跳出循环，彻底淘汰 `lexer/bytes.zx` 中无法早退的 `reduce` 写法；
    2. **确立全仓统一的“双模无环遍历标准”**：
        - **拓扑线性遍（Topological Linear Scan）**：凡输入满足子节点索引小于父节点（如校验后的 `ExpressionTable`、`TypeTable`），一律用单层 `loop` 按索引 `0 -> count` 正向迭代（或 `count -> 0` 反向传播需求），零栈分配；
        - **由内建 `walk` 原语生成的工作栈遍（Built-in `walk` Explicit Workstack）**：凡遍历未排序树或图（如 Parser、Unification、支配边界），不再各处手写 `{ phase, node }` 帧数组与循环，而是统一使用语言内建 `walk({ state, node, context, local }, { step, limit? })` 原语；编译器在分析器阶段直接降低为单一扁平 `values` 栈 + 帧 `base` 偏移零拷贝切片的 `Iteration` IR，既保留前/后序清晰语义，又 100% 满足静态无环与栈深有界契约。

---

### S4.（替代单文件多函数）分形目录共享契约投影 + `genz` 全局 DAG 跨文件自动内联与 SROA

- **痛点回顾**：严守“一文件一函数 + 240 行上限”时，若将一个 300 行算法拆成 4 个 `.zx` 文件，会产生重复的 `Input`/`Output` 类型声明、临时参数打包对象分配，以及函数调用开销。
- **现有规范下的更优解**：
    1. **源码层：用“同名分形子目录 + 单一 `model.zx` `Pick`/`Omit`/`&` 投影 + `->` 管道”消除契约重复**：
       严格按 `AGENTS.md` 5.1/5.2 规范，同一算法族共享同目录下的 `model.zx`，各原子步骤 `.zx` 直接写 `export type Input = Context.Pick("tokens", "cursor")` 或元组 `[Tree, u32]`，严禁手抄重复字段；主步骤用现有 `->` 线性管道串联 ≥3 步纯转换，代码紧凑且每步职责一目了然；
    2. **编译器层：`genz` 跨文件全自动内联 + 聚合标量替换（Whole-DAG Inlining & SROA）**：
       这正是“全局无环（DAG）+ 一文件一函数”最大的隐藏红利——因为不存在任何递归环，**整张跨文件调用图是有限偏序 DAG**！`genz` 可按拓扑序自底向上精确计算每个 `.zx` 函数的 AST 成本与全局被调用次数：
        - 对所有单点调用函数（`call_count == 1`，即因 240 行限制而拆出去的子步骤！）及短小纯函数，**100% 自动跨文件内联**进主调函数；
        - 紧接着执行 **SROA（Scalar Replacement of Aggregates）**，把为了满足单 `in` 参数规则而临时构造的 `{ tokens, cursor, depth }` 包装对象直接拆解为独立的 Zig 局部寄存器变量！
        - 最终效果：源码层完美保持“一文件一公开函数”（短 helper 留在所属文件内以私有纯函数表达，与跨文件 DAG 自动内联并存）的极简规范与 AI 局部可编辑性，生成的机器码则等同于手写在一个大函数内的紧凑原生代码，**零拆分性能税**。

---

### S5.（替代泛型与 `distinct` 语法）单标量包装类型透明拆箱 + 数据导向“驻留 ID + 密集切片”范式

- **痛点回顾**：不允许自定义泛型和 `distinct` 关键字时，裸 `u32` ID（`ExprId` / `TypeId` / `SymbolId`）容易传错参数；各模块反复手搓平行数组哈希表。
- **现有规范下的更优解**：
    1. **`genz` 单字段结构透明拆箱（Zero-Cost Single-Field Wrapper）**：
       无需新增 `distinct` 语法！在现有 ZX 中，`export type ExprId = { id: u32 }` 与 `export type TypeId = { id: u32 }` 本来就是两个互不兼容的合法类型（具备名义来源检查）。只需在 `genz` 类型降低层加一条优化规则：**凡仅含单个标量字段的对象或单元素元组，在生成的 Zig ABI 与局部变量中直接透明拆箱为该底层标量（`u32`），零堆分配、零指针包装**。零语法改动即可免费获得强类型 ID 防串号能力！
    2. **用“标准纯值驻留池（Interning）+ 原生密集列表 `T[]`”替代通用泛型 `Map<K, V>`**：
       现代高性能编译器（如 Zig `InternPool`、Carbon `SemIR`）的最佳实践恰恰不是到处套泛型 `HashMap<K, V>`，而是**数据导向设计（DOD）**：
        - 全仓统一沉淀并极致打磨**两套标准纯值索引表模块**（位于内部基础包，纯值进出、唯一性原地扩容）：`BytesIndex`（将任意字节串/标识符驻留为连续稠密的 `u32` 编号）与 `U64Map`（稀疏键值到 `u32` 行号的映射，用于类型结构哈希去重与缓存查找）；
        - 一旦名称和复合结构被驻留为连续 `0 .. N` 的索引，编译器中所有的符号属性、类型定义、作用域绑定、唯一性状态全部直接使用原生 `T[]` 密集数组按索引 $O(1)$ 读写——无需任何泛型语法，内存更紧凑、无哈希冲突开销，且天然适配序列序列化。

---

### S6. `std:bytes` / `std:string` 纯值向量化查找与单次预分配拼接（严守 `std` 零句柄红线）

- **合规性**：`packages/std` 保持 `opaque = 0`、`mutable_opaque = 0`，全部接口均为纯值输入 → 纯值输出。
- **方案设计**：补齐 `bytes.indexOfByte`、`bytes.indexOfAny`、`bytes.spanAsciiWhitespace`（底层直连 SIMD 向量化扫描，返回纯 `u64?` 偏移）、定宽小端纯值读取 `bytes.readU32Le` / `readU64Le`，以及单次预统计总长度再分配拷贝的 `string.concatAll(parts: string[]): string` / `bytes.concatAll(chunks: u8[][]): u8[]`，消除逐字节扫描与打印阶段的多次扩容复制。

---

### S7. 基于现有有限错误集的受检早退传播简写

- **合规性**：严格建立在现有 `try` 与有限错误集契约（`IR契约.md`）之上，无异常控制流、无栈展开。
- **方案设计**：在现有 `const [err, res] = try expr` 基础上，为错误集兼容的调用链提供显式受检早退简写，静态求并错误集并直译为 Zig `try`，减少深层校验模块中重复的 `if (err != null)` 样板行数。

---

### S8.（替代新增 `<Port>` 标签与改 `<Loop>` 语法）RX `<Loop>` 循环不变字段自动外提 + 现有 20 标签批量流水线范式

- **痛点回顾**：RX 固定 20 个标签不可新增 `<Port>`，且 RX `<Loop on={...}><Call /></Loop>` 要求状态输入输出同型，若状态中包含只读大表（如 `TypeTable`、源码目录），表面上每轮都在重新组装整个状态对象；同时文件/子进程 I/O 若处理不当容易滑向 `<Store>` 伪回调。
- **现有规范下的更优解**：
    1. **`rx_analysis` + `genz` 自动执行“RX `<Loop>` 循环不变字段外提（Loop-Invariant Field Hoisting）”**：
       源码完全保持现有 `<Loop on={$in.running}><Call module="step" /></Loop>` 写法不变！编译器在分析阶段静态检查 `step` 输出对象的每个顶层字段来源：凡是直接原样透传自 `$in.<field>` 且无任何分支改写的只读上下文字段（例如 `types`、`sources`、`options`），`genz` 在生成 Zig 循环时**自动将其剥离出循环可变状态结构体，提升为循环外的只读常量借用**！源码零新标签、契约 100% 显式自包含，而运行期循环状态瘦身为仅剩两三个可变游标字段！
    2. **用现有标签的“三段式批量编排（Collect → Pure Batch → Commit/IO）”彻底取代 `<Store>` 伪 RPC**：
       不引入任何新标签，严格使用现有的 `<Module>`、`<Call>`、`<If>`、`<Switch>`、`<Loop>`、`<Parallel>` 与 `std:*`：
        - **阶段 1（I/O 收集）**：在 RX 中通过 `<Parallel>` 或批量 `<Call fn="read_sources">`（内部直接调用合法的 `std:fs`）一次性读入源码与元数据快照，产出纯不可变数据视图；
        - **阶段 2（纯核编译）**：整条 `Lex -> Parse -> Infer -> Analyze -> Uniqueness -> Lower -> Print` 全程作为**零 `<Store>`、零 I/O** 的纯值数据流运行（跨请求缓存命中查询在入口处一次性快照读入 `$in`）；
        - **阶段 3（结果提交）**：纯核返回完整的 `{ outputs: GeneratedFile[], cache_updates: CacheEntry[] }` 纯值结果，末尾由单个授权 `setter={[$store.cache.entries]}` 一次性发布内存缓存，并由 `std:fs` 批量落盘产物。
          这套架构完全构建在现有 20 个 RX 标签之上，却能一次性消灭全仓 95% 以上的内部 `.store.rx` 与全部手写 Zig `commit` 操作码跳板！

---

## 四、四阶段落地路线图与验收硬指标

| 阶段                                             | 核心目标                               | 关键实施动作                                                                                                                                                                                                                                                                                                                                        | 阶段收口硬指标                                                                                      |
| :----------------------------------------------- | :------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------- |
| **Phase 1：门禁止血与热路径去噪**（1–2 波）      | 切断伪 Store 蔓延，拔除低级性能退化    | 1. 升级 `audit_wave.py`（取消 `+1,500` 行下限；新增 `commit`、内部 `.store.rx`、操作码 `switch`、`entries.zig` 四项零新增硬阻断）；<br>2. 清除 `modules.zig` `runWorker` 循环内 `worker.zx` 调用与 `evaluate.zig` 逐表达式 `ArenaAllocator`；<br>3. 修复父管道 `EOF` 监听与空闲超时，恢复受控 `--serve`。                                           | 新增伪 Store = `0`；冷生成 CPU 下降 `15%+`；日常热生成回归亚秒级                                    |
| **Phase 2：`genz` 消税优化与纯值原语**（3–5 波） | 在现有语法下消除不可变与单函数拆分开销 | 1. 在 `genz` 落地 **S4（跨文件 DAG 自动内联 + SROA）**、**S5（单标量字段包装透明拆箱）**、**S8（RX `<Loop>` 不变字段自动外提）** 与 **P6（`<= 32B` 小复合值/二元组寄存器拆箱）**；<br>2. 补齐 **S1（带载荷 `union` + 穷尽 `match`）**、**S2（`loop.next` 深层路径降级 + 跨调用原地状态线程化）** 与 **S6（`std:bytes` SIMD 查找与 `concatAll`）**。 | 单文件函数拆分零额外分配；二元组指针装箱清零；循环大上下文零重复拷贝                                |
| **Phase 3：紧凑 5 数组 IR 与单轨收口**（5–8 波） | 重塑底座局部性，清空全部双轨 Seed      | 1. 用 **5 数组紧凑 IR（P1）** 替换 76 列 `Expressions`，打磨标准纯值 `BytesIndex` 驻留池（S5）；<br>2. 改造 `uniqueness` 为稀疏 Worklist（P4），打通生成文本零拷贝共享与阶段 AST Arena 立即回收（P3）；<br>3. 独立封存只读引导快照，**一次性 `git rm` 全部 265 个 `*seed*.zig`（A4）**。                                                            | `Expressions` 列数 `76 → 5`；`*seed*.zig` = `0`；冷生成峰值 RSS `<= 550 MiB`                        |
| **Phase 4：三段式纯流收敛与真自举完结**（收官）  | 清退百余个伪 Store，打通分片类型缓存   | 1. 按 **S8 三段式批量数据流 + S3 双模无环遍历** 清退非 CLI `.store.rx`（`102 → <= 5`）与 75+ 处宿主 `commit` 跳板，完成 `analyzer` / `parser` 收口；<br>2. 将 `entries.zig` 聚拢至 `<= 25` 个子系统门面（A3），落地 `types.zig` 按类型簇哈希分片（P5）；<br>3. 执行全清缓存 `seed -> stage1 -> stage2 -> stage3` 终局验收。                         | 非 CLI `.store.rx <= 5`；生成入口 `<= 25`；冷 `main` CPU `< 6.5s`；单模块改动分区缓存命中率 `> 95%` |

---

## 五、总结

在完全不突破 zray 语言宪法的前提下，这套方案将原本压在源码编写者身上的摩擦，精准转移给了**编译器后端静态分析（`genz` 跨文件 DAG 内联、SROA、单字段透明拆箱、`<Loop>` 不变字段外提、跨调用状态原地复用）**与**数据导向底座（紧凑 5 数组 IR、字符串驻留池 + 密集数组、三段式无 Store 纯核流水线）**。最终既能守住 RX/ZX 极简、纯粹、可证明的语言本色，又能让自举编译器兼具清晰可读的架构与一流的原生运行性能。
