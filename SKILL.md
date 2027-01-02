---
name: zray-language-guide
description: zray 语言（ZX 逻辑层 + RX 编排层）的完整设计理念、标准语法细则、所有权与零拷贝契约、全部内建属性与方法、RX 编排模式、State/Hooks、目录 Barrel 与 zxc lint 规范。所有编写、修改或审查 .zx/.rx 代码的智能体与 subagent 动手前直接通读本文件。
---

# zray 语言设计理念与标准用法全书

> **准确性基线**：本文全部语法、内建属性、方法签名与检查规则均与现行 `zxc` 编译器和 `zxc lint` 源码逐项核实。严禁凭 TypeScript、Rust 或 Zig 习惯猜测语法。
> **已彻底移除的旧语法（出现即报错，严禁使用）**：旧驼峰内建/扩展属性（如 `.isEmpty`、`.isNull`、`.toF64`、`.tryU32`）、`<Store>`、`.store.rx`、`$store`、`setter`、`b"..."` 字节串字面量、`function*` / `yield*`、`<Input>` / `<Output>`、`Module.in` / `Module.out`。

---

## 一、核心设计理念

### 1. 简单、单向的业务流程（一的法则）

zray 把程序围绕同一业务模块和公开接口清晰划分为两层（绝不拆成彼此割裂的 RX/ZX 两套库）：

- **RX（`.rx`）编排层**：显式表达业务处理阶段、数据依赖、执行顺序、条件分支、并行、循环短路、状态边界与效果汇合。顺着标签就能直接读出“先做什么、数据从哪来、在哪分叉、在哪改状态”。
- **ZX（`.zx`）计算层**：承载内聚的原子逻辑（计算、谓词、校验、集合变换、循环、树/DAG 遍历、生成器协议），默认纯值、无隐藏副作用，不在 ZX 里隐藏跨职责的阶段调度或大型总控。
- **严格单向依赖与无环（DAG）**：RX 可以调用其他 RX 和 ZX；**ZX 严禁导入、类型导入或再导出任何 RX**（源码、包别名与编译库保持同一方向）；模块依赖图严格无环（包含 `<If>`/`<Switch>` 条件分支和未使用的 `<Import>`）。
- **编排复用与防碎片原则**：
    - 禁止“RX 只套一层巨型 ZX 总控”的假编排；本身仅单原子转发时直接写 `<Module fn="./target" />`。
    - 禁止为了凑分层而把简单调用拆成 2–15 行的纯转发微文件。
    - 若复用整段 RX 必须靠堆叠模式开关、分支或中间状态，应先重整底层 ZX 职责，让各自 RX 直接调用共享 ZX；仅当流程、顺序与效果完全相同时才复用整段 RX。

### 2. Zero Runtime 与静态编译

- 所有 ZX/RX 特性（回调、管道 `->`、`loop`、`walk`、`Seq<T>`、`Cursor`、`<Provider>`、State hooks）均在编译期静态展开或单态化为普通 Zig 代码并静态链接。
- 不引入专用虚拟机、垃圾回收器、动态解释器或运行时闭包对象。

### 3. Zero Copy 与值语义所有权契约

- 开发者书写直观的不可变值逻辑，由编译器静态分析借用、独占所有权与原地扩容（`reserveExclusive`），并按最后使用点管理临时 arena 生命周期。
- 复合值默认共享或借用已有存储；不可变更新复用未改部分，不先整份复制再指望后端优化消除；标量普通传值。
- **显式 `copy(x)` 克制原则**：仅当逻辑上**确实需要旧值快照继续被后续读取**时，才使用前缀 `copy(x)`（无 `clone()`）。严禁在循环步进或栈帧操作里习惯性写 `copy(frames)` / `copy(state)`，否则会破坏原地更新并制造 GB 级拷贝炸弹。

### 4. 显式能力边界与平台无关性

- 没有内置全局副作用名。所有状态与环境能力必须显式导入并受编译期边界约束：
    - **共享内存状态**：用 `*.state.zx`（`createState`）定义，在 RX 模块用 `<State from="..." as="..." />` 声明能力边界，在 ZX 中经 `"std:state"` hooks（`useState`/`useSelector`/`useDispatch` 等）访问；状态仅存于应用内存（三纪元无锁快照 + 按 slice 增量回收），绝不自动落盘、序列化或重启恢复。
    - **环境 I/O 能力**：显式导入标准能力模块（如 `import fs from "std:fs"`、`import http from "std:http"`），支持在 RX 中用 `<Provider>` 静态单态化替换（便于测试与隔离）。
- **标准库平台无关红线**：zray 应用代码严禁区分操作系统平台。禁止导入任何分平台路径（无 `std:path/posix`、`std:path/win32`），也禁止要求调用方传入 `Platform`（`Posix`/`Windows`）枚举参数；平台差异统一收口在单一标准模块底层按编译目标自动处理（`std:os` 仅作只读目标信息查询保留）。

### 5. 写自然代码，禁越界逃生口子

- 写出清晰、自然、易读的 ZX/RX 代码，性能优化交由编译器与 `genz` 从第一性原理完成；严禁为绕开编译器短板把业务写成扭曲的规避代码。
- 严禁在 RX/ZX 或面向用户的标准库中新增四类越界写法：（1）原地裸内存写、底层原子或手动 arena 操作（`memory.write*`/`copyBytes`/`fill*`/`*Relaxed|Acquire|Release|Sequential`/`compareExchange*`/`waitU32`/`wake*`/`fetchAdd*`/`bytes.loadAtomic`/`selectAllocator`/`resetArena*`/`releaseArena`/`rewindScratchArena`，以及 RX `<Call fn="memory.*">`）；（2）面向应用开发者的 `std:*` 导出 `mutable_opaque` 或裸原子并发原语；（3）新增 `import ... from "zig:*"`（统一走 `std:*` 或纯 ZX）；（4）通过 `mutable_opaque` / `*_host` / `memory.write*` 修改外部内存的纯副作用 `void` 函数（须返回纯值或经 `<State>` + hooks 提交）。

---

## 二、ZX 完整标准语法与细则

### 2.1 文件类型、包入口、命名与结构顺序

- **合法源码后缀**：
    - `.zx`：普通计算、类型与小常量模块。
    - `.const.zx`：大型纯静态常量/查表模块，**豁免 360 行上限**，但仅允许导入、类型、枚举与常量声明，**禁止任何函数实现**（`zxc lint` 以 `error[const-file]` 强制校验）。
    - `.state.zx`：共享内存状态切片、选择器、动作与实体适配器定义。
    - `.listener.zx`：事件监听器定义。
    - `.d.zx`：底层原生接口声明（应用层一般不写）。
    - `.rx` / `.gateway.rx` / `.entry.rx`：RX 流程编排与网关/入口模块。
- **包清单 `pkg.yaml` 边界**：
    - 应用/可执行程序/服务使用 `entry`，**仅接受包内 `.rx` 文件（含 `.gateway.rx`）**；库包使用 `exports`（与 `entry` 互斥），编排模块直指 `.rx`，纯计算/类型/常量直指 `.zx`，无需空 `.rx` 包装。
    - **作用域包命名切换为 `~scope/pkg`**：全面替代旧 `@scope/pkg`；包名中严禁出现 `@`（`name` / `dependencies` / `dev_dependencies` / `zxc pkg init` 写 `@scope/name` 直接报错 `invalid package name; use lowercase name or ~scope/name`）；`workspace:` 依赖支持 `workspace:~`、`workspace:~1.2.0` 与 `workspace:~scope/b@^2.0.0`。
    - **可选包级 `prefixes` 路径别名**：支持在 `pkg.yaml` 顶层声明 `prefixes: { "@<name>": "<dir>" }`（key 匹配 `^@[a-zA-Z0-9_-]+$`，value 为相对当前包源码根的规范化包内目录路径）。
- **命名约定**：
    - 文件名统一小写 `snake_case`（仅 `labels/` 目录允许 `PascalCase`）。
    - 变量、参数、对象字段、常量：`snake_case`；函数名：`camelCase`；类型、枚举名、联合名与变体名：`PascalCase`。
- **`.zx` 文件标准结构顺序**（`zxc format` 自动校验并排序）：
    1. **Group 0 — 文件内局部前缀声明**（置于最顶部，与下方导入空一行）：`import prefix <name> from "<base>"`（按 `<name>` 字典序排列；`prefix` 为上下文关键字，普通默认导入 `import prefix from "./prefix"` 仍合法；严禁 `export prefix` 与 `import type prefix`）
    2. **值导入**（`import ... from "..."`，按以下 3 组及组内顺序排列；枚举与标签联合既是类型又是值，凡作为值/构造器/`match` 或 `switch` 分支/`.count` 使用时，必须直接用 `import { JsonValue } from "std:json"`，单条导入同时引入类型与值）：
        - **Group 1（内置与外部包）**：`std:*` → `zig:*` → `c:` → `<pkg>/...` 与 `~scope/pkg/...`
        - **Group 2（包内命名锚点）**：`@/` → `@<prefix>/` → `^<dir>/`
        - **Group 3（局部相对路径）**：`..N/`（按层数 `N` 降序再按子路径字典序）→ `../../` → `../` → `./`
    3. **Group 4 — 类型导入**（`import type { ... } from "..."`，内部子顺序与值导入 Group 1–3 一致；用于纯类型与能力类型，或仅作类型标注、完全不当值使用的枚举/标签联合，严禁将 `import type` 引入的枚举/标签联合当值使用）
    4. 导出常量/类型/枚举（`export const`、`export enum`、`export type Input = ...`、可选 `export type Context = { ... }`、`export type Output = ...`）
    5. 公开函数导出（支持可选 `export default function` 与多个具名 `export function <name>(...): R`，或纯多具名导出模块；保持模块内聚单一职责；具名默认与具名导出统一支持 `0..N` 个直接参数列表，如 `export default function empty<T>(): Box<T>`、`export function get<K, V>(...): V?`，同时兼容经典匿名 `(in: Input): Output` 与 RX `<Call in={[...]} />`；调用方按 `import { a, b } from "./mod"` 或命名空间 `import mod from "./mod"` 导入，禁用 `import * as` 与 `import a, { b }`，可经 `index.zx` `export { a, b } from "./mod"` 再导出；`Seq<T>` / `Cursor` 生成器仍使用 `export default function`，`*.state.zx` 与 `export extern "c"` 维持既有规则；若导出 `Context`，可写为 `(in: Input, ctx: Context): Output` 或解构 `(in: Input, { name }: Context): Output`）
        - **可选第二只读对象参数 `Context`**：`Context` 必须为对象（Struct）类型（非对象报错），第二参数为只读绑定（禁用 `mut`），生成器函数（`Seq` / `Cursor`）与 `export extern "c"` 函数禁用第二参数；`Context` 仅能由 RX `<Provider capability="..." with="..." args={{ ... }}>` 注入，禁止在普通 RX `<Call>` 中直接调用带 `Context` 参数的模块
    6. 文件内私有纯函数（**必须写在所有 `export default function` / `export function` 之后**）
- **硬性长度与注释约束**：
    - 普通 `.zx` 建议 ≤180 行，180–360 行为复杂状态机/算法缓冲区间，`zxc lint` 硬上限 **360 行**（超限时按职责拆到同名子目录，禁止删空行压行或造纯转发壳）。
    - 本仓 `.zx`/`.rx` 源码**禁止任何形式的注释**（`//`、`/* ... */`、`<!-- ... -->`），用清晰命名和小函数表达意图。

### 2.2 词法、字面量、常量与运算符

