# zray / RX / ZX 迁移阻力诊断报告

本文档归档关于“为什么自举与标准库迁移中 AI 频繁写错代码、`genz`/`compiler` 频繁报障、剩余 Zig 难以直接翻译”的完整诊断结论，并附上仓库实证依据与整改去向。

---

## 1. 发现原话全文归档

以下为诊断回复全文原话归档：

直接说结论：**两边都有问题，而且互相放大，大约五五开**——一方面 `genz` 和 `compiler` 在复杂场景下确实还在边迁边补洞；另一方面，`zray` 不是真的“藏了太多高级语法”，而是**文档严重过时且自带错误示例、表面像 TypeScript 底层规矩却极严、报错信息又缺线索甚至指错路**，导致 AI 几乎不可能一次写对。

结合仓库里的实际情况，问题主要集中在四个层面：

---

### 一、为什么 AI 经常写不对代码？（文档失真 + 暗规矩多 + 报错误导）

1. **官方文档不仅落后，里面还留着大量“直接编不过”的错例**
    - 最近密集加进来的新能力（`throw`、位运算与回绕运算、`Vec<T, N>`、可写局部数组 `Array.withCapacity`、十六进制和顶层常量数组、原子/内存页/C 导出等），在 [编码约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/编码约定.md)、[验证与交付.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/验证与交付.md) 和 [zx_design_doc.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_design_doc.md) 里几乎全是空白。
    - 更坑的是文档里有不少**和编译器相反的写法**：
        - [zx_design_doc.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_design_doc.md#L169) 写着“语句用分号 `;` 结束”，但解析器 [end.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/parser/body/grammar/end.zx#L13-L25) 明确禁止分号。
        - [编码约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/编码约定.md#L187-L197) 用单引号写字符串和 `import` 路径，但词法器把单引号严格当成单字节 ASCII 字符，写了直接报错。
        - 多个文档还在教早已删除的 `<Store>` 和 `{ store }` 写法。
    - 就连刚写不久的设计方案也和实际实现不一致：比如 [zx_simd_json_plan.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_simd_json_plan.md#L82-L98) 里写的是 `Array.withCapacity<T>(cap)`、`Vec<T, N>.splat(v)`、`reduceOr(v)`，但编译器实际上禁止函数调用带 `<T>`，必须写 `const buf: u8[] = Array.withCapacity(cap)`、`const v: Vec<u8, 16> = Vec.splat(0)`，而 `v.reduceOr` 是无括号的属性。AI 照着方案抄就会挂。

2. **表面长得像 TypeScript，底下限制比 Zig 还细碎**
    - **类型与运算**：只有 11 种基础标量（没有 `usize`/`isize`/`i8`/`i16`/`u128`），没有 `as` 强转；`u8[] == u8[]` 不能直接判等；移位右操作数必须是无符号数；位运算与加减乘除或逻辑运算混写必须加括号；双引号字符串不支持 `\x00`、`\0` 等常见转义。
    - **控制流与可写状态**：`throw` 不能写在 `loop`、`walk` 里（之前迁压缩库时 AI 一次在 7 个文件里踩坑，只能改成循环里记错误状态、出循环再抛）；局部可写数组 `buf[i] = v` 不能直接改外层变量，必须把 `buf` 放进 `loop` 的状态参数里改；私有辅助函数必须写在主函数之后、不能是 0 参数、也不能互相递归。
    - **集合 API 返回值不统一**：`.with`、`.slice`、`.appendAssumeCapacity` 直接返回新数组，而 `.push`、`.filter`、`.map`、`.sort` 返回 `[数组, 副产品]` 二元组，极容易混用。
    - **代码检查把很多常规写法当成硬错误拦下**：`x == 0`、`x != null`、`xs.length == 0`、`b == 65`、`if (a && b && c)`、多行三元表达式、用 `[0]` 取集合返回元组，都会直接判错，必须改写成 `.isZero`、`.isNotNull`、`.isEmpty`、`'A'`、`.value` 等专属风格。AI 就算写出了语法全对的代码，也要因为这些规则来回改。

3. **报错信息缺上下文，甚至会主动把 AI 带沟里**
    - 报错只打一行 `路径:行:列`，不展示源码片段；很多类型报错（比如 [coerce.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx#L92)、[conform.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/objects/conform.zx#L125-L157)、[field.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/field.zx#L162)）只说“类型不匹配”“缺必填字段”“未知字段”，不打印期望类型、实际类型或具体字段名；部分语法错误只输出一个孤零零的符号（如 `syntax: (`、`syntax: default`）。
    - 更致命的是，所有权冲突提示 [format.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/loop_copy/format.zx#L89-L97) 的 5 个分支和语句报错 [statement.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/parser/body/grammar/statement.zx#L108-L109) 至今还在建议 AI “把共享状态挪到 `<Store>` 里”——而 `<Store>` 早就被禁用了。
    - 可写数组不满足唯一所有权时，[assume_capacity.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/collections/workflow/assume_capacity.zx#L61-L68) 是在生成的 Zig 代码里直接炸出底层编译错误，不指向原本的 ZX 行号，AI 排查成本很高。

---

### 二、`genz` 和 `compiler` 本身也确实还不完善

最近这批标准库和底层模块迁移里，几乎每碰一个复杂模块都会撞出编译器或代码生成器的真实缺陷：

- **所有权与唯一性分析边界漏网频繁**：
    - 迁 `std:bytes` 用上 SIMD 向量后，因为 [return_only_types.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/uniqueness/return_only_types.zx) 漏处理了向量类型，导致调用方全报假的所有权冲突。
    - 函数里提前 `throw` 曾把返回值的唯一性直接清零，引发大量误报和多余拷贝。
    - [qualify.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx) 递归版在调试构建下单个栈帧吃到 128 KB 导致栈溢出；改成迭代版后又一度引发位图测试死循环并吃掉 4.7 GB 内存。
    - 路径追踪 [trace.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/uniqueness/sites/trace.zx) 曾因多分支指数展开，仅新增 150 行多列表循环代码就把编译内存峰值顶高了 55 MB（改成归约后才压回去）。
- **性能与底层代码生成要不断给 `genz` 补课**：
    - 迁压缩库时，因为 `genz` 跨函数追踪不到堆内存来源，热循环里冒出 67 处整块数组复制，补齐跨函数堆来源分析后才降到 7 处（热路径清零）。
    - 迁浮点格式化时一口气修了 4 个结构体拆箱/借用判断，吞吐才提升 4.7 倍。
    - 几乎每次迁 SIMD/解析器，都发现越界检查消除（BCE）漏掉左移、减法、别名穿透、常数缩放乘法等规则，导致循环里残留大量多余的越界判断。
    - 还频繁遇到代码生成体积和底层编译器小坑（比如大结构体错误返回曾生成 836 KB 全零常量表；借用字段多生成了一行丢弃语句被 Zig 0.17 拒编）。
- **自编译延迟暴露问题**：
    - 新改的编译器或标准库逻辑，第一轮是用旧版本编译器编译的，很多问题不会当场触发，要等到拿新编出来的编译器再去编整个项目时才会集中炸出来（例如最近一次标准库集中切换时，3 个主要缺陷全是在自编译第二轮才暴露的）。而且每次补了新语法，也得等编译器换完底座，编译器自己才能用上。

---

### 三、剩下的 Zig 还碰到了语言能力的硬边界

目前仓库里已经迁出约 **88 万行** RX/ZX 代码，编译器纯业务部分其实大多已经迁完；剩下约 **8.9 万行**生产 Zig（外加约 7,600 行构建代码）之所以动起来特别费劲，不只是 bug，而是有些底层能力 ZX 目前确实还没法表达：

- **没有用户泛型、编译期类型反射和自定义内存分配器**：剩下 327 个生产 Zig 文件里，有 264 个在直接管理自定义内存池/分配器、211 个用到了编译期类型反射、186 个用到了编译期计算，而 ZX 目前都还不支持。
- **系统底层原语还不够完整**：虽然刚加了原子类型、对齐切片和内存页，但目前对齐切片和内存页都是只读的，没法原地写入或按指针偏移切块，也没有栈上定长数组 `[N]T`、结构体缓存行对齐、线程和互斥锁，所以底层内存池、并行调度器和 1.5 万多行的网络事件反应器都还没法直接翻译。
- **C 接口只做了导出、没做导入**，也还不支持输出指针和 C 回调，因此 Node 插件层和直接调操作系统底层接口（`kqueue`/`epoll`/`io_uring` 等）暂时写不了。
- **用纯 ZX 直接实现能力模块和 Hook** 也还在推进中，这正是文件、网络、进程等标准库还在排队的原因。

---

### 如果想明显减少后续踩坑，最划算的三个动作

1. **先把 AI 参考的语法手册一次性洗干净**：删掉 [编码约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/编码约定.md) 和 [zx_design_doc.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_design_doc.md) 里过时的 `<Store>`、分号、单引号示例，把当前真正有效的语法（`Vec`、可写缓冲、`throw`、`loop` 更新规则、集合返回值区别）和会直接报错的风格规则浓缩成一份单一准绳。
2. **修掉最误导人的几类编译器报错**：把还在提 `<Store>` 的提示全部改掉，给类型不匹配/缺字段加上“期望 vs 实际”和字段名，把可写数组的底层编译报错前移到带 ZX 行号的诊断里。
3. **遇到系统能力缺口先补编译器/语言原语，再迁对应模块**：避免 AI 在语言表达不了的地方硬绕、写出歪招后再大面积返工。

如果你想，我们可以先挑其中一个方向（比如先把“误导性报错 + 语法文档失真”梳理出一份修复清单）来动手解决。

---

## 2. 仓库实证依据汇总

### (a) 文档漂移与错例对照表

| 文档与位置                                                       | 文档误导/过时内容                                                                                                                              | 编译器/工具链实际规则（实证路径）                                                                                                                 |
| :--------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------ |
| [编码约定.md](../packages/skills/rx/编码约定.md)（187–197 行等） | 使用单引号书写字符串与 `import` 路径；缺失 `throw`、位运算、`Vec<T, N>`、`Array.withCapacity`、`export const` 数组、原子/内存页/C 导出等新语法 | 词法器将单引号严格限定为单字节 ASCII 字符，字符串与导入路径必须用双引号                                                                           |
| [验证与交付.md](../packages/skills/rx/验证与交付.md)             | 缺失近期新增语言能力及新 `zxc lint` 阻断规则说明                                                                                               | 应与当前 `zxc` 语法、诊断及检查规则保持同步                                                                                                       |
| [消除循环依赖.md](../packages/skills/rx/消除循环依赖.md)         | 保留旧阶段协作/示例假设                                                                                                                        | 需与当前 RX 无环编排及模块依赖方向一致                                                                                                            |
| [zx_design_doc.md](zx_design_doc.md)（169 行等）                 | 声称“语句用分号 `;` 结束”；保留旧 `<Store>` / `{ store }` 示例；缺少新语言特性                                                                 | [end.zx](../packages/compiler/src/zx/frontend/parser/body/grammar/end.zx) 明确禁止语句末尾分号；`<Store>` 已退役，由 `<State>` 与 Hooks 替代      |
| [rx_design_doc.md](rx_design_doc.md)                             | 残留旧约定描述，与最新 `State`/Hooks 及校验策略存在漂移                                                                                        | 需与 [RX开发约定.md](../rules/RX开发约定.md) 和当前编译器保持一致                                                                                 |
| [zx_simd_json_plan.md](zx_simd_json_plan.md)（82–98 行）         | 写作 `Array.withCapacity<T>(cap)`、`Vec<T, N>.splat(v)`、`reduceOr(v)`                                                                         | 编译器禁止函数调用带 `<T>`；须写 `const buf: u8[] = Array.withCapacity(cap)`、`const v: Vec<u8, 16> = Vec.splat(0)`，且 `v.reduceOr` 为无括号属性 |
| [zx_fs2_system_cabi_plan.md](zx_fs2_system_cabi_plan.md)         | 方案写法与最终落地 API 细节存在差异，且部分底层能力（如只读 `AlignedSlice`/`PageRegion`、无 `extern "c"` 导入）边界未醒目标注                  | 须标注已落地边界与缺失原语，避免迁移时误用不存在的写入/导入能力                                                                                   |

### (b) “表面像 TypeScript、底层极严”的认知陷阱与阻断式 `zxc lint` 规则

| 维度                       | 常见误写（TS/Zig 直觉）                                                                                          | 实际规则与约束                                                                                                                               |
| :------------------------- | :--------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------- |
| 词法与语法                 | 语句末尾 `;`、单引号字符串/路径、`as` 强转、`\x00`/`\0` 转义、多行 `(\n -expr)`                                  | 禁分号；单引号仅单字节 ASCII 字符；无 `as` 强转；双引号不支持 `\x00`/`\0`；注意跨行负号表达式歧义                                            |
| 标量与运算                 | 期望 `usize`/`isize`/`i8`/`i16`/`u128`；`u8[] == u8[]`；有符号移位右操作数；混写位运算与算术/逻辑运算不加括号    | 仅 11 种基础标量；`u8[]` 不能直接 `==`/`!=`；移位右操作数必须无符号；位运算与加减乘除/逻辑运算混写必须显式加括号                             |
| 控制流与可写状态           | 在 `loop`/`walk`/`cursor` 内直接 `throw`；循环外 `buf[i] = v` 原地修改；私有辅助函数写在主函数前、0 参数或互递归 | `throw` 禁用于 `loop`/`walk`/`cursor`；局部可写数组 `buf[i] = v` 仅限放进 `loop` 状态参数内修改；私有函数须位于主函数后、非 0 参数、无互递归 |
| 集合 API 返回值            | 统一假设返回新数组或统一解构                                                                                     | `.with`、`.slice`、`.appendAssumeCapacity` 直接返回新数组；`.push`、`.filter`、`.map`、`.sort` 返回 `[数组, 副产品]` 二元组                  |
| 阻断式 `zxc lint` 风格规则 | `x == 0`、`x != null`、`xs.length == 0`、`b == 65`、`if (a && b && c)`、多行三元表达式、用 `[0]` 取集合返回元组  | 强制改写为 `.isZero`、`.isNotNull`、`.isEmpty`、字符字面量 `'A'`、拆解嵌套逻辑条件、避免多行三元、使用具名字段 `.value` 等专属风格           |

### (c) 编译器与 `genz` 诊断盲点

| 类别                                     | 典型位置                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | 问题表现                                                                                                                                                         |
| :--------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 缺少源码上下文                           | [output_issue.zx](../packages/cli/src/cli/compilation/output_issue.zx)、[diagnostic.zx](../packages/cli/src/cli/rx/checking/diagnostic.zx)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | 仅输出单行 `路径:行:列`，缺少源码行切片与 `^` 下划线指示符                                                                                                       |
| 诊断缺少关键类型/字段/数量               | [coerce.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx)、[binary.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx)、[conform.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/objects/conform.zx)、[field.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/projections/field.zx)、[atomic_target.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/atomic_target.zx)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | 仅报“类型不匹配”“缺必填字段”“未知字段”“参数个数不符”，不打印期望类型、实际类型、字段名或数量                                                                     |
| 残留过时 `<Store>` / `Store setter` 提示 | [format.zx](../packages/genz/src/analysis/loop_copy/format.zx)（L89–L97 全部 5 处分支）、[statement.zx](../packages/compiler/src/zx/frontend/parser/body/grammar/statement.zx)（L109）、[parse_params.zx](../packages/compiler/src/zx/frontend/parser/program/private/parse_params.zx)（L124, L139）、[write_slot.zx](../packages/compiler/src/zx/analysis/analyzer/stores/write_slot.zx)、[authorize.zx](../packages/compiler/src/zx/analysis/analyzer/stores/authorize.zx)、[request.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/cursor/request.zx)、[next.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/next.zx)、[enter.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx)、[store_issue.zx](../packages/compiler/src/zx/analysis/semantic/resolving/batch/store_issue.zx)、[issue.zx](../packages/compiler/src/rx/analysis/call/issue.zx)、[workflow/const.zx](../packages/compiler/src/rx/analysis/project/mixed/body/workflow/const.zx)、[mixed/zx.zig](../packages/compiler/src/rx/analysis/project/mixed/zx.zig)、[signatures.zig](../packages/compiler/src/rx/analysis/project/signatures.zig) | 报错文案仍引用已退役的 `<Store>` / `Store setter`，主动将修复方向引向非法语法                                                                                    |
| 语法错误仅报裸符号                       | [expect.zx](../packages/compiler/src/zx/frontend/parser/body/state/expect.zx) 及调用方 [selection.zx](../packages/compiler/src/zx/frontend/parser/body/grammar/selection.zx)、[update.zx](../packages/compiler/src/zx/frontend/parser/body/grammar/update.zx)、[match.zx](../packages/compiler/src/zx/frontend/parser/expressions/grammar/match.zx)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | 部分分支仅输出孤立符号（如 `syntax: (`、`syntax: default`），缺少 `"expected ..."` 上下文                                                                        |
| 可写缓冲失败退化为裸 Zig 错误            | [assume_capacity.zx](../packages/genz/src/analysis/collections/workflow/assume_capacity.zx)（L57–L68）                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | 在生成 Zig 中发射 `F.CompileError`（`error[ownership-conflict]: expected unique list storage`），丢失原始 ZX `path:line:col` 且未区分“未预分配”与“共享/借用冲突” |
| 误导性常量/RX 策略文案                   | [constants/const.zx](../packages/compiler/src/zx/analysis/constants/const.zx)、[policy_issue.zx](../packages/compiler/src/rx/analysis/expression/parse_attr/policy_issue.zx)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | 部分 `export const` 初始化与 RX 属性策略错误文案过于泛化，难以直接对应修改方法                                                                                   |

### (d) `genz` 与 `compiler` 高频故障模式

| 故障类别                        | 实证模块/案例                                                                                                                                                                                                                                                                                               | 影响与教训                                                 |
| :------------------------------ | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------- |
| 唯一性分析漏处理新类型/控制流   | [return_only_types.zx](../packages/genz/src/analysis/uniqueness/return_only_types.zx) 漏 `Kind.Vector`；早期 `throw`/`ErrorValue` 导致返回值唯一性清零                                                                                                                                                      | 迁入 SIMD 或提前错误返回后触发大面积假所有权冲突与多余拷贝 |
| 分析算法栈深与复杂度爆炸        | [qualify.zx](../packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx) 递归版 Debug 单栈帧 128 KB 栈溢出，改迭代初期曾触发 `standard-bitset` 死循环与 4.7 GB OOM；[trace.zx](../packages/genz/src/analysis/uniqueness/sites/trace.zx) 多分支 DFS 指数展开致编译峰值 +55 MB（改拓扑归约后回落） | 新增 `std` 或复杂循环代码易踩出分析器非线性的时间/内存退化 |
| 跨函数堆来源与 SROA/ABI 漏项    | `std:compress` 迁移时热循环出现 67 处 `duplicate(` 整块复制，补齐跨函数堆来源分析后降至 7 处（热路径清零）；`std:float/codec` 修复 4 处结构体拆箱/借用判断后吞吐提升 4.7×                                                                                                                                   | `genz` 通用优化能力尚需随复杂模块持续补课                  |
| 越界检查消除（BCE）规则缺口     | SIMD/解析器迁移多次暴露左移、减法、别名穿透、常数缩放乘法等规则缺失                                                                                                                                                                                                                                         | 热循环残留冗余边界检查，拉低相对手写 Zig 的吞吐            |
| 代码生成体积与 Zig 版本兼容问题 | 大结构体错误返回曾生成 836 KB 全零常量表（`error_return_frames.zx` 收口 -942 KB `.rodata`）；借用字段多余丢弃语句被 Zig 0.17 拒编（`borrowed_field.zx`）                                                                                                                                                    | 生成代码质量与底层 Zig 版本细节需持续守卫                  |
| 自编译延迟暴露                  | 新修改第一轮由旧 `stage0` 编译通过，待新产物自编译第二轮才集中暴露（例如标准库集中切换时 3 个主要缺陷全在第二轮触发）                                                                                                                                                                                       | 依赖 `stage0` 晋升窗口，且新语法无法立即反哺编译器自身     |

### (e) 剩余 Zig 定量盘点

- **已完成迁移规模**：约 **880,492 行** RX/ZX 代码（2,083 个 `.rx` + 12,148 个 `.zx` + 27 个 `.state.zx`）。
- **剩余受跟踪非测试 Zig 规模**：
    - 生产 `src`：**327 个文件 / 89,018 行**
    - 构建 `build`：**60 个文件 / 7,607 行**
- **语言硬边界特征分布（327 个生产 Zig 文件内）**：
    - 直接管理自定义分配器 / `ArenaAllocator`：**264 / 327**（约 80.7%）
    - 使用编译期类型反射（`@typeInfo` / `@field`）：**211 / 327**（约 64.5%）
    - 使用 `comptime` 编译期计算：**186 / 327**（约 56.9%）
    - 使用 `anytype` 泛型参数：**150 / 327**（约 45.9%）
- **难点集中区域**：`packages/std` 剩余系统/IO/网络/密码学宿主绑定与反应器（其中网关事件反应器超过 1.5 万行）、`packages/core` 底座（`memory/arena.zig`、`parallel.zig`）、`packages/napi` C-ABI 互操作层（约 685 行）以及构建编排脚本（约 7.6kL）。

---

## 3. 整改落实去向

| 问题分类                                                                                                        | 落实去向                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 当前状态   |
| :-------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :--------- |
| 文档漂移、错例与缺少速查准绳                                                                                    | 直接修订 [README.md](../packages/skills/README.md)、[编码约定.md](../packages/skills/rx/编码约定.md)、[验证与交付.md](../packages/skills/rx/验证与交付.md)、[消除循环依赖.md](../packages/skills/rx/消除循环依赖.md)、[RX开发约定.md](../rules/RX开发约定.md)、[zx_design_doc.md](zx_design_doc.md)、[rx_design_doc.md](rx_design_doc.md)、[zx_simd_json_plan.md](zx_simd_json_plan.md)、[zx_fs2_system_cabi_plan.md](zx_fs2_system_cabi_plan.md)，并配合并行文档轨道新增 `packages/skills/rx/语法与检查速查.md` | 文档整顿中 |
| 过时 `<Store>` 诊断文案残留                                                                                     | 排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-1`                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 待实施     |
| 类型/字段/参数数量/裸符号/常量与 RX 策略诊断缺失                                                                | 排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-2`                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 待实施     |
| CLI 报错缺少源码切片与 `^` 定位                                                                                 | 排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-3`                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 待实施     |
| `assume_capacity.zx` 裸 Zig `@compileError`                                                                     | 排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-4`                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 待实施     |
| 文档代码示例再次失真漂移                                                                                        | 排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-5`（文档编译防漂移回归测试）                                                                                                                                                                                                                                                                                                                                                                                                                               | 待实施     |
| `genz`/`compiler` 脆弱点（漏处理新类型、唯一性/栈帧/内存退化）                                                  | 排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-6`                                                                                                                                                                                                                                                                                                                                                                                                                                                         | 待实施     |
| 缺失语言/编译器系统能力（`std:sys/*` 闭环、可写内存/并发、C-ABI 导入、静态泛型/回调、局部区域、人体工学小特性） | 汇总为 [zx_missing_features_proposal.md](zx_missing_features_proposal.md) `M1..6`，并同步登记至 [todos_self_hosted.md](todos_self_hosted.md)                                                                                                                                                                                                                                                                                                                                                                     | 待用户确认 |

---

## 4. 深度源码核查纠偏（推翻浅层误判，还原真实瓶颈）

本节记录针对第 1–3 节初步诊断的逐项源码深挖复核结果，推翻按文件粗计数与局部表面现象得出的浅层判断，保留经实证核验的真实代码瓶颈与修复边界。

### 纠偏 1：`packages/napi` 归属与 `"c:"` 互操作现状

- **`packages/napi` 并非整体受阻于“缺少 C 导入”**：
    - `packages/napi/src/{root,read,write,value}.zig`（336 行）是**全仓零引用的废弃死代码**，早已被纯 ZX/RX 的 `packages/genz/src/analysis/host/node/napi/` 编译期静态生成取代；
    - `packages/napi/src/declarations.zig`（159 行）是纯 IR → `.d.ts` 渲染器，**今天无需任何新语言特性即可迁入纯 ZX**；
    - 仅 `packages/napi/src/api.zig`（185 行）是嵌入生成 `.node` 插件的目标运行胶水。
- **`"c:"` 互操作已内置半套管线，而非空白**：
    - `zxc` **已经内置了半套 `"c:"` 协议 + `zig translate-c` 头文件翻译管线**（`packages/compiler/src/zx/modules/specifier/check.zx`、`packages/cli/src/cli/rx/execution/backend/modules/translate.rx`、`packages/genz/src/analysis/host/bindings/c_adapter.zx`、`packages/genz/src/analysis/host/library/translate.zx`）；
    - `packages/cli/zig-pkg/aro` + `translate_c` 仅在 CLI 构建时翻译 `libyaml`，并非用于用户 `"c:"` 模块。
    - 真正缺少的是**端到端测试**，以及 `.d.zx` 对 **C 指针 / `out` 参数 / `[*:0]const u8` / C 回调** 与 **无头文件 `extern "c"` 符号导入**的表达能力。

### 纠偏 2：`211` 个 `@typeInfo` / `186` 个 `comptime` / `150` 个 `anytype` 与用户泛型杠杆

- 跨 10 包 386 份非测试 `.zig` 精确统计：共 **634 处 `@typeInfo`**、**1,079 处 `comptime`**、**647 处 `anytype`**。
- 其中 **73.4% `@typeInfo`（465/634）**、**35.3% `comptime`（381/1,079）** 及绝大多数 `anytype` 全是 **Zig↔ZX 过渡桥税**（`zx.facade` / `zx.columns` / `column_transfer` / `partition/bridge.zig`，151 文件 1,098 处），另 **12–15%** 是 Zig-only IR/AST 表包装；真正算法/框架反射仅占 **2.2%（14/634）**，集中在 Zig-only `dsl`（9）与已废弃的 `napi`（4）。
- `compiler` **已经内置纯 ZX 的调用图静态单态化引擎**（`packages/compiler/src/rx/analysis/context/plan_cap_clones.zx` `<Provider>` 克隆，当前仅 `validate_cap_provider.zx:78-99` 白名单锁死了 17 个 std 能力名）。
- **结论**：全套用户泛型 `<T>` 对剩余约 6.8 万行 `compiler` / `genz` / `cli` / `core` 几乎零杠杆；真正阻塞它们的是**动态数据并行批处理**（RX `<Parallel>` 仅支持编译期固定分支数，无法对动态切片 `items[]` 做 work-stealing 并行）与 **Zig 宿主状态机 / 跨请求缓存**。

### 纠偏 3：`264` 个分配器文件与 `genz` 自动内存池的真实机制

- 5 核心包 288 个触及分配器的 Zig 文件中，**76.8%（221/288）** 只是传递 `std.mem.Allocator`（118，ZX 已自动注入）、一次性作用域 arena（63），或 **~90% 的 `FixedBufferAllocator` / `BufferFirstAllocator` 仅包裹 Zig→ZX facade 调用**（40，宿主迁完即自动消失）。
- **严正撤回此前“放开 `placement_candidate.zx:53-60` 对非循环非状态函数启用 `zx_scratch_arena`”的草率方案**——实查源码发现该改动会导致 6 项严重问题：
    1. `64B header + 512B min_chunk = 576B` 在 bump 父分配器下无法释放，造成 **11.7× 内存放大泄漏**；
    2. 调用栈嵌套双层 arena；
    3. `program_needs_arena.zx` 漏发射 `zx.Arena` 导致编译失败；
    4. `lower_with_plan.rx:146` 在 `placement.sites` 非空时静默跳过 FMV SIMD 识别；
    5. `placement_call.zx` 仅看 `OutOfMemory` 错误集导致对不分配函数误建 arena；
    6. 破坏 `returns_test.zig:2149`。
- 实扫 `packages/cli` 全部 **1,741 份生成 Zig 文件**证实的真实漏洞：
    1. `zx_abi.zx.Arena` 已有 64B 对齐、1.5× 增长、`rewindRetainingCapacity()` 与原地 `resize`，缺的是 **`reset(limit)` 高水位大块释放** 与 **小栈快路径**；
    2. 526 个生成循环中仅 **24 个（4.5%）** 启用 `zx_iteration_arena`，**RX `<Loop>` 为 0%**，根因是 `placement_observes.zx:60-71` 将只读 IO 参数一律标为 `Use.Escape`，且 RX `<Loop>` 未将循环级 scratch 作为独立参数下传给单步调用体；
    3. 全仓真正跨请求 / 多 worker 持久缓存仅 **5 个文件**（`parse_cache.zig`、`resident/{files,state}.zig`、`generate_parser.zig`、`backends/zig/cache.zig`）。

### 纠偏 4：`core/utf8.zig`、`core/memory/arena.zig`、`std/gateway` 与 `FS-2b` 半成品缺陷

- `packages/core/src/utf8.zig`（173L）已在纯 ZX 中实现两遍（`packages/std/src/utf/validate_utf8.zx`、`packages/compiler/src/zx/frontend/lexer/utf8/validate.zx`）且生产代码未用，**零新特性即可直接清理**。
- `packages/std/src/gateway/`（15,770L）拆为三层：
    - **4,272L** 纯 OS 内核反应堆（`kqueue` / `io_uring` / `epoll` / `RIO` / `IOCP`），按平台无关红线应留 Zig；
    - **1,994L** 纯字节编解码器（`http1_parse` / `ws_codec` / `mqtt_codec` / `h2_hpack`），**今天无需新特性即可迁纯 ZX**；
    - **9,504L** 协议状态机与 PQC / TLS 引擎。
- `packages/core/src/memory/arena.zig`（315L）实现 Zig `std.mem.Allocator` 虚表与裸指针运算，强迁 ZX 违背安全红线；真正需要修的是 **`FS-2b` 已落地的 `AlignedSlice<T,A>` 和 `PageRegion` 目前降级为 100% 只读 `[]align(A) const T`**，无法写入任何字节。

### 纠偏 5：`std:sys/*` 真实进度、冗余绑定与精确缺口

- `FS-2d` 与 `FS-3a` 已完成，但 **`FS-3b` 当前为 0%**；
- `std:random`（37L）与 `std:log`（27L）**今天即可直迁**；
- `std:sys/compress`（51L）与 `std:sys/crypto.sha256` 重复了已纯 ZX 的 `std:compress` / `std:crypto`；
- `packages/std/src/sys/*.zig` 仍在底层 `@import` 旧 `src/{fs,http,child_process,process,time}/*.zig`；
- `std:sys/{io,process,http}` 存在明确的方法与错误码鸿沟：含 `readFile` `max_bytes` vs `max_bytes +| 1` 差 1 字节 bug、`fs` 缺 12+ 方法与细粒度错误码、`child_process` 缺完整 `stdout + stderr + env + batch`、`http` 缺 `{status, headers, body}` 与 `max_header_bytes`、缺 `request_context` 三钩子（`useRequest` / `useSignal` / `useDeadline`）以及整个 `std:os` 与流式 `blake3UpdateFile`。

### 纠偏 6：`DX-1` / `DX-4` / `DX-6`、`M6` 与 Lint 级别纠偏

- **`DX-4`**：在应用/库构建中，`loop_copy` 早已在代码生成前拦截 `AppendAssumeCapacity` 并报出 ZX `path:line:col`。真 bug 为：
    1. 对 `[1,2]` / `copy(xs)` 缺少 `MissingCapacity` 分类，误落 `SharedStorage` 并谎称“套一层 `copy()`”；
    2. 对空字面量 `[]`，`resolve.zx:122-126` 错给 `Knowledge.All`，编译放行但运行时崩（`cap == 0`）；
    3. 27 个测试文件（40 处）绕过 `verified_compile` 直接调 `genz.zx.emit`，且 `loop_copy` 与 `assume_capacity.zx` 存在 `buffered_flag` / `store_backed` / `!in.selected` 三处口径不一致。
- **`DX-1`**：首轮清理后全仓尚余 **37 处** `"Store"` 报错文案未清零。
- **`DX-6`**：实锤 `Kind.Atomic` / `Kind.AlignedSlice` / `Kind.PageRegion` 已在 `genz` 7 处分析文件（`state/{roots,has_list,small_value_table}.zx`、`state/borrowing/{collect,eligible_non_atomic,select,select_fixpoint}.zx`、`iteration/supported.zx`）悄然掉入 `_ =>` 默认分支。
- **`M6`**：
    - `M6-1` 不需伪造循环错误状态（`loop` / `walk` 早已直出 Zig `return error.*` + `guard/failure.zx`，只需表达式级 `Throw` `noreturn` 类型，且不混入 `cursor`）；
    - `M6-2` 声明顺序早已由 `pre_private.zx` + `zxc format` 支持，0 参数已完成 95%（仅 2 处 `c_extern` 门控）；
    - `M6-3` 须同步双词法器（状态机 + SIMD `compaction` `scan_string.zx` / `scan_literal.zx`）并修 `analyzer/expressions/string.zx` 未接 `InvalidUtf8` 崩溃隐患；
    - `M6-4` 浮点 `.toF32` 已存在，真缺 `<int>.toF32` / `.tryU64` / `.tryI32` / `.tryI64` / `.truncU*` / 浮点转整数；
    - `M6-5` 现成 `zx.mem.eql` 可直用（6 处改动含 IR 校验）。
- **Lint 级别**：常规 `zxc lint` 仅阻断语法风格与语法快捷规则；语义快捷规则（`b == 65`、`narrow_append`、线性搜索循环）在 `zxc check` 为 warning，仅单文件 `zxc lint --semantic` 升级为 error。
