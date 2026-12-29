本页汇总语法与行为。完整函数示例见[编写逻辑](/docs/write-logic)。

### 文件契约

| 文件种类   | 内容                                                                |
| ---------- | ------------------------------------------------------------------- |
| 可执行文件 | 导入、导出的类型/枚举（含可选 `Context`），然后是唯一的默认导出函数 |
| 纯类型文件 | 至少一个导出的类型/枚举，没有可执行默认函数                         |

可执行入口使用 `Input`、`Output` 与参数名 `in`。默认导出函数还支持声明 `export type Context = { ... }` 并接收第二个只读对象参数（`ctx: Context` 或解构 `{ name }: Context`）。`Context` 必须解析为对象类型，不可写 `mut`，禁止用于 `Seq` / `Cursor` 生成器与 `export extern "c"` 函数，且只能通过 RX `<Provider ... args={{ ... }}>` 注入，不能由普通 `<Call>` 直接调用。导入的可执行函数接收一个输入值。函数导入使用 `camelCase`，局部值使用 `snake_case`，类型使用 `PascalCase`。

ZX 不使用分号；代码中的显式 `;` 会报语法错误。使用换行分隔语句，块末尾可直接使用 `}`。对象类型的字段使用逗号或换行分隔。字符串和注释中的分号仍是普通内容。

### Provider 上下文参数

```zx
export type Input = string

export type Context = { prefix: string }

export type Output = string

export default function (in: Input, { prefix }: Context): Output {
    return `[${prefix}] ${in}`
}
```

### 值与表达式

| 结构       | 支持形式                                                                                                                            |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| 标量       | `void`、`bool`、各整数位宽、`f32`、`f64`、`string`                                                                                  |
| 可选值     | `name?: T` 字段、独立类型 `T?`、`null`、`??`                                                                                        |
| 集合       | `T[]` / `Array<T>`、元组 `[T, U]`                                                                                                   |
| 结构化数据 | 命名类型、对象、枚举                                                                                                                |
| 上下文     | `export type Context = { ... }`、`(in: Input, ctx: Context)` / `({ name }: Context)`（来自 `<Provider args={{ ... }}>` 的只读对象） |
| 分支       | `if`、提前 `return`、条件表达式                                                                                                     |
| 绑定       | `const`、元组解构、用 `_` 丢弃                                                                                                      |
| 可变绑定   | `mut name = place`、`mut bucket = m.get(k) ?? init`、`mut param: T`、`step(mut x)`                                                  |
| 布尔运算   | 短路 `&&` 和 `\|\|`（混用须加括号）；竖排 `condition` 列表 `( - a - and/or b )`                                                     |
| 字符串     | 按字节比较相等；支持的标量值可用于模板插值                                                                                          |
| 复制       | `copy(value)`                                                                                                                       |
| 转换       | 集合回调支持元素、索引、原数组与词法捕获；`reduce` 初值可省略                                                                       |
| 条件迭代   | `loop(initial, { while, next })` 或 `{ do, while }`，返回最终状态                                                                   |

模板文本的原始 CR 与 CRLF 行尾统一解码为 LF。显式 `\r` 转义仍生成 CR；原始 LF、U+2028、U+2029 保留。普通字符串的规则不变。

### 不应假定的能力

不要使用 `let`、`var`、通用 `for`／`while` 语句、`throw`、通用闭包或用户自定义泛型。`loop` 的 `while` 是规则字段，步骤块的更新仅作用于状态参数。熟悉的语法不代表兼容 TypeScript，生成程序的底层也没有 JavaScript 运行时。

### 能力

`zig:` 和 `lib:` 导入需要宿主编译器集成显式注册外部能力。它们不是任意模块下载，也不代表 CLI 可以自动访问原生函数。State 操作同样依赖宿主提供的编译与执行上下文。

### 运行时语义

数值位宽保持显式，无效算术和索引可能在运行时失败。列表修改操作消耗输入绑定并返回更新后的列表。类型检查通过，不能证明业务前置条件成立或宿主事务行为正确。