- **无分号**：语句结束**严禁**写 `;`（仅 `throw` 后允许可选 `;`）。
- **字符串、模板与字符字面量**：
    - 双引号 `"..."` 为 UTF-8 `string`，支持转义 `\"`、`\\`、`\n`、`\r`、`\t`、`\0`、`\xNN`。
    - 模板字符串 `` `prefix:${expr}` `` 支持插值。
    - 单引号 `'a'` 严格表示单字节 ASCII `u8`（`0..127`），支持 `\'`、`\"`、`\\`、`\n`、`\r`、`\t`、`\x00`..`\x7f`（用于与 `u8` 比较，如 `b == 'A'`、`b == '\n'`，替代魔数 `65`、`10`）。
    - `import` / `export ... from` 路径必须用双引号。
    - **`b"..."` 已彻底移除**：在期望类型为 `u8[]` 的位置直接写普通字符串 `"abc"`（零拷贝 `string -> u8[]` 隐式视图）；无目标类型时写 `const xs: u8[] = "abc"` 或 `"abc".bytes`。
- **数字字面量**：支持十进制、`0x...`/`0X...` 十六进制、`0b...` 二进制、`0o...` 八进制（支持 `_` 分隔，如 `0b0001_0000`）。未标注字面量默认类型：`0` → `u64`，`-1` → `i64`，`1.0` → `f64`。
- **`export const` 范围**：
    - 闭合常量表达式，显式标注类型导出，集中于所属目录 `const.zx` 或 `*.const.zx`：
        ```zx
        export const retry_limit: u32 = 3

        export const completion_message: string = "completed"

        export const hex_table: u8[] = [0x30, 0x31, 0x32, 0x33]
        ```
    - 支持标量、枚举及一维标量/枚举数组；不支持函数调用、读取 State、结构体、元组、二维嵌套数组、可空类型或 `Vec`。不抽取 0/1 起点或空集合等结构值。
- **运算符集合与缺失运算符**：
    - **不存在的运算符**：无 `===`、`!==`、`>>>`、`**`、`++`、`--`，也无 `as` 强转。
    - 算术：`+` `-` `*` `/` `%`；复合赋值（限 `mut` 绑定/参数、`loop` 状态与 `State` draft）：`+=` `-=` `*=` `/=` `%=`。
    - 无溢出检查回绕算术：`+%` `-%` `*%`；无符号饱和减：`-|`（无 `+|` / `*|`）。
    - 位运算：`&` `|` `^` `~` `<<` `>>`（移位右侧操作数必须为无符号整数）。
    - 逻辑与空合并：`&&` `||` `!` `??`。
- **强制加括号规则**：
    - `&&` 与 `||` 不能无括号混用（ZX/RX 解析器与 `zxc lint` 对 `a || b && c`、`a && b || c` 及单个 `condition` 列表项内混用均报 `"&& cannot be mixed with || without parentheses"`），须显式加括号（如 `a || (b && c)` / `(a && b) || c`）、拆分为独立 `const` 绑定或拆为 `condition` 列表独立项。
    - `??` 不能与 `&&` / `||` 无括号混用。
    - 位运算不能与算术运算或逻辑运算无括号混用，必须写 `(1 << n) - 1`、`(a + b) & 7`、`(x & 1) != 0 && y`。
    - **行首负号避坑**：不要在 `(` 换行后直接以 `-` 写负号表达式（如 `(\n -a + b\n)`），以免误触发条件列表或表达式列表语法。

### 2.3 类型系统、隐式拓宽、显式窄化与比较

- **11 种基础标量**：`void`、`bool`（别名 `boolean`）、`u8`、`u16`、`u32`、`u64`、`i32`、`i64`、`f32`、`f64`（别名 `number`）、`string`。无 `usize`、`isize`、`i8`、`i16`、`u128`、`i128`。
- **无损隐式拓宽**：
    - `u8` → `u16 | u32 | u64 | i32 | i64`
    - `u16` → `u32 | u64 | i32 | i64`
    - `u32` → `u64 | i64`
    - `i32` → `i64`
    - **禁止隐式转换**：`u64 ↔ i64`、任何整数 ↔ 浮点均须显式转换。
    - **中间位宽陷阱**：隐式拓宽只在目标位置与二元运算对齐处发生，**不会提前放大子表达式位宽**。例如两个 `u32` 相乘赋给 `u64` 仍按 `u32` 算术运算（可能溢出），须先绑定宽类型 `const a: u64 = in.x` 再相乘。
- **显式窄化与数值转换**：
    - **安全检查窄化（返回可空 `T?`）**：整数与浮点均支持 `.try_u8`、`.try_u16`、`.try_u32`、`.try_u64`、`.try_i32`、`.try_i64`（越界或 NaN/Inf 返回 `null`；仅当值已证明非负/合法时再接 `.or_zero`，勿对未校验负数乱用 `.try_u32.or_zero`）。
    - **低位截断窄化（宽整数 → 窄无符号）**：`.trunc_u8`、`.trunc_u16`、`.trunc_u32`。
    - **浮点与位重解释**：整数与浮点支持 `.to_f32`、`.to_f64`；`u32.to_f32_bits`（`f32`）、`u64.to_f64_bits`（`f64`）、`f32.bits`（`u32`）、`f64.bits`（`u64`）。
    - **标准库整数窄化**：`import integers from "std:integer"`，调用 `integers.narrow`（`u64 -> u32`，溢出抛错）、`integers.narrowShort`（`u16`）、`integers.narrowByte`（`u8`）、`integers.narrowSigned`（`i32`/`i64`）。
- **复合类型**：
    - **可空语法**：对象字段统一写 **`name?: T`**（`items?: T[]` 表示数组本身可空；`items: T?[]` 表示元素可空）；无字段名的独立类型、返回值、数组/元组元素用 **`T?`**。
    - **列表/元组/对象/映射/集合**：`T[]`、`[A, B]`、`{ a: T, b?: U }`、`Map<K, V>`、`Set<T>`。
    - **对象类型复用**：`A & B`（交叉合并）、`A.Pick("a", "b")`、`A.Omit("c")`（限同职责契约，参数为连续静态字符串字面量）。
    - **枚举**（无论空/单/多成员，**始终纵向每成员一行、闭括号另起行**）：
        ```zx
        export enum Status {
            Idle,
            Active,
            Failed
        }
        ```
        不同来源的同名枚举不可互换。
    - **标签联合（Tagged Union）**：
        ```zx
        export type ParseResult =
            | Token({ kind: u8, offset: u32 })
            | EndOfInput
        ```
        构造用 `ParseResult.Token({ kind: 1, offset: 0 })` 与 `ParseResult.EndOfInput`；匹配用 `match res { Token(t) => t.offset, EndOfInput => 0 }`。
    - **枚举与标签联合的导入规则（既是类型又是值）**：普通枚举与标签联合（如 `std:json` 的 `JsonValue`）同时具有类型与值命名空间双重身份。文件内只要把它当作值使用（取变体 `JsonValue.Null`、构造 `JsonValue.String("x")`、`match`/`switch` 分支匹配、读取 `.count` 或常量初值），就必须直接写 `import { JsonValue } from "std:json"`（单条语句同时引入类型与值，无需再写 `import type`）；`import type { JsonValue }` 仅限纯类型标注场景。
- **无返回值 `void`**：`export type Input = void` / `export type Output = void`，签名仍写 `(in: Input): Output`，函数体不 `return null` 也不返回字符串 `"void"`。
- **相等比较边界**：
    - 标量、`string == string`、`u8[] == u8[]`（及 `!=`）均直接支持。
    - 结构体、元组、非 `u8` 列表不支持 `==` / `!=`；可空复合类型用 `.is_null` / `.is_not_null` 判空。

#### 极简泛型与具名多参默认导出（四铁律）

1. **声明位置**：仅 `export type Name<T, ...>`、带载荷 `export enum Name<T, ...>`、`export default function name<T, ...>(...): R`、`export function name<T, ...>(...): R` 与文件内私有 `function helper<T, ...>(...): R` 允许带 `1..4` 个 `PascalCase` 类型参数（不重名、不遮蔽同模块类型、必被使用否则报 `unused-type-param`；纯单元 `export enum` 不带类型参数）；同步放开公开默认导出与具名导出函数支持 `0..N` 直接参数列表，兼容既有 `(in: Input): Output` 与 RX `<Call in={[...]} />`。
2. **调用零 `<T>` + 双向推导**：调用点严禁写 `<T>`（报 `call-site-type-args` 与语法错误），100% 由实参正向匹配与目标标注/返回类型反向合一自动推导；未决时报 `cannot infer type parameter`。
3. **零 Trait / 刚性预检 + 实例化复检**：无 Trait/`where`/运算符重载；定义处裸 `T` 为不透明刚性类型（禁 `x.foo`、`x + 1`、`x == y`，仅允许搬运、容器组合、`T?`、数组/`FixedArray`、`Seq`/`Cursor`、`copy(x)`、嵌入 `Map`/`Set` 或传给泛型函数）；单态化按具体类型元组跨包全局去重并复用 `hashableKey`（`Map`/`Set` 键）、`ownership`/`validate_copy`（防仿射 `owned ref`/`Atomic`/`PageRegion`/`Cursor` 误 `copy`，且 `Task` 禁传入泛型函数）与 `mut_check`。
4. **边界具体化**：RX `<Args>`/`*.state.zx`/`export extern "c"` 仅接受具体实例化类型（RX `<Call>` 可直调无 `mut` 公开泛型 ZX 函数）；单态化类型嵌套深度硬上限 `16`。

### 2.4 全量内建零成本 `snake_case` 快捷属性（唯一合法拼写）

> 全部内建属性均为 **`snake_case`**（旧驼峰已彻底废除并报错），在 ZX 与 RX 值表达式中通用，复合 receiver 只求值一次；用户对象声明的同名字段优先于内建属性。

| 适用类型                       | 全部内建属性（除 `.last(n)` 外全无括号）                                                                                                                                                                                                                                                                               | 返回与关键语义                                                                                         |
| :----------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------- |
| **可空 `T?`**                  | `.is_null`、`.is_not_null`                                                                                                                                                                                                                                                                                             | `bool`；在 `if` / RX `<If>` 中自动触发流敏感非空收窄                                                   |
| **可空 `T?` 回退**             | `.or_zero`（数值）、`.or_empty`（`string`/`T[]`）、`.or_false` / `.or_true`（`bool`）                                                                                                                                                                                                                                  | 对应非空值 `T`                                                                                         |
| **列表 `T[]` / `string`**      | `.length`（`u64`）、`.is_empty`、`.is_not_empty`、`.is_single`                                                                                                                                                                                                                                                         | 长度与空/单元素判断                                                                                    |
| **列表 `T[]` / `string` 位置** | `.first`、`.second`、`.third`、`.fourth`、`.fifth`、`.sixth`、`.last`、`.last(n)`（1-based）、`.last_index`（`u64?`）                                                                                                                                                                                                  | 位置访问返回可空 `T?` / `u8?`（越界返回 `null`，不抛错）                                               |
| **列表 `T[]` / `string` 视图** | `.tail`（去首）、`.init`（去尾）                                                                                                                                                                                                                                                                                       | 零拷贝切片视图（空序列返回空）                                                                         |
| **`string` 专属**              | `.bytes`（零拷贝 `u8[]`）、`.trimmed`、`.trimmed_start`、`.trimmed_end`、`.is_blank`、`.is_not_blank`                                                                                                                                                                                                                  | 零拷贝视图与空白裁剪/判断                                                                              |
| **元组 `[A, B, ...]`**         | `.length`、`.value` / `.part`（限 2 元组首/次项）、`.first` ~ `.sixth`、`.last`、`.last(n)`                                                                                                                                                                                                                            | 编译期静态越界检查，返回精确非空元素类型                                                               |
| **`Map<K, V>` / `Set<T>`**     | `.size`（`u64`）、`.is_empty`、`.is_not_empty`；`Map`：`.values`（`V[]`）、`.keys`（`K[]`）；`Set`：`.values`（`T[]`）                                                                                                                                                                                                 | 大小、判空与插入保序零拷贝列切片视图（`m.keys[i]` 与 `m.values[i]` 一一对应，`delete` 后为末尾回填序） |
| **整数（`u*`/`i*`）谓词**      | `.is_zero`、`.is_not_zero`、`.is_positive`、`.is_negative`、`.is_non_negative`、`.is_non_positive`、`.is_even`、`.is_odd`、`.sign`、`.abs`                                                                                                                                                                             | `i32.abs -> u32`，`i64.abs -> u64`                                                                     |
| **整数位与转换原语**           | `.leading_zeros`、`.trailing_zeros`、`.ones_count`、`.bit_reverse`、`.byte_swap`（`u16/32/64`）、`.is_power_of_two`、`.to_f32`、`.to_f64`、`.to_f32_bits`（`u32`）、`.to_f64_bits`（`u64`）、`.try_u8/16/32/64`、`.try_i32/64`、`.trunc_u8/16/32`                                                                      | 编译为单指令/零成本转换                                                                                |
| **浮点（`f32`/`f64`）**        | `.is_zero`、`.is_not_zero`、`.is_positive`、`.is_negative`、`.is_non_negative`、`.is_non_positive`、`.sign`、`.abs`、`.is_nan`、`.is_not_nan`、`.is_finite`、`.is_infinite`、`.is_integer`、`.floor`、`.ceil`、`.round`、`.trunc`、`.fract`、`.sqrt`、`.to_f32`、`.to_f64`、`.bits`、`.try_u8/16/32/64`、`.try_i32/64` | 全内置零标准库包装                                                                                     |
| **字节 `u8`**                  | `.is_ascii`、`.is_digit`、`.is_hex_digit`、`.is_alpha`、`.is_alnum`、`.is_upper`、`.is_lower`、`.is_whitespace`、`.to_lower`、`.to_upper`                                                                                                                                                                              | ASCII 分类与大小写转换                                                                                 |
| **布尔 `bool`**                | `.not`、`.to_u8`、`.to_u64`                                                                                                                                                                                                                                                                                            | 取反与 0/1 转换                                                                                        |
| **SIMD `Vec<T, N>`**           | `.length`、`.reduce_add`、`.reduce_and`、`.reduce_or`、`.reduce_max`、`.reduce_min`                                                                                                                                                                                                                                    | 水平规约属性                                                                                           |
| **枚举 / 标签联合 / 错误**     | `.ordinal`、`.name`、`.tag_name`、`EnumType.count`                                                                                                                                                                                                                                                                     | 枚举序数/成员名/成员数                                                                                 |
| **数值类型常量**               | `T.min`、`T.max`、`T.bit_width`、`T.byte_size`                                                                                                                                                                                                                                                                         | 如 `u32.max`、`f64.byte_size`                                                                          |

### 2.5 集合、`Map`/`Set`、可写局部缓冲与独占所有权

#### 方法与返回值完整表

| 类别               | 方法签名                                                                                                                                                                                                            | 返回类型                                   | 说明与注意                                                                                                                                          |
| :----------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :----------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------- |
| **直接返回数组**   | `.with(index, value)`                                                                                                                                                                                               | `T[]`                                      | 不可变单点替换（消费原独占存储）                                                                                                                    |
| **直接返回数组**   | `.slice(start?, end?)`                                                                                                                                                                                              | `T[]`                                      | 零拷贝只读切片视图（`string` 亦支持双参 `.slice(s, e)`）                                                                                            |
| **直接返回数组**   | `.appendAssumeCapacity(v)`、`.appendSliceAssumeCapacity(xs)`、`.assumeCapacitySlice(len)`                                                                                                                           | `T[]`                                      | **无界快路径**：需独占所有权 + `Array.withCapacity` 来源                                                                                            |
| **直接返回数组**   | `.parallelMap((item, idx?) => expr)`                                                                                                                                                                                | `U[]`                                      | 动态多核数据并行，**直接返回 `U[]` 而非二元组**                                                                                                     |
| **只读判断/查找**  | `.every(f)`、`.some(f)`、`.includes(v)`、`.sameStorage(other)`                                                                                                                                                      | `bool`                                     | 回调必须内联；`sameStorage` 限 `string`/`u8[]`                                                                                                      |
| **只读查找**       | `.find(f)` / `.findIndex(f)`、`.indexOf(v)`                                                                                                                                                                         | `T?` / `u64?`                              | 未命中返回 `null`                                                                                                                                   |
| **二元组更新**     | `.push(v)`、`.concat(other)`、`.concatText(s)`（仅 `u8[]`）、`.reverse()`                                                                                                                                           | `[T[], void]`                              | **必须取 `.value` 或解构**（禁止 `[0]`）                                                                                                            |
| **二元组排序**     | `.sort()`、`.sort((left, right) => cmp)`                                                                                                                                                                            | `[T[], void]`                              | 无参限数字/字符串；比较器返回负数 `left` 在前、正数 `right` 在前、0/NaN 相等；非稳定排序，回调须内联                                                |
| **二元组高阶变换** | `.map(f)` / `.filter(f)` / `.reduce((acc, x) => ..., init)`                                                                                                                                                         | `[U[], void]` / `[T[], void]` / `[T[], A]` | 静态展开普通循环；`reduce` 累计值在 `.part`                                                                                                         |
| **二元组带副产品** | `.append(v)` / `.pop()` / `.splice(start, count, items)`                                                                                                                                                            | `[T[], u32]` / `[T[], T?]` / `[T[], T[]]`  | `append` 返回写入的 `u32` 索引，表满抛 `TableFull`                                                                                                  |
| **`Map<K, V>`**    | 字面量 `#{ k: v }`、`Map.empty()`、`Map.withCapacity(n)`；属性 `.size`、`.values`（`V[]`）、`.keys`（`K[]`）；方法 `.get(k)`（`V?`）、`.has(k)`（`bool`）、`.set(k, v)`（`[Map, V?]`）、`.delete(k)`（`[Map, V?]`） | 见左                                       | `.values`/`.keys` 为零拷贝只读列切片视图（无 `()`、无 `_view` 后缀；独立快照用 `copy(m.values)`）；`set`/`delete` 消费独占 Map，取 `.value`/`.part` |
| **`Set<T>`**       | `Set.empty()`；属性 `.size`、`.values`（`T[]`）；方法 `.has(v)`（`bool`）、`.add(v)`（`[Set, bool]`）、`.delete(v)`（`[Set, bool]`）                                                                                | 见左                                       | `.values` 为零拷贝只读列切片视图（无 `()`、无 `_view` 后缀；独立快照用 `copy(s.values)`）；`add`/`delete` 消费独占 Set，取 `.value`/`.part`         |

#### 独占所有权与 `ownership-conflict` 避坑

- 函数入参 `in: Input` 是**只读借用**（无 `owned Input` 语法），绝不能直接对 `in` 或 `in.items` 调用消费式更新方法（`.push`/`.append`/`.concat`/`.pop`/`.splice`/`.with`/`.filter`/同类型 `.map`/`.sort`/`.reverse`/`map.set`/`map.delete`/`set.add`/`set.delete`/`*AssumeCapacity`）。
- 局部变量若在消费式更新之后还会被读取，同样触发 `ownership-conflict`。
- **正确做法**：
    - 仅在必须保留旧值快照时显式 `const next = copy(in.items).push(x).value`；
    - 在 `loop` 中更新已独占的状态字段时直接写 `s.items = s.items.push(x).value`，编译器自动原地扩容，**绝对不要加 `copy(s.items)`**。

#### 可变绑定 `mut`、`mut` 参数与可写局部缓冲（零额外分配）

- 构造调用不写泛型参数 `<T>`，依靠左侧目标类型推导：
    ```zx
    const buf: u8[] = Array.withCapacity(in.len)
    const counts: u32[] = Array.filled(in.len, 0)
    ```
- **局部 `mut` 投影绑定**：对独占局部变量、`loop` 状态字段、元素下标或 `Map` 槽位建立可变投影（右值必须是位置表达式或 `map.get(k) ?? init`，不可直接写字面量或构造调用），即可直接做 `=`、`+=`/`-=` 等赋值与下标写入：
    ```zx
    const buf: u32[] = Array.filled(in.len, 0)
    mut xs = buf

    xs[0] = 1
    mut node = s.nodes[i]
    node.count += 1
    mut bucket = s.m.get(k) ?? []
    bucket = bucket.push(v).value
    ```
- **`mut` 函数参数与调用点**：私有或导出 ZX 函数可声明 `mut` 参数（含 `mut` 参数的函数总参数上限为 31），外层调用点必须在对应实参前写 `mut`；位于 `mut` 函数或 `mut` 投影内部向下转发时，允许省略调用点 `mut`（Scale A 转发）：
    ```zx
    function step(mut nodes: u64[], mut cur: State): void {
        nodes[0] += 1
        cur.count += 1
        bumpLeaf(nodes)
    }

    const extra = step(mut local_nodes, mut local_cur)
    ```
- **直接下标写入范围**：`List`（`T[]`）、`FixedArray<T, N>` 与 `AlignedSlice<T, A>` 可通过局部 `mut` 绑定、`mut` 函数参数或 `loop` 的 `next` 状态字段（`s.buf[i] = val`）直接按 `[i]` 原地写入（`Vec` 与 `string` 元素不可原地改写）。
- **`MVS-2` 边界（`E1..E5`）**：
    - `E1`：只读根（函数入参 `in` / `in.*`、`useState` 快照、模块 `export const`、`walk` `frame`、`loop` 捕获的外层只读绑定）不可作为 `mut` 传入、投影或写入；
    - `E2`：外层调用 `mut` 参数必须在实参前写 `mut`（仅 `mut` 函数/投影内部转发可省略），非 `mut` 参数禁止多写 `mut`；
    - `E3`：同一调用或活性区间内禁止重叠读写或双重 `mut` 借用（如 `step(mut s.nodes, s.nodes.length)`、`swap(mut a[i], mut a[j])`、`both(mut s.st, mut s.st.nodes)`，或在 `mut` 投影存活期间读取其父容器）；
    - `E4`：零逃逸——`mut` 绑定/投影不可经 `return` 返回、不可跨闭包（`.map`/`.parallelMap`、`async Task`）或生成器 `yield` 捕获、`extern "c"` 函数禁用 `mut` 参数；
    - `E5`：RX 编排边界（`<Call>`/`<Module>`/`<Loop>`）严禁调用含 `mut` 参数的 ZX 函数，保持 RX 模块边界纯值进出。
- **严禁单轮假 `loop` 绕写**：更新局部结构体、`FixedArray` 或向预分配缓冲写入固定字段时，直接用局部 `mut` 投影、`mut` 辅助函数或 `std:bytes` 原地写入（如 `bytes.writeU32Le(mut buf, offset, val)`、`bytes.writeBytes(mut buf, offset, slice)`），**严禁**写成 `loop({ ..., done: false }, { while: s => !s.done, next: s => { ...; s.done = true } })` 或 `loop(cursor, ...)` 假单轮循环绕写：
    ```zx
    import bytes from "std:bytes"

    export function writeFrame(mut buf: u8[], offset: u64, tag: u32, payload: u8[]): void {
        bytes.writeU32Le(mut buf, offset, tag)
        bytes.writeBytes(mut buf, offset + 4, payload)
    }
    ```

#### 列式 `Map`/`Set` 零拷贝视图与单消费 `.filter` 计数融合