详细边界见[类型与值](/docs/types-and-values)、[集合与所有权](/docs/collections-and-ownership)和[当前编译器契约](https://github.com/MatrixAges/zray/blob/master/packages/compiler/README.md)。

### 布尔分组与条件列表

禁止不加括号混用 `&&` 与 `||`（与 `??`、位运算和算术运算的显式分组规则一致）。请写为 `a || (b && c)` 或 `(a && b) || c`，拆为具名 `const` 绑定，或放进竖排 `condition` 列表项。

单行 `&&` 和 `||` 表达式应保持在一行内（常规最多 `3` 个逻辑项，`if (...)` 直接条件最多 `2` 个逻辑项）。一旦多逻辑项表达式跨行折行——包括在 `=`、`:`、`=>`、`return` 或 `if (` 之后换行——应改写为竖排 `condition` 列表 `( - a - and/or b )`（支持 `and`、`or`、`xor`、`nand`、`nor` 以及别名 `&&`/`||`；按从上到下左结合求值，除 `xor` 外保持短路，且不能嵌套）。每个列表项须保持单行并在 **60 列** 以内（最多 `3` 个逻辑项），过长子项拆成独立的具名 `const` 绑定。单条件比较或调用折行，以及多行数组或调用实参中的单行布尔项仍合法有效。

在 `match { ... }` 中，当分支的多项条件发生折行或超过 **60 列** 时，允许并推荐直接在分支内使用内联 `condition` 列表 `( - a - and/or b ) => result`；单条件分支折行或超过 60 列，以及列表项超过 60 列时，应先拆成外层 `const` 绑定。

```zx
export type Input = {
    enabled: bool,
    cancelled: bool,
    override: bool,
    amount: u64,
    minimum: u64
}

export type Output = string

export default function (in: Input): Output {
    const can_ship = in.override || (in.enabled && !in.cancelled)

    const eligible = (
        - in.enabled
        - and !in.cancelled
        - or in.override
    )

    if (!can_ship || !eligible) {
        return "blocked"
    }

    return match {
        (
            - in.amount >= in.minimum
            - and !in.cancelled
            - and in.enabled
        ) => "approved",
        _ => "override"
    }
}
```

### match 表达式

`match` 包含两种模式：`match { ... }` 用完整布尔条件选择结果，`match value { ... }` 按目标值选择结果。`=>` 右侧是结果，`_` 是默认分支。

```zx
const shipping = match {
    discounted >= in.free_shipping_minimum => 0,
    _ => in.shipping_fee
}

const label = match status {
    "paid" => "ready",
    "pending" => "waiting",
    _ => "blocked"
}
```

条件按源码顺序检查，只计算命中分支的结果。值模式的目标只求值一次，必须为非 void 标量或枚举。必须有唯一的末尾 `_` 分支，允许尾逗号，结果类型必须一致。`&&` 与 `||` 禁止不加括号混用；当多项分支条件发生折行或超过 60 列时，使用内联 `condition` 列表 `( - a - and/or b ) => result`（单条件分支折行或超 60 列、以及列表项超 60 列时先拆成外层 `const` 绑定）。不支持链式比较与对象/元组模式解构。

### 强类型 JSON（std:json）

从 `"std:json"` 导入 `json`，无需编写 `<T>` 泛型参数即可完成静态类型的编码与解码。`json.decode(raw)` 和 `json.tryDecode(raw)` 接收 `string` 或 `u8[]`，并通过上下文静态推导目标类型：显式变量标注（`const value: Type = ...`）、函数返回 `Output`、字段或实参的期望类型，或 `const [err, value]: [_, Type] = try json.decode(raw)`。`json.tryDecode(raw)` 要求目标类型为可选类型 `T?`，解码失败时返回 `null`。

`json.encode(value)` 生成紧凑 JSON 字符串，`json.encodePretty({ value, indent })` 生成带缩进的 JSON 字符串（`indent` 为可选 `u8` 或 `u64`，默认为 `2`，上限裁剪为 `16`）。支持的类型包括：标量（`bool`、各整数位宽、`f32`、`f64`、`string`）、可选类型 `T?` 与可选字段 `name?: T`（缺失键或值为 `null` 均解码为 `null`）、列表 `T[]`、定长元组 `[A, B]`、对象与结构体（自动跳过未知字段，拒绝重复的已知字段和缺失的必填字段）、单元枚举（按变体名称字符串编解码）、标签联合（无载荷变体为变体名字符串，带载荷变体为单键对象 `{"Variant": payload}`）、`Map<string, V>`，以及用于动态子树的 `JsonValue` 逃生类型。

```zx
import json from "std:json"
import { JsonValue } from "std:json"

export enum Role {
    Admin,
    Member
}

export enum Payload {
    Empty,
    Note(string)
}

export type User = {
    name: string,
    role: Role,
    tags: string[],
    nickname?: string,
    pair: [u64, string],
    scores: Map<string, u64>,
    payload: Payload,
    extra: JsonValue
}

export type Input = { raw: string, strict: bool }

export type Output = { compact: string, pretty: string, valid: bool }

export default function (in: Input): Output {
    if (in.strict) {
        const user: User = json.decode(in.raw)

        return {
            compact: json.encode(user),
            pretty: json.encodePretty({ value: user, indent: 2 }),
            valid: true
        }
    }

    const maybe: User? = json.tryDecode(in.raw)

    if (maybe.is_null) {
        return { compact: "", pretty: "", valid: false }
    }

    return {
        compact: json.encode(maybe),
        pretty: json.encodePretty({ value: maybe }),
        valid: true
    }
}
```