- **列式 `Map`/`Set` 零拷贝 `.values` / `.keys` 视图与借用安全**：`Map<K, V>` 与 `Set<T>` 底层采用单块 64B 对齐列式布局，`m.values`（`V[]`）、`m.keys`（`K[]`）与 `s.values`（`T[]`）默认零拷贝借用底层紧凑列（未 `delete` 时严格保插入序，`delete` 后为末尾回填紧凑序且 `m.keys[i]` 与 `m.values[i]` 恒一一对应）；持有活跃视图切片期间禁止对同一父容器执行 `mut` 重入或消费式改写（触发 `E3` 重叠借用诊断；先完成只读扫描再 `.set`/`.delete` 则零冲突原地更新，需跨改写保留快照时写 `copy(m.values)`）。
- **单消费 `.filter(pred).value.{length,is_empty,is_not_empty}` 零分配融合**：任意切片源（含 `T[]`、`m.values`、`m.keys`、`s.values`）上的 `.filter(pred)` 若仅被末端 `.value.length`、`.value.is_empty` 或 `.value.is_not_empty` 单次消费且不逃逸，编译器自动消去中间数组分配，直降为零分配无分支 `@intFromBool` SIMD 计数循环或短路查找（例如 `last_seen.values.filter(at => at >= now - 300).value.length` 全程 `0` 堆分配）。

### 2.6 控制流、表达式、循环、`walk` 与私有函数

#### 对象复用、静态字段选择与解构

- **对象展开**：单层 `{ ...base, count: 1 }`；嵌套字段**必须用点路径** `{ ...s, user.age: 18 }`（禁止 `{ ...s, user: { ...s.user, age: 18 } }`）；同名属性简写 `{ id, name }`。
- **静态字段裁剪**：`obj.pick("a", "b")`、`obj.omit("c")`——参数必须为连续静态字符串字面量（允许 0 参，**不传数组**）；字段顺序沿用来源类型；不存在或重复字段直接报错；空 `pick()` 得 `{}` 但仍执行 receiver 求值与副作用。
- **`const` 解构**：
    ```zx
    const { source: origin, return: ret, nested: { value } } = obj
    const [first, , third] = items
    const [next_list, new_id] = list.append(item)
    ```
    关键字字段必须取别名；序列解构支持元组/数组/字符串（字符串元素为 `u8`）；空位或 `_` 丢弃槽位；暂不支持参数解构、赋值解构、rest（`...rest`）或默认值。

#### `if`、条件列表、表达式列表、`match`、`switch`、三元与管道 `->`

- **`if` 与条件列表**：
    - `if` 直接条件最多 **2** 个逻辑项（`if` / `else if` 条件列表省略内层重复括号，写作 `if (\n    - a\n    - and b\n) { ... }`，`zxc format` 会自动把 `if (( - a - and b ))` 折叠为单层括号，仍受最多 2 项限制）；普通布尔表达式最多 **3** 个逻辑项（含括号内）；超过时先声明命名布尔变量，或使用条件列表（支持 `and`/`or`/`xor`/`nand`/`nor`，严格从上到下左结合，保留短路与非空收窄）：
        ```zx
        const ready = (
            - in.enabled
            - and !in.cancelled
            - and in.payload.is_not_null
        )

        if (ready) {
            return in.payload.length
        }
        ```
    - 条件列表每项必须单行且宽度 **≤60** 列（UTF-8 列数，不含缩进、`-` 与连接词 `and`/`or`/`xor`/`nand`/`nor`），单项最多包含 3 个逻辑子项（且禁止无括号混用 `&&` 与 `||`）；超 60 列或跨行的项必须拉平为外层具名 `const` 绑定（禁止嵌套条件列表）。
    - **禁止多行 `&&`/`||` 折行（`multiline-logical-expression`）**：含 ≥2 个逻辑项的 `&&`/`||` 表达式若在运算符处折行、包含跨行操作数，或在 `=` / `:` / `=>` / `return` / `if (` / 独立 `(` 后换行，`zxc lint` 报错并引导改用竖排条件列表 `( - a - and/or b )`（单布尔项如 `const eq =\n    sameText(...)`、`a ==\n    b` 换行，以及多行数组/元组/多参调用内保持单行的 `a && b` 项豁免）。
- **`const expression` 表达式列表**：算术、位运算或空合并的中缀表达式在运算符处折行（如 `a +\n    b`）时，`zxc lint` 报 `error[shortcut]`（`multiline-binary-expression`）。同一列表只用一个家族的小写连接词，不接受 `- +`、`- &`、`- ??` 等符号别名。至少 2 项，每项单行，含缩进、`-` 和连接词的整行 ≤90 列。表达式列表与条件列表都不能嵌套。
    - 算术（左结合）：`add`、`sub`、`mul`、`div`、`rem`、`wrap_add`、`wrap_sub`、`wrap_mul`、`sat_sub`。
    - 位运算（左结合）：`bit_and`、`bit_or`、`bit_xor`、`shl`、`shr`。
    - 空合并（右结合）：`coalesce` 等价于 `a ?? (b ?? c)`，支持 `T? ?? T -> T` 与链式 `T? ?? T? -> T?`，从上到下求值，遇到首个非空值即停止。

    ```zx
    const total = (
        - in.price
        - sub in.discount
        - mul in.quantity
    )
    ```

- **`match` 与 `switch`**：
    - 同主体等值、标签联合或包含式区间 `lo..hi` 匹配：
        ```zx
        const score: u32 = match ch {
            '0'..'9' => 1,
            'a'..'f' => 2,
            _ => 0
        }
        ```
    - 模式直接写值，如 `match flag { true => A, _ => B }`。重复写主体或用它做 `==`、`!=` 比较（任一侧）会触发 `zxc lint` 的 `error[shortcut]`。尤其注意，布尔模式 `flag == true` 实际检查 `flag == (flag == true)`，两种输入都命中，换成 `flag == false` 则永不命中。
    - 至少两个非默认分支都在顶层用 `==` 比较同一个纯值（左右不限）时，用值匹配，否则 `zxc lint --semantic` 报 `error[shortcut]`。适用类型为标量（含字符串、布尔、整数）、枚举、错误集和标签联合。
    - 可选值（`T?`）、列表（`u8[]`）、对象、元组、有副作用的调用、不同主体或混合条件（`&&`、`||`、`!=`、大小比较）保留条件式，如 `match { a > 10 => 1, b.is_empty => 2, _ => 3 }`。
    - **条件式 `match { ... }` 分支长度与折行**：单行、≤60 列且 ≤3 个逻辑项的分支可直接写；当 ≥2 个逻辑项的分支条件跨行或超过 60 列时，**允许且优先**直接在分支左侧使用内联条件列表 `( - a - and/or b ) => ...`（列表内各项仍须单行 ≤60 列、≤3 项，超 60 列项拉平为外层具名 `const` 绑定）；单逻辑项跨行/超 60 列或分支左侧出现 `expression` 列表时，必须拉平为外层具名 `const` 绑定。
    - 语句级多路分派用 `switch (kind) { case Kind.A: ... }`。
    - 三元 `c ? a : b` 仅限单行简单二选一，禁嵌套三元、`match`、对象/数组构造或回调。
- **管道 `->`**：
    - 仅用于对同一个值连续加工 **≥3 步**（不含初值）的线性链，每步单行（≤90 列）且必须包含占位符 `_`：
        ```zx
        return in.offset
            -> _ + 1
            -> in.values.map(v => v + _).value
            -> _.concat(in.extra).value
        ```
    - 当被调函数 `Input` 为元组 `[A, B]` 时支持多实参静态组装（如 `add(delta, _)`）。
    - 左结合，优先级低于二元运算、高于三元；中间值需多次使用、跨 `try`/`await`/副作用或多行结构时不要用管道。

#### `loop` 迭代与空数组双向推导

- 仅接受两参数 `loop(initial, { while, next, return? })`（`next` 可写 `do`）；回调只声明状态参数，外层只读绑定经词法作用域直接访问（不可修改外层局部或反复消费外层 `Task`）。
- **空数组双向推导**：`loop` 初始对象中的 `items: []` 可由 `next` 中的 `.push(x)` / `.concat(xs)` 或 `return` 目标类型自动推导元素类型，无需额外写 `const empty_*: T[] = []` 样板（仅当确实无用法可推时显式标注）。
- **`return` 回调强制规约**：需要提取最终状态字段或做收尾转换时，写在 `return: s => ...` 中，**严禁在 `loop(...)` 外部紧接 `.field` 或 `.reverse()[0]`**。
- 无返回值需求时 `loop(...)` 可直接作为语句，不写未使用的 `const _ = loop(...)`。

```zx
export type Input = { items: u32[], limit: u32 }

export type Output = u32[]

export default function (in: Input): Output {
    const out: u32[] = Array.withCapacity(in.items.length)

    return loop({ i: 0, out }, {
        while: s => s.i < in.items.length,
        next: s => {
            const v = in.items[s.i]

            if (v > in.limit) {
                throw error.LimitExceeded
            }

            s.out = s.out.appendAssumeCapacity(double(v))
            s.i += 1
        },
        return: s => s.out
    })
}

function double(x: u32): u32 {
    return x * 2
}
```

#### 树与 DAG 遍历 `walk`

多阶段前/后序遍历统一用内建 `walk`（零递归、可选 `limit` 控深，超限抛可捕获的 `WalkDepthExceeded`；仅热路径扁平队列或跨 RX 协程用显式栈）：

```zx
const out: { state: State, value: Value } = walk({
    state: init_state,
    node: root_node,
    context: root_ctx,
    local: init_local
}, {
    limit: max_depth,
    step: frame => match {
        shouldDescend(frame) => {
            state: frame.state,
            local: nextLocal(frame.local),
            next: Walk.Visit({ node: childOf(frame), context: childCtx(frame) })
        },
        _ => {
            state: finalizeState(frame.state),
            local: frame.local,
            next: Walk.Done(combineChildren(frame.values))
        }
    }
})
```

- `step` 接收只读帧 `{ state, node, context, local, values }`，返回 `{ state, local, next }`；`Walk.Visit` 保存当前帧 `local` 并以初始 `local` 压入子帧；`Walk.Done(v)` 弹出并将 `v` 追加到父帧只读切片 `frame.values`。

#### 文件内公开具名导出、私有纯函数与自递归默认函数

- **单文件多具名导出**：普通 `.zx` 模块支持在保持内聚单一职责与 ≤360 行上限的前提下，声明多个具名 `export function <name>(...): R`（可与可选的 `export default function` 共存，或作为无默认导出的纯多导出工具模块），经 `import { a, b } from "./mod"` 或命名空间 `import mod from "./mod"` 导入（禁用 `import * as` 与混合 `import a, { b }`），并支持在 `index.zx` 中 `export { a, b } from "./mod"` 再导出；`Seq<T>` / `Cursor` 生成器仍使用 `export default function`，`*.state.zx` 与 `export extern "c"` 维持既有规则。
- **私有纯函数**：写成不带 `export` 的 `function helper(p1: T1, p2: T2): R`，**必须放在所有 `export default function` / `export function` 之后**。
    - 支持 **0–3** 个具名位置参数（≥4 个参数收束为单对象参数），全部参数与返回值必须显式标注类型。
    - 仅用于纯计算（禁 State 写、hooks、capability effect、自递归与互递归）；同文件私有调用图必须无环；不可被其他文件导入或 RX `<Call fn>` 指向；未使用报 `unref`；命名不得以 `$` 开头或用保留名（`in`/`_`/`copy`/`loop`/`walk`/`parallel`/`match`）；超过 6 个私有函数时 `zxc lint` 提示拆分。
- **自递归**：仅允许具名默认导出 `export default function visit(in: Input): Output` 在函数体内自调 `visit(...)`（`camelCase`，不增额外导出，禁止跨文件互递归）。

### 2.7 生成器：`Seq<T>` 与 `Cursor<Y, R?, N?>`

用普通 `function` 按返回类型声明生成器，产出用 `yield v`，子生成器委托用 `yield ...sub(args)`（**禁用 `function*` 与 `yield*`**）。

- **惰性单次消费序列 `Seq<T>`**（按需推送并融合为单趟循环，零中间数组）：
    ```zx
    export type Input = u64

    export type Output = u64

    export default function (in: Input): Output {
        return evens(in).take(5).reduce((sum, v) => sum + v, 0)
    }

    function evens(limit: u64): Seq<u64> {
        loop({ i: 0 }, {
            while: st => st.i < limit,
            next: st => {
                yield st.i
                st.i += 2
            }
        })
    }
    ```
    - 中间算子：`map`、`filter`、`take`、`takeWhile`、`enumerate`；终结算子：`reduce`、`every`、`some`、`find`、`findIndex`、`collect()`。
    - 必须立即消费或 `yield ...` 转发，不可存入变量/对象/数组/State；需随机索引、多次遍历、排序或长度时直接用数组。
- **按需拉取与双向协程 `Cursor<Y, R?, N?>`**（`Y` 产出、`R` 终值、`N` 答复）：
    - 单向 `Cursor<T>`：`const [rest, item] = cur.next()`（`item: T?`，遇 `null` 结束）。
    - 带终值 `Cursor<Y, R>`：`const [rest, step] = cur.next()`，`step` 为 `CursorStep<Y, R>`（`Yielded(v) | Done(r)`；`R` 为 `void` 时匹配 `Done`）。
    - 双向 `Cursor<Y, R, N>`：`const [cur1, step] = cur.start()` 启动，收到 `Yielded(req)` 后用 `const [cur2, next_step] = cur1.next(reply)` 回复，暂停处 `const ans = yield req` 接收 `reply`；用 `const sub_ret = yield ...sub(args)` 委托子游标并接收其终值：
        ```zx
        export type Input = { key: u64, use_cache: bool }

        export default function (in: Input): Cursor<{ cache: bool, key: u64 }, bool, bool> {
            if (in.use_cache) {
                const hit = yield ...lookup(in.key)

                if (hit) {
                    return true
                }
            }

            const result = yield { cache: false, key: in.key }

            return result
        }

        function lookup(key: u64): Cursor<{ cache: bool, key: u64 }, bool, bool> {
            const found = yield { cache: true, key }

            return found
        }
        ```
    - **严格边界**：游标单所有权，每次推进消耗旧游标，禁复制、禁重复推进旧值、禁存 State/Ref、禁跨 `<Parallel>` 共享、禁递归；生成器体内禁 State/hooks/外部能力；游标体内未捕获错误在推进到该处的 `.start()`/`.next(...)` 上传播。
    - **Barrel 再导出**：`index.zx` Barrel 支持以具名方式再导出普通及泛型 `Seq<T>` / `Cursor` 生成器函数（`export { default as iterForward } from "./iter_forward"`）。

### 2.8 错误处理：`throw` / `try` / `try!`

- **抛出有限错误**：`throw error.<Name>` 或 `throw <err>`（`err` 为有限错误集值）。**已支持在 `loop` 和 `walk` 内部直接 `throw`**，严禁再写 `s.err = 1` 出循环再 `throw` 的绕写！
- **捕获错误**：`const [err, value] = try fn(arg)`——**必须平坦双槽解构**（不可嵌套解构或单槽）；`try` 表达式本身不透传左侧目标类型提示。
- **断言无错**：`try! fn(arg)`（`try` 与 `!` 间无空格）。
- **`owned ref` 早退自动释放（零新关键字）**：不设 `using`/`defer` 关键字；局部 `const`（含未返回的 RX `$ctx.*` 步骤）持有 `owned ref` 时，在 `throw` 与 `try` 早退路径上由编译器自动按 LIFO 顺序 `errdefer`/`defer` 释放。若 `const [err, v] = try ...` 紧跟只对已注册 `owned ref` 调用 `dispose(...)` 并重抛 `err` 的 `if (err != null)` 分支，`zxc lint --semantic` 会发出警告 `redundant-manual-ref-dispose-try`（建议改用 `try!` 或交给编译器自动释放）。

### 2.9 SIMD `Vec<T, N>`、并行、异步、系统原语与 C 导出

- **SIMD 向量 `Vec<T, N>`**：
    - 构造不带 `<T, N>`，靠目标类型推导：`const zero: Vec<u8, 16> = Vec.splat(0)`（无 `Vec.from`）。
    - 内建方法：按道比较 `.eq`/`.ne`/`.lt`/`.lteq`/`.gt`/`.gteq`（返回 `Vec<bool, N>`）；掩码选择 `mask.select(yes_vec, no_vec)`；内建规约属性 `.reduce_add`/`.reduce_and`/`.reduce_or`/`.reduce_max`/`.reduce_min`。
    - 硬件 SIMD 辅助模块 `import simd from "std:simd"` 提供：`loadVec16/32/64`（及 `*Padded`、`loadVec8U16`/`loadVec4U32`/`loadVec2U64`/`loadVec4U64`）、`tableLookup16/64/128`、`tableLookup16Or`、`pairAdd16`、`shufflePrev16`、`movemask16`/`movemaskBulk64`、`boolMask16`/`boolMaskBulk64`、`prefixXor64`、`bytePopCount64`、`popCountU64x4`、`widen*`/`truncate*`、`zipLo16`/`zipHi16`/`unzipEven16`/`unzipOdd16`、`loadDeinterleave3/4`/`interleave3/4`、`u64x4ToBytesLe`。
- **栈定长数组 `FixedArray<T, N>`**：`const arr: FixedArray<u32, 8> = FixedArray.filled(0)`，需要切片时调用 `.toArray()`。
  元素也可以是结构体。单次或局部原地修改先绑定 `const` 再用局部 `mut` 投影（`mut view = arr; view[0] = item`）或传给 `mut` 参数函数（禁止包单轮假 `loop`）；真正需要按条件迭代多轮时，再在 `loop` 的 `next` 内按 `s.slots[s.len] = item` 原地写入栈上数组，全程零堆分配：
    ```zx
    const slots: FixedArray<Slot, 4> = FixedArray.filled(empty_slot)
    return loop({ slots, len: 0 }, {
        while: s => s.len < s.slots.length && s.len < count,
        next: s => {
            s.slots[s.len] = item
            s.len += 1
        }
    })
    ```
- **动态数据并行 `parallelMap`**：`items.parallelMap((x, i) => ...)`（第二索引参数可选），直接返回 `U[]`；回调必须纯无副作用（禁 I/O/State/原子/Task，禁对捕获的 `AlignedSlice` 执行写操作，只读捕获合法）。
- **异步任务**：`async` / `await` / `cancel` 与一次性 `Task` 句柄（只可等待或取消一次；无 JS `Promise`）。
- **底层系统原语（仅底层/系统包使用）**：
    - `Atomic<T>`：`Atomic.init(v)`、`.load(order)`、`.store(v, order)`、`.fetchAdd`/`.fetchSub`/`.fetchOr`/`.fetchAnd`/`.fetchXor`、`.compareExchangeWeak`/`.compareExchangeStrong`（配合 `MemoryOrder`、`spinLoopHint`）。
    - `AlignedSlice<T, A>`：`AlignedSlice.alloc(len)`、`.asSlice()`、`.write(i, v)`、`.fill(v)`、`.copyFrom(dst_offset, src)`（支持同源重叠安全拷贝）。
    - `PageRegion`：`PageRegion.map(bytes)`、`.asAlignedSlice()`、`.intoAlignedSlice()`、`.release()`。
    - **C-ABI 导出**：`export extern "c" fn ...` / `export extern "c" type ...` / `export extern "c" enum ...`。

### 2.10 State & Hooks 与平台无关标准库

#### `*.state.zx` 定义与 ZX Hooks 完整示例

```zx
import { createState } from "std:state"

import type { Item } from "./model"

export type Cart = {
    items: Item[],
    revision: u64
}

const initial: Cart = { items: [], revision: 0 }

export default createState({
    name: "cart",
    initialState: initial,
    reducers: {
        added: (state, item: Item) => {
            state.items = state.items.push(item).value
            state.revision += 1
        },
        reset: state => {
            state.items = []
        }
    }
})
```

具名切片可写 `export const counter = createState<Counter>({ name: "counter", initialState: { value: 0 } })`；实体集合可用 `createAdapter` 配 `getSelectors` 导出 `select_all`/`select_by_id` 等选择器。

ZX 函数中消费与更新：

```zx
import { useState } from "std:state"

import cart from "./cart.state"

import type { Item } from "./model"

export type Input = { item: Item }

export type Output = u64

export default function (in: Input): Output {
    const [snap, set_cart] = useState(cart)

    set_cart(draft => {
        draft.items = draft.items.push(in.item).value
        draft.revision += 1
    })

    return snap.revision
}
```

- **`"std:state"` 完整导出**：`createState`、`createSelector`、`createAction`、`createAdapter`、`createListener`、`createRef`、`createContext`、`configureState`；hooks：`useState`、`useReducer`、`useSelector`（无参或按选择器精确传参）、`useDispatch`、`useMemo`、`useRef`、`useEffect`、`useContext`、`useEmit`。
- **Gateway 请求上下文 hooks**：`useRequest`、`useSignal`、`useDeadline`。

#### `owned ref` 确定性自动释放与 `createRef` 作用域形态

- **声明与零新关键字**：不新增 `using`/`defer` 关键字；在 `.d.zx` 中通过 `export declare ref Name { ownership: owned, dispose: closeFn, sync?: bool }` 静态绑定唯一的非抛错析构函数 `dispose: (x: Name) -> void`（`sync` 默认为 `false`）。
- **局部确定性 LIFO 释放**：普通局部 `const` 绑定及未返回的 RX `$ctx.*` 步骤只要持有 `owned ref`（直接持有、`T?` 可空包装，或嵌套在结构体/元组/数组中），均由编译器降为普通 Zig `defer`/`errdefer`，在块/循环迭代退出以及 `throw`/`try` 早退时按严格 LIFO 顺序自动释放（零运行时、零引用计数、零动态表）。
- **借用、移动、显式释放与覆写**：非 `dispose` 调用只读借用 `owned ref`；返回或移交所有权时转移出当前作用域（保留 `errdefer` 或零堆开销栈上 bool 守卫 `var __zx_ref_live_* = true`）；显式调用已注册的 `dispose(x)` 会提前消费 `x`，块退出不再重复关闭；覆写持有 `owned ref` 的 `mut` 或 `loop` 状态槽位时会先释放旧句柄。
- **静态拒绝**：禁止 `copy(owned_ref)`，禁止释放后使用（use-after-dispose）与重复释放（double-dispose），`sync: false`（默认）禁止跨 `parallelMap` 或 RX `<Parallel>` 分支共享。
- **`createRef` 三种形态**：
    - 纯作用域槽位（0 字节全局状态，无全局 `init`）：`export const currentTx = createRef<TxConn>({ dispose: closeTx })`
    - 参数化作用域工厂：`export const workDir = createRef({ init: (prefix: string) => fsNative.mkWorkDir(prefix), dispose: removeWorkDir })`
    - 全局单例（仍支持，并可在 `<Provider ref="...">` 内被局部遮蔽）：`createRef({ init: () => ..., dispose })`

#### 全部平台无关标准库模块（`import mod from "std:..."`）

- **纯值与算法**：`std:integer`、`std:float`、`std:float/codec`、`std:math`、`std:string`、`std:bytes`、`std:bytes/scan`、`std:utf`、`std:encoding`、`std:encoding/codec`、`std:json`、`std:csv`、`std:url`、`std:url/search_params`、`std:querystring`、`std:path`、`std:regex`、`std:zlib`、`std:compress`、`std:hash`、`std:crypto`、`std:crypto/blake3`、`std:bitset`、`std:rand`、`std:simd`、`std:cli`。
- **能力与状态**：`std:fs`、`std:http`、`std:process`、`std:child_process`、`std:time`、`std:random`、`std:log`、`std:state`、`std:os`（仅只读目标信息查询）。

#### 全景纯 ZX 泛型数据结构、图论与持久化时间旅行库（`import ... from "kit/..."`）

- **依赖与导入**：工作区包在 `pkg.yaml` 中声明 `dependencies: { kit: "workspace:*" }`，按子入口导入函数与类型（如 `import { empty, put, get, lowerBound, selectByRank } from "kit/ordered_map"`、`import type { OrderedMap } from "kit"` 或 `"kit/ordered_map"`）。
- **域 I — 线性拓扑、双限缓存与关联容器（10 类）**：`kit/linked_list`（`LinkedList<T>`）、`kit/deque`（`Deque<T>`）、`kit/circular_buffer`（`CircularBuffer<T>`）、`kit/lru`（`LruCache<K, V>` 条数+字节双限）、`kit/linked_hash_map`（`LinkedHashMap<K, V>`）、`kit/heap`（4 叉索引堆 `MinHeap<T>` / `MaxHeap<T>` / `IndexedHeap` `updatePriority`/`remove`）、`kit/top_k`（`TopK<T>`）、`kit/multi_map`（`MultiMap<K, V>`）、`kit/multi_set`（`MultiSet<T>`）、`kit/bi_map`（`BiMap<L, R>` 双表原子覆写）。
- **域 II — 有序树、跳表、区间聚合与稠密矩阵（6 类）**：`kit/ordered_map`（B-Tree 名次树 `OrderedMap<K, V>` `rankOf`/`selectByRank`/`range`）、`kit/ordered_set`（`OrderedSet<K>`）、`kit/skip_list`（`SkipList<K, V>`）、`kit/fenwick_tree`（`FenwickTree` / `FenwickTreeF64`）、`kit/segment_tree`（非递归懒标记 `SegmentTree` `rangeAdd`/`rangeSet`/`rangeQuery`）、`kit/matrix`（`Matrix` / `IntMatrix`）。
- **域 III — 并查集、稀疏集与简洁/概率结构（5 类）**：`kit/disjoint_set`（`DisjointSet`）、`kit/sparse_set`（`SparseSet` 含队列游标 `popQueued`）、`kit/sparse_map`（`SparseMap<V>`）、`kit/bit_vector`（`BitVector` 512-bit 块索引 `rank1`/`rank0`/`select1`）、`kit/bloom_filter`（64B 缓存行分块 `BloomFilter`）。
- **域 IV — 前缀、后缀、倒排检索与模糊纠错（6 类）**：`kit/trie`（压缩基数树 `Trie`）、`kit/trie_map`（`TrieMap<V>`）、`kit/suffix_array`（`SuffixArray` 单/多文档 SA+Kasai LCP）、`kit/inverted_index`（`InvertedIndex` 稀有词跳跃求交）、`kit/symspell`（`SymSpell` 对称删字+Damerau-Levenshtein）、`kit/fuzzy_map`（`FuzzyMap<V>` 3-gram+64 字符 Myers 位并行距离）。
- **域 V — 区间、多维空间与度量空间索引（4 类）**：`kit/interval_tree`（`IntervalTree<V>` `stab`/`overlap`）、`kit/kd_tree`（`KdTree2d<V>` / `KdTree<V>`）、`kit/bk_tree`（`BkTree<V>` / `BkTreeU64<V>`）、`kit/vp_tree`（`VpTree<V>` + `Metric`）。
- **域 VI — 图论算法套件与无 GC 持久化结构共享时间旅行（6 类）**：`kit/graph`（`Graph<K, N, E>` + `CsrGraph`：`bfs`/`dfs`/`bidirBfs`/`dijkstra`/`dijkstraPath`/`aStar`/`bellmanFord`/`topoSort`/`tarjanScc`/`weakComponents`/`isBipartite`/`kCore`/`pageRank`/`louvain`）、`kit/persistent_map`（32 路 HAMT `HamtPool<K, V>` + `MapSnap` + `MapBatch`）、`kit/persistent_set`（`HamtSetPool<K>` + `SetSnap` + `SetBatch`）、`kit/persistent_vec`（32 路尾缓冲 `VecTriePool<T>` + `VecSnap` + `VecBatch`）、`kit/persistent_stack`（`StackPool<T>` + `StackSnap`）、`kit/history`（有界环形时间旅行 `History<S>`：`commit`/`undo`/`redo`/`jumpTo`/`clearHistory`）。
- **持久化池所有权约定**：持久化节点池以世代号 `owner_tx` 支持 `beginBatch`..`*Mut`..`commitBatch` 原地批处理事务，并以 DAG `rc` 做差量回收；调用方须将 `commit(mut h, next)` 与 `clearHistory(mut h)` 淘汰返还的旧快照交给 `releaseSnap(mut pool, snap)`，以确定性保持 `live_nodes == 0`。

#### 强类型零拷贝 `std:json`（`decode` / `tryDecode` / `encode` / `encodePretty`）

- `import json from "std:json"` 提供编译期单遍展开的强类型零拷贝 `json.decode(raw)`、`json.tryDecode(raw)`、`json.encode(value)` 与 `json.encodePretty({ value, indent? })`（`raw` 为 `string` 或 `u8[]`，不写 `<T>` 泛型参数）。
- **目标类型双向推导**：依赖返回 `Output`、显式标注 `const v: T = json.decode(raw)`、字段/实参期望类型，或 `const [err, v]: [_, T] = try json.decode(raw)`；`json.tryDecode(raw)` 目标必须为 `T?`，格式/类型/字段错误返回 `null`（`OutOfMemory` 仍正常向上传播）。
- **支持的类型闭包**：标量（`bool`、各整数位宽、`f32`、`f64`、`string`）、可空 `T?` / `name?: T`（缺键或值为 `null` 均解为 `null`）、`T[]`、定长元组 `[A, B]`、对象/结构体（自动跳过未知字段，拒绝重复已知字段和缺失必填字段）、单元枚举（按变体名称字符串编解码）、标签联合（无载荷写 `"Variant"`，带载荷写单键对象 `{"Variant": payload}`）、`Map<string, V>`，以及动态子树逃生口 `JsonValue`；不支持 `Set<T>`、`Vec<T, N>`、`FixedArray`、函数、能力等（前端报带字段路径的错误）。
- **格式化与边界**：`json.encodePretty({ value, indent? })` 默认缩进 `2`、上限 `16`；编码拒绝非有限浮点（`NonFiniteNumber`），编解码均执行 `MAX_DEPTH = 128` 深度校验（`DepthLimitExceeded`）。静态结构 JSON 优先使用 `json.decode` / `json.encode`，避免先 `json.parse` 再手工拆 `JsonValue`。

---

## 三、RX 完整编排语法与细则

### 3.1 模块声明、路径解析与直转简写

- 每个普通 `.rx` 文件以 `<Module>` 为根（不加 `name`，不套 `<Pipeline>`），靠规范化文件路径区分身份。
- `<Module>` 顶部先写 `<Prefix as="<name>" from="<base>" />`（纯编译期局部前缀声明，由 `zxc format` 自动置顶，位于 `<Type>`、`<State>`、`<Args>` 及所有执行节点之前），接着写 `<Type from="..." as="..." />`（`as` 必填且模块内唯一）与 `<State from="..." as="..." />`，再写 `<Args in={...} out={...} />`（最多一个，无输入/输出写 `void`），随后是编排步骤。
- **单函数直转简写**：`<Module fn="./calculate_total" />`（自动继承目标 `Input`/`Output`，不可再包含任何子标签）。
- **路径规则**：
    - `Call.fn`、`Call.module`、`Module.fn`、`Type.from`、`State.from`、`Import.from` 均统一支持 `./`、`../`、`../../`、`..N/`、`^<dir>/`（及多段消歧 `^<parent>/<dir>/`）、`@/`、`@<name>/`（文件内 `<Prefix>` 或 `pkg.yaml` `prefixes`）、`~scope/pkg/...` 与 `<pkg>/...`。
    - `Call.fn` / `Type.from` 省略 `.zx`（`Type.from` 亦省前导 `./`，保留 `../`、`..N/`、`^<dir>/`、`@/`、`@<name>/` 等前缀）；`Call.module` 省略 `.rx`。
    - 命名导出函数调用支持任意上述路径写法后接 `.公开函数名`，如 `<Call fn="^dir/totals.calculateTotal" in={$in} />`：先查完整文件/目录入口，找不到时按最后一个 `.` 拆分查找模块的公开具名导出（**严禁指向私有纯函数**），结果名为 `$ctx.calculateTotal`。

### 3.2 全部核心标签详解

| 标签                                                                         | 精确用法与约束                                                                                                                                                                                                                                                                                                                                                                                                     |
| :--------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `<Module>`                                                                   | 根流程标签；或单函数简写 `<Module fn="..." />`                                                                                                                                                                                                                                                                                                                                                                     |
| `<Prefix as from />`                                                         | `<Module>` 顶部纯编译期局部前缀声明（`as="<name>"` 不带 `@`，`from="<base>"` 支持跨包、`@/`、`@<pkg_prefix>/`、`^<dir>/`、`../`/`..N/`，禁 `std:*`/`zig:*`/`c:` 与同文件前缀套娃），模块内按 `@<name>/<subpath>` 引用                                                                                                                                                                                              |
| `<Type from as />`                                                           | 引入 ZX 公开类型/枚举/联合命名空间（如 `Order.Input`、`Order.Status.Ready`、`Order.Action.Batch(x)`）                                                                                                                                                                                                                                                                                                              |
| `<Args in out />`                                                            | 声明模块输入/输出类型表达式，约束调用方与所有 `<Return>` 路径                                                                                                                                                                                                                                                                                                                                                      |
| `<Call fn\|module in? />`                                                    | `fn`（ZX 函数）与 `module`（RX 模块）必须二选一；**禁止写 `name` 或 `out`**。结果名取路径末段（点号取函数名）绑定为 `$ctx.<name>`；目标名不可为保留字 `task`；同作用域同类结果禁重名；`void` 调用仍执行但不产生绑定。**默认输入省略规则**：同层顺序中直接引用紧邻前一个 `<Call>`、`<Loop>` 或 `<Task out={...}>` 的完整结果时省略 `in`；访问字段、跨步引用、引用 `$in` 或 `<Parallel>` 内直属 Call 必须显式写 `in` |
| `<Return value={...} />`                                                     | 显式结束当前流程或并行分支并返回结果（`void` 输出可省略）                                                                                                                                                                                                                                                                                                                                                          |
| `<If on={bool}> ... <Else>...</Else> </If>`                                  | `on` 必为花括号布尔表达式（支持 `.is_not_null` 流敏感非空收窄）；直属步骤为真分支，`<Else>` 可选且只能放在末尾最多一次；**无 `<Then>`**；分支内绑定仅对当前分支及子层可见                                                                                                                                                                                                                                          |
| `<Switch on={subj}> <Case value={...}> ... <Default>...</Default> </Switch>` | 多值与标签联合穷尽分派（须穷尽或含 `<Default>`）；`<Case value={Union.Variant}>` 分支内可直接用 `<subj>.<Variant>` 读取收窄后的载荷                                                                                                                                                                                                                                                                                |
| `<Loop on={bool}> <Call ... /> </Loop>`                                      | 跨编排边界重复执行**单个静态 `<Call>`**；`Call.in` 为初值，每轮执行前以当前状态作为 `$in` 求值 `on`；被调目标输入输出必须同型且非 `void`；结束后结果沿用内层 Call 的 `$ctx.<name>`；**禁止在 `<Call>` 上写 `while`**                                                                                                                                                                                               |
| `<Task name="..." out?={...}>`                                               | 为一组步骤命名。顺序 Task 写 `out={...}`（花括号表达式，禁字符串路径）聚合结果到 `$ctx.task.<name>`，**与同一 Task 内 `<Return>` 互斥**；无 `out` 时作局部分组，其 `<Return>` 结束外层模块/分支；**禁止 Task 直接嵌套 Task**                                                                                                                                                                                       |
| `<Parallel>`                                                                 | 并发执行彼此独立的 `<Task>` 或 `<Call>`；直属 `<Task>` 用 `<Return>` 产出 `$ctx.task.<name>`；按编译期 State effect 行自动放行只读与不相交 slice 写并拦截冲突写                                                                                                                                                                                                                                                    |
| `<State from as />`                                                          | 声明模块可访问的 `*.state.zx` 能力边界；RX 表达式经 `$state.<alias>` 只读访问不可变视图                                                                                                                                                                                                                                                                                                                            |
| `<Provider>`                                                                 | 支持容器包裹 `<Provider ...> ... </Provider>`（出块自动恢复外层，`$ctx.*` 跨块透明）及自闭合 `<Provider ... />`（按序作用于外围块后续节点，不提升到更早 `<Call>` 之前）；覆盖 4 种模式：State 根（`state={...}`）、上下文（`context="..." value={...}`）、作用域资源（`ref="..." value={...}` 或 `args={...}`）及能力实现（`capability="cap"` / `capability="cap.method"`、`with="..."`、可选 `args={{ ... }}`）   |
| `<Dispatch action="alias.reducer" payload?={...} />`                         | 向已声明的 State 分发 reducer 动作更新共享状态                                                                                                                                                                                                                                                                                                                                                                     |
| `<Transaction> ... </Transaction>`                                           | 将内部多项 State 更新作为原子提交/回滚执行                                                                                                                                                                                                                                                                                                                                                                         |
| `<Emit ... />`                                                               | 发出业务事件触发监听器 DAG 调度                                                                                                                                                                                                                                                                                                                                                                                    |
| `<Import ... />`                                                             | 声明可选模块组合依赖（直接 `<Call>` 无需重复写；无别名、不触发执行）                                                                                                                                                                                                                                                                                                                                               |

#### 容器式 `<Provider>`、洋葱包装、`Context` 注入与作用域 `ref`

- **容器作用域与自闭合顺序语义**：4 种模式（`capability`、`context`、`state`、`ref`）均支持容器包裹 `<Provider ...> ... </Provider>` 与自闭合 `<Provider ... />`。包裹式支持任意层嵌套，离开 `</Provider>` 立即自动恢复外层绑定（`ref` 按 LIFO 释放），块内产出的 `$ctx.*` 对块外透明。自闭合 `<Provider ... />` 按源码顺序仅对当前外围块中的**后续节点**生效（**不会**提升到更早的 `<Call>` 之前），并在外围块退出时以及 `<If>` 真分支内紧邻 `<Else>` 之前按 LIFO 顺序清理。
- **`<Provider ref="...">` 互斥与所有权校验**：
    - `ref` 只能搭配可选的 `value` 或 `args`，严禁与 `capability`/`context`/`state` 混用。
    - `<Provider ref="./db.state.currentTx" value={$ctx.begin_tx}>`（或 `args={...}`）接管 `$ctx.begin_tx` 所有权，离开 Provider/块后不可再复用 `$ctx.begin_tx`。
    - 对纯作用域或参数化 `createRef` 调用 `useRef` 时若无外围 `<Provider ref="...">`，编译期直接报错。
    - 在 `<Provider ref="...">` 内部注册的 `useEffect` 不得捕获该短生命周期作用域 `ref`（防悬垂引用）。
    - `<Parallel>` 外层 `<Provider ref="...">` 被多个分支共享时要求 `sync: true`；各分支内部各自声明的 `<Provider ref="...">` 允许 `sync: false`。
- **`capability="cap"` vs `capability="cap.method"`**：写 `capability="logger"` 时替换整组能力（可达调用图中任何被调用方法缺失仍报错，守护测试沙箱）；写 `capability="logger.error"` 时仅单方法直绑 `error`，`with` 可指向默认导出单函数的 `.zx` 或含同名导出的模块，同能力其余方法（如 `info`/`warn`）自动透传外层。
- **统一 `with` 洋葱叠加与截断语义**：被包裹节点永远命中最近内层 `<Provider>`；若内层 `with` 实现内部**调用**了同能力，因实现本身处于外层 `<Provider>` 作用域中，编译期自动串接外层形成洋葱叠加；若内层实现**未调用**同能力（如静默替身或 `std:test/log`），则直接覆盖截断外层。子 `.rx` 模块内若仍保留对原能力的调用，父模块外层 `<Provider>` 同样在跨模块封口边界上继续叠加。
- **`args={{ ... }}` 与 `useEffect` / `TestTier`**：`args={{ ... }}` 仅允许与 `capability` + `with` 搭配；纯常量/字面量 `args` 在克隆期直接内联为结构化常量 IR（零额外参数），含 `$in`/`$ctx`/`$state` 的动态 `args` 通过只读证据槽沿纯 ZX 辅助函数链自动冒泡；`useEffect` 继承所在 `<Call>` 的词法 `<Provider>` 栈（独立 `*.listener.zx` 仅受入口根部 `<Provider>` 约束）。`TestTier` 缓存键中的 `ProviderBinding` 摘要按作用域层级保序生成，并计入目标方法（含 `.method`）与 `args` 表达式。

`tag_error.zx`（`in: Input` 保持原签名，`Context` 接收只读注入对象）：

```zx
import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(`[${name}] ${in}`)
}
```

`sandbox_wrap.rx`（外层 `std:test/log` 截断真实输出，内层洋葱叠加 `[api] [db]` 并自动恢复）：

```rx
<Module>
    <Type from="std:test/log" as="TestLog" />

    <Args in={void} out={TestLog.LogEntry[]} />

    <Provider capability="logger" with="std:test/log">
        <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
            <Provider capability="logger.error" with="./tag_error" args={{ name: "db" }}>
                <Call fn="./log_connected" in={$in} />
            </Provider>

            <Call fn="./log_connected" in={$in} />
        </Provider>

        <Call fn="./log_connected" in={$in} />

        <Call fn="std:test/log.entries" />
    </Provider>

    <Return value={$ctx.entries} />
</Module>
```

#### 完整 RX 编排与 Gateway 示例

```rx
<Module>
    <Type from="order_model" as="Order" />
    <State from="./orders.state" as="orders" />

    <Args in={Order.Input} out={Order.Output} />

    <Call fn="./validate" in={$in} />

    <If on={$ctx.validate.is_not_null}>
        <Switch on={$ctx.validate}>
            <Case value={Order.Action.Batch}>
                <Loop on={$in.running}>
                    <Call module="./step" in={$ctx.validate.Batch} />
                </Loop>

                <Return value={$ctx.step} />
            </Case>

            <Default>
                <Transaction>
                    <Dispatch action="orders.recorded" payload={$ctx.validate.Single} />
                    <Call fn="./apply" in={$ctx.validate.Single} />
                </Transaction>

                <Return value={$ctx.apply} />
            </Default>
        </Switch>
    <Else>
        <Return value={Order.Result.Invalid} />
    </Else>
    </If>
</Module>
```

Gateway 对外服务入口（`*.gateway.rx`，`Route.service` 指向普通 `.rx` 模块，整数上限写花括号）：

```rx
<Gateway
    name="orders_api"
    protocol="http"
    listen="127.0.0.1:8080"
    max_header_bytes={4096}
    max_body_bytes={131072}
>
    <Group prefix="/v1">
        <Route path="/orders" service="orders/create" timeout_ms={5000} />
        <Route path="/health" service="health/check" />
    </Group>
</Gateway>
```

### 3.3 RX 属性值表达式白名单（极易踩坑）

- **引号 vs 花括号**：引号表示字面字符串（`in="hello"`；写 `in="$in"` 只会传入字面量 `"$in"`），花括号表示表达式（`in={$in}`），对象用双花括号（`in={{ user: $ctx.load, items: $in.items }}`），整数属性用花括号（`max_body_bytes={65536}`）。
- 花括号内直接写 `<`、`&&`、模板，**不要做 XML 实体转义**；普通字符串属性中的特殊字符按 XML 转义。
- **白名单（允许）**：`$in`、`$ctx.<name>`、`$ctx.task.<name>`、`$state.<alias>`、对象/数组/元组字面量与展开（含点路径 `{ ...$in, user.age: 18 }`）、静态 `obj.pick("a", "b")` / `obj.omit("c")`、标签联合构造 `Order.Result.Ok(val)`、枚举成员 `Order.Status.Ready`、全部内建 `snake_case` 快捷属性、简单算术/比较/逻辑（禁止无括号混用 `&&` 与 `||`）/单行三元。
- **禁区（编译直接报错）**：普通函数或方法调用（如 `fn($in)`、`xs.push(1)`）、lambda 回调、状态更新块、`loop`、嵌套三元或内联 `match`。一切计算放到 ZX 中，用 `<Call fn="..." />` 接入。

### 3.4 RX 驱动 ZX 双向 `Cursor` 标准模式

1. `decode.zx` 将 `CursorStep<Req, Res>` 匹配为扁平状态 `{ running, req, res }`；
2. 入口 `.rx` 调用 `<Call fn="./workflow" in={$in} />` → `<Call fn="./workflow.start" />`（自动承接游标）→ `<Call fn="./decode" in={$ctx.start.part} />` → `<Call module="./drive" in={{ cursor: $ctx.start.value, step: $ctx.decode }} />`；
3. `drive.rx` 仅用 `<Loop on={$in.step.running}><Call module="./step" in={$in} /></Loop>`；
4. `step.rx` 用 `<Switch>` 按命令分发 ZX 处理函数（可访问 `<State>` 或标准能力），再用 `<Call fn="./workflow.next" in={[$in.cursor, $ctx.reply]} />` 回传答复并 `<Call fn="./decode" in={$ctx.next.part} />` 返回 `{ cursor: $ctx.next.value, step: $ctx.decode }`，遇 `Done` 自动退出且依赖图零环。

### 3.5 消除循环依赖（禁止假修复）

遇到 `A → B → A` 时，严禁通过改路径拼写、复制文件、符号链接、往分支里藏调用或“发事件互调”来绕过，按真实业务语义四选一重构：

1. **父模块协调**：`A`/`B` 需多阶段协作 → 拆出 `Parent → A → B → A_finish`；
2. **提取共享模块**：`A`/`B` 共用独立规则 → 抽 `Common`，令 `A → Common`、`B → Common`；
3. **数据前传取消反向查**：`B` 缺 `A` 已有数据 → 经 `in` 传入，不让下层反调上层；
4. **收拢单模块 / 改用迭代**：不可分割不变量收拢至同一 `.rx` 内由 ZX 处理；算法迭代放 ZX `loop`/`walk` 或 RX `<Loop>`。

---

## 四、目录 Barrel、排版与 `zxc lint` 完整清单

### 4.1 6 条阻断式 Barrel 目录规范（`error[barrel]`）

目录聚合文件 `index.zx` 示例：

```zx
export { default } from "./calculate_total"
export { default as formatTotal } from "./format_total"
export * from "./const"

export type { Input, Output } from "./model"
export type * from "./types"
```

（`export *` 不包含默认导出；需支持目录默认调用时显式写 `export { default } from "./..."`。）

`zxc lint` 强制阻断以下 6 条规则：

1. **`prefer-barrel-import`**：从同一非当前、非祖先目录导入 **≥2 个**不同非子桶文件时，必须经该目录 `index.zx` 合并导入（同目录 `./`、纯上溯 `../` 及子目录 barrel 豁免）。
2. **`no-barrel-bypass`**：目标非当前、非祖先目录已存在 `index.zx` 时，严禁绕过它直接导入其内部子文件。
3. **`barrel-explicit-index`**：ZX `import`/`export` 与 RX `from`/`module`/`fn` 禁止写冗余 `/index` 后缀，直接写目录路径（如 `"./totals"`）。
4. **`barrel-self-import`**：同目录 `.zx`/`.rx` 严禁回引自身目录的 `index.zx`（如 `"."`、`"./"`、`"./index"`、RX `index.*`），目录内直接引用 `./sibling`。
5. **`barrel-local-exports-only`**：`index.zx` 只允许再导出本目录及子目录下的 `./...` 本地模块，禁止放本地实现或转发 `../`/`@/`/`std:` 等外部依赖。
6. **`barrel-min-sources`**：`index.zx` 必须汇总至少 **2 个**不同本地来源，禁止单来源空壳。

### 4.1.1 正交模块路径、前缀与作用域包

所有模块路径按首字符（或协议头）完全正交分区，编译期展开为唯一规范化物理路径或包目标（共享同一 `ModuleId`、类型身份与 State 边界）：

- **4 种模块路径形式**：
    1. **局部相对路径（`0–2` 层 `./`/`../`/`../../` vs `..N/<subpath>`）**：`0–2` 层直接写 `./`、`../`、`../../`；`≥3` 层使用 `..N/<subpath>`（`N` 为无前导零正整数 `1..64`，严禁越出所属包根或混写 `..N/../`）。`zxc format --write` 自动将 `≥3` 层原始 `../` 折叠为 `..N/`，并将手写 `..1/` / `..2/` 展开为 `../` / `../../`。
    2. **祖先目录名锚点（`^<dir>/<subpath>`）**：从当前文件父目录向所属包根匹配祖先目录段（单段如 `^zig/partition/print`）。若包内祖先链命中多个同名目录，编译器与 `zxc lint` 报阻断 `error[ambiguous-ancestor-prefix]`，需写多段消歧（如 `^<parent>/<dir>/<subpath>`）。
    3. **文件内局部前缀（`import prefix` / `<Prefix>` + `@<name>/<subpath>`）**：在 ZX 顶部写 `import prefix part from "genz/analysis/partition"` 或 RX 顶部写 `<Prefix as="part" from="genz/analysis/partition" />`，下方按 `"@part/exports/indexed"` 引用。`<base>` 禁指向 `std:*`/`zig:*`/`c:*` 且禁套娃引用同文件另一局部前缀；禁同文件重名或与包级 `prefixes` 重名遮蔽（`prefix-shadow-conflict`），零次引用报 `unused-prefix`。
    4. **包级路径别名（`pkg.yaml` `prefixes` + `@/` / `@<name>/<subpath>`）**：`@/` 指向当前包源码根；在 `pkg.yaml` 顶层声明 `prefixes: { "@<name>": "<dir>" }` 后，包内可用 `@<name>/<subpath>` 直达对应子系统目录。
- **作用域包 `~scope/pkg`**：全面取代 `@scope/pkg`（包名禁用 `@`，误写报 `invalid package name; use lowercase name or ~scope/name`）。`workspace:` 依赖支持 `workspace:~`、`workspace:~1.2.0` 与 `workspace:~scope/b@^2.0.0`（`@` 唯一分隔包名与版本范围）。
- **与 Barrel 6 规则交互**：`index.zx` 的 `barrel-local-exports-only` 仍严禁转发 `@/`、`@<prefix>/`、`^<dir>/`、`..N/`、`~scope/` 等非 `./...` 路径；其余 5 条 barrel 规则均按展开后的规范化目标路径生效。

### 4.2 90 列灵活排版规则

- 默认 90 列换行（字符串与模板原文保留不切开），4 空格缩进。
- 函数实参、对象字面量/类型、数组/元组、RX 属性对象：
    - **0–3 项**无注释、无必须多行的子结构，且整行含缩进和尾部标点 ≤90 列时，`zxc format` 自动把已有多行折回单行，去掉尾逗号；
    - 唯一实参为必须多行的对象或回调时，外括号紧贴内层，如 `foo({ ... })`；
    - **≥4 项**强制纵向每项一行、闭括号另起行（纯数字字面量数组 `≥4` 项由 `zxc format` 在 90 列内多列紧凑右对齐排版）；
    - 单行非空 `{ a: 1, b: 2 }` 花括号内侧留单空格，`[a, b]` 与 `fn(a, b)` 内侧无空格，RX `in={{ a: 1 }}` 外内 `{` 间无空格；
    - **枚举声明始终纵向每成员一行**。

### 4.3 `zxc lint` 与 `zxc check` 必过对照表

#### 常规 `zxc lint` 直接阻断报错

| 规则类别             | 禁止 / 报错写法                                                                                                                                                                         | 必须改用                                                                                                                                                                                                      |
| :------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 数值比较             | `x == 0` / `!= 0` / `> 0` / `< 0` / `% 2 == 0` / `% 2 != 0`                                                                                                                             | `.is_zero` / `.is_not_zero` / `.is_positive` / `.is_negative` / `.is_even` / `.is_odd`                                                                                                                        |
| 空值与回退           | `x == null` / `!= null` / `?? 0` / `?? ""` / `?? []` / `?? false` / `?? true`                                                                                                           | `.is_null` / `.is_not_null` / `.or_zero` / `.or_empty` / `.or_false` / `.or_true`                                                                                                                             |
| 集合长度与切片       | `xs.length == 0` / `> 0` / `== 1` / `xs[xs.length - 1]` / `xs.slice(1, xs.length)`                                                                                                      | `.is_empty` / `.is_not_empty` / `.is_single` / `.last` / `.tail` / `.init`                                                                                                                                    |
| 二元组下标           | `.push(v)[0]` / `.pop()[1]` / `pair[0]`                                                                                                                                                 | `.value` / `.part`                                                                                                                                                                                            |
| 嵌套对象展开         | `{ ...s, a: { ...s.a, b: 1 } }`                                                                                                                                                         | `{ ...s, a.b: 1 }`                                                                                                                                                                                            |
| 冗余标准包装         | `bytes.fromText`、`strings.trim`、`math.abs/floor/ceil/round/sqrt`、`floats.bits/isFinite/widen/narrow`、`utils.isNil/head/last/drop`                                                   | 对应内建 `snake_case` 属性                                                                                                                                                                                    |
| 逻辑混用与折行       | `a \|\| b && c` / `a && b \|\| c` 无括号混用；≥2 项 `&&`/`\|\|` 折行、含跨行操作数或在 `=` / `:` / `=>` / `return` / `if (` / `(` 后换行（`multiline-logical-expression`）              | 显式加括号、拆独立 `const` 或条件列表独立项；多行逻辑改用 `( - a - and/or b )` 条件列表（单布尔项换行及多行数组/元组/调用内单行 `a && b` 豁免）                                                               |
| 布尔、`match` 与三元 | `if` 条件 >2 项（含单括号 `if ( - a - and b )`；`zxc format` 会自动折叠 `if (( ... ))`）、普通布尔 >3 项、条件列表项换行、>60 列或嵌套；条件式 `match` 分支换行或 >60 列；多行/嵌套三元 | 命名布尔变量或单行 ≤60 列条件列表（超 60 列拉平为外层 `const`）；`match` 多项条件用内联条件列表 `( - a - and/or b ) => ...`（单项或 `expression` 列表拉平）；单行简单三元或 `if`/`match`/RX `<If>`/`<Switch>` |
| 表达式列表与二元折行 | 算术、位运算或空合并折行（`multiline-binary-expression`），列表不足 2 项、嵌套、单项跨行或整行超过 90 列                                                                                | 提取具名常量或使用同一族连接词的 `const expression` 列表                                                                                                                                                      |
| 管道与循环           | 少于 3 步或跨行单步的 `->`；`loop(...).value`                                                                                                                                           | 管道 ≥3 步且单行；后处理写进 `loop` 的 `return: s => ...`                                                                                                                                                     |
| 模块路径与前缀       | 原始 `≥3` 层 `../`（`deep-relative-import`）；局部与包级重名遮蔽（`prefix-shadow-conflict`）；声明未用（`unused-prefix`）；重名祖先未消歧（`ambiguous-ancestor-prefix`）                | 改用 `..N/`（`zxc format` 自动折叠）、`^<dir>/`（重名改 `^<parent>/<dir>/`）、`@/` 或 `@<prefix>/`；避免重名并清理未用前缀                                                                                    |
| 泛型声明与调用       | 小写类型参数 / `unused-type-param` / 调用点写 `<T>`（`call-site-type-args`）                                                                                                            | `1..4` 个 `PascalCase` 参数且至少使用一次；调用点省略 `<...>`                                                                                                                                                 |
| 文件/顺序/杂项       | 私有函数在导出函数（`export default function` / `export function`）前；注释；超 360 行（`*.const.zx` 例外但禁函数）；单行微包装；命名违例；未用导出/导入                                | 按顺序重排；删注释；按职责拆分或直调；遵守命名与 6 条 Barrel 规则                                                                                                                                             |

#### 语义快捷与生成器检查（`zxc check` 警告 / `zxc lint --semantic` 报错）

- `u8` 与可见 ASCII 码 `32..126` 比较（如 `b == 65`）→ 改 `'A'`。
- `integers.narrow(xs.length)` 配 `push` → 改 `const [next, id] = xs.append(v)`。
- 手写线性查找循环 → 改 `.find` / `.findIndex` / `.indexOf` / `.includes` / `.some`。
- 2 元组 `[0]`/`[1]` → 改 `.value`/`.part`；3–6 元组 `[0]`..`[5]` → 改 `.first`..`.sixth`/`.last`。
- `flag == true` / `flag != false` / `flag ? true : false` → 直接用 `flag` 或 `!flag`。
- `redundant-manual-ref-dispose-try`（`zxc lint --semantic` **警告**）：`const [err, v] = try ...` 后紧跟仅对已注册 `owned ref` 调用 `dispose(...)` 并重抛 `err` 的 `if (err != null)` 分支 → 建议改用 `try!` 或交给编译器自动按 LIFO 释放。
- 7 条 `warning[generator]`：`prefer-generator-single-pass`、`prefer-generator-producer`、`prefer-yield-spread`、`generator-unnecessary-collect`、`generator-trivial-passthrough`、`prefer-cursor-step`、`prefer-cursor-machine`。
- 3 条避坑 `warning[pitfall]`（`zxc lint` 源码提示）：`copy-map-get-then-set`（用 `mut bucket = m.get(k) ?? init` 替代 `copy(m.get(k))` + `m.set`）、`prefer-mut-struct-roundtrip`（用局部 `mut` 投影或 `mut` 辅助函数替代返回重构并覆盖同变量的整结构回传，或单轮假 `loop`）、`prefer-typed-json-decode`（当 `json.parse` / `json.tryParse` 产出的 `JsonValue` 不逃逸且仅通过 `JsonValue.Object(...)` 配静态字符串字面量 `.key` 拆解时，改用零中间 DOM 的 `json.decode` / `json.tryDecode`）。

---

## 五、Subagent 交工速核清单

1. 零旧驼峰属性、零 `<Store>`/`$store`/`setter`、零 `b"..."`、零 `function*`/`yield*`、零注释、零语句分号。
2. 严禁循环/栈操作每步 `copy(frames)`/`copy(state)`；仅确需双份快照时才 `copy(x)`。
3. 严分 `string[]` 与 `u8[][]`、`T` 与 `T?`、直接返回 `T[]`（`.with`/`.slice`/`*AssumeCapacity`/`.parallelMap`）与二元组 `[T[], R]`（必取 `.value`/`.part`）；跨轨共享类型逐字段核对。
4. RX `{ ... }` 禁函数调用/lambda；`<Call>` 无 `name`/`out`；`<Loop>` 只包 1 个同型 `<Call>`；零环且 ZX 不引 RX。
5. 跨目录导入先查目标 `index.zx`（守 6 条 barrel 规则，清死导入/死导出）；禁 2–15 行纯转发微壳；普通 `.zx` ≤360 行；零越界与零分平台导入。
6. **严禁 subagent 运行 `zig build` / `zxc-bootstrap` / `zxc build` 或无路径 `zxc format --write`**；仅在 `--owns` 内跑 `zxc format --write <路径>`、`zxc lint <路径>`、`git diff --check`。
7. 遇编译器不合理报错或违背零拷贝生成行为，绝不扭曲业务绕写，直接上报精确位置交由主控修底座。
