# ZX 最小语法设计文档

> 统一模块与 lib（2026-10-05）：RX 是模块内部的编排层，ZX 是逻辑层，类似同一组件的模板与逻辑。lib 以模块公共接口及实现闭包为单位，不按 RX/ZX 分类，也不以扩展源码入口作为统一方案。完整边界、实现差距及验收见 [统一库设计](2026-10-05/统一库设计.md)。

> 目标：把 `.zx` 限制为一门可快速生成、可完全静态验证、可机械转译为 Zig 的类 TypeScript 小语言。它用有限语法表达开放式业务计算，但不承担拓扑编排、不自行持有长期状态，也不具备未授权的任意系统副作用。

## 1. 语言定位

`.zx` 是 zray 的微观计算层。

它的基本模型是：

```text
Call Input → computation (with inferred State/hooks/effect rows) → Output
```

核心约束：

1. 一个可执行 `.zx` 文件只有一个公开默认导出函数；
2. 函数业务输入为 `in: Input`、输出为 `Output`，可选声明 `export type Context = { ... }` 作为第二只读对象参数（由 RX `<Provider args={{ ... }}>` 注入）；不再通过第二参数注入 Store 句柄（旧 `{ $store }` 已移除）；
3. 局部变量只能使用 `const`；
4. 函数不保存任何私有或隐式的跨调用状态；
5. 函数结束后，局部变量和调用帧全部销毁；
6. 业务失败优先作为普通输出值返回；有限错误通道仅支持静态错误集的 `throw error.<Name>` / `throw <err>` 与 `try` / `try!`，不使用动态异常对象或 `try { ... } catch`（也不新增 `using` / `defer` 关键字；`owned ref` 由编译器按作用域自动 LIFO `defer`/`errdefer` 释放）；
7. 业务数据通过 `<Call in={...}>` 传入；共享状态通过 `import { useState, useSelector, useDispatch } from "std:state"` 读写 `*.state.zx` 切片，由编译器自动推断读写集合并结合 `<Module>` 中的 `<State from="..." as="..." />` 静态校验；
8. 无状态环境能力（如 `std:fs` / `std:time` / `std:http` / `std:log`）通过 `export declare capability` Effect Module 直接导入调用，并支持 RX `<Provider>` 静态单态化替换；数据库能力仍为保留设计；
9. `.zx` 由 `zxc` 直接解析并 AOT 转译为 Zig，不依赖 TypeScript 编译器、Node.js 或 JavaScript Runtime。

`.zx` 是类 TypeScript 语法，不是 TypeScript 的完整实现。任何未列入本文白名单的语法默认不支持。

这里的“无状态”是指函数不能拥有自己的常驻变量、缓存或隐藏状态。State 为 zray 提供显式、受控的全局共享内存状态，由 `*.state.zx` 定义、Module 通过 `<State>` 声明边界、编译器生成具体状态代码。它跨调用和请求存活到应用结束，不属于函数自身，也不自动落盘或重启恢复。旧版规范已归档至 [Store 设计](archive/Store设计.md)。

> **已落地（2026-12-10 定案；2026-12-13 修订方案 A）**：[State 与 Hooks 重设计](zx_state_hooks_plan.md) 已取代旧版 Store 句柄注入：ZX 处理函数和自定义 `use*` hook 通过 `useState` / `setState` / `useSelector` / `useDispatch` 使用 State，通过 `useContext` 读取 RX `<Provider>` 注入的值，通过 `ref` / `useRef` 对接外部句柄，通过 `useRequest` / `useSignal` / `useDeadline` 获取请求上下文；位置局部状态（`useState(initial)` / `useReducer` / `useMemo`）以 RX `<Call>` 位置为身份，由编译器纳入 State 树管理。无状态环境能力（`std:fs` / `std:http` / `std:process` / `std:child_process` / `std:time` / `std:random` / `std:log` / `std:crypto/blake3` `blake3UpdateFile`）以 `export declare capability` Effect Module 直接导入调用（`import fs from "std:fs"` 等），由编译器自动推导 effect 行并支持 RX `<Provider>` 静态单态化替换（所有 hooks、State API 与能力模块一律 `import … from` 导入）。effect 行由编译器推断，不调用 hook 且 effect 行为空的函数由编译器担保为纯函数。

---

## 2. 与其他文件的职责边界

| 文件            | 职责                                                  |
| --------------- | ----------------------------------------------------- |
| 普通 `*.rx`     | Pipeline、Task、分支、并发和调用拓扑                  |
| `*.gateway.rx`  | API、RPC、Socket 等对外接口                           |
| `*.state.zx`    | 应用生命周期内的共享内存 State 切片、动作与选择器定义 |
| `*.listener.zx` | State 提交后触发的事件监听器                          |
| `*.zx`          | 不可变计算、hooks/State 读写与 Effect Module 调用     |
| `app.rx`        | 程序总体配置，内部 schema 尚未确定                    |

具体边界如下：

- 宏观分支和并发编排属于 `.rx`；
- 单个计算内部的 `if`、`switch`、`match`、`loop`、`walk` 和集合变换属于 `.zx`；
- State 在 `.rx` 的 Module 中通过 `<State from="..." as="..." />` 声明边界；编译器静态推断读写集合并绑定访问权限，实际状态在应用初始化时建立一次，模块引用不创建副本；
- RX 属性表达式可通过 `$state.<alias>...` 只读读取当前快照；ZX 通过 `useState` / `setState` / `useSelector` / `useDispatch` 读写授权 slice；
- 未在当前 Module 中声明 `<State>` 的 slice 对 `.zx` 不可见，访问时必须编译失败；
- State 的使用由共享范围和存活期决定；需要跨重启保存的数据由独立外部能力处理；
- 数据库命令（保留设计）在 `.zx` 中描述，连接、事务和实际 I/O 由 Runtime 管理。

---

## 3. 文件模型

`.zx` 只有两种文件角色：可执行文件和纯类型文件。

### 3.1 可执行文件

纯计算 `.zx` 必须遵循固定结构：

```ts
import type { Money } from "@/types/money"

export type Input = {
  price: Money
  is_vip: bool
}

export type Output = Money

export default function (in: Input): Output {
  const rate = computeRate(in.is_vip)

  return {
    amount: (in.price.amount * rate) / 100,
    currency: in.price.currency,
  }
}

function computeRate(is_vip: bool): u64 {
  return is_vip ? 80 : 100
}
```

硬性规则：

- `Input` 和 `Output` 必须显式导出；
- `Input` 和 `Output` 都可以直接使用任意受支持类型，不强制包装为对象；
- 单个值优先直接使用标量、字符串、枚举、可选值或只读列表；需要组合多个字段时再使用对象；
- `Input` 还可以包含由 Call `in` 精确传入的内置 Runtime capability；`Output` 可以是 `void` 或内置 effect 类型；
- 默认导出通常匿名。普通函数可写成 `export default function name(in: Input): Output`，在函数体内用该名称自递归，不增加具名导出；
- 第一参数名固定为 `in`；
- 可执行文件默认函数签名为 `(in: Input): Output`；若需要从 RX `<Provider capability="..." with="..." args={{ ... }}>` 接收只读层上下文，可导出对象类型 `export type Context = { ... }`，并使用第二只读参数 `(in: Input, ctx: Context): Output` 或解构 `(in: Input, { name }: Context): Output`；
- `Context` 必须是对象（Struct）类型，第二参数禁止加 `mut`，生成器函数（`Seq` / `Cursor`）与 `export extern "c"` 函数禁止声明第二参数；带有 `Context` 参数的模块禁止被普通 RX `<Call fn="..." />` 直接调用；
- 共享 State 通过 `import { useState, useSelector, useDispatch } from "std:state"` 访问，旧式 `{ store }` / `{ $store }` 第二参数与 `$name` 句柄注入已彻底移除；
- 文件内可选声明位于 `export default function` 之后的文件内私有纯函数 `function name(a: T1, ...): R { ... }`（0–5 个显式标注类型的具名位置参数，≥6 参数收束为单对象参数；禁止 `export`、`async`、泛型、`requires`/`ensures` 契约、`$store` 参数、直接/间接递归与调用默认导出函数；必须被调用，私有调用图无环；超过 6 个触发非致命 lint 提示）；除此之外不再允许其他顶层或嵌套函数（受限集合 lambda 除外）；
- 不允许具名函数导出（`export extern "c"` C-ABI 导出除外）；
- 不允许在 `.rx` 中内联 `.zx` 代码。

标量可以直接作为完整契约：

```ts
export type Input = u64

export type Output = bool

export default function (in: Input): Output {
    return in.is_positive
}
```

### 3.2 Call 输入与 State / Hooks 访问

普通业务数据通过 Call 的 `in` 映射传入。共享应用 State 与局部状态不再通过 `{ $store }` 或隐式 `$store_*` 句柄注入，而是通过显式导入 `std:state` hooks（`useState` / `setState` / `useSelector` / `useDispatch`）读写由 `*.state.zx`（`createState`）定义的 slice：

```ts
import { useState } from "std:state"

import counter from "./counter.state"

export default function (in: Input): Output {
  const [current, set_current] = useState(counter)

  set_current({ ...current, count: current.count + in.increment })

  return current.count + in.increment
}
```

编译器沿整个调用图自动推断 State 读写集合与 effect 行，并结合 RX `<Module>` 中声明的 `<State from="..." as="..." />` 边界与 `<Provider>` 根覆盖静态证明访问合法性（未声明边界访问在编译期直接拒绝）。

- `useState(slice)` / `useSelector(selector)` 读取当前事务或当前 epoch 的无锁快照；不深拷贝未改动列表和字符串；
- `setState` / `useDispatch` 在当前事务或顶层 Call 成功后原子提交到新 epoch，失败自动丢弃；
- hook 仅允许在顶层顺序调用（禁止条件/循环内条件式调用 `use*`），且状态句柄或 `setState`/`dispatch` 不可作为一等值逃逸；
- 无状态环境能力（如 `std:fs` / `std:time` / `std:http` / `std:log`）通过 `export declare capability` Effect Module 直调（如 `import fs from "std:fs"`），并支持 RX `<Provider capability=... with=... args={...}>` 静态替换与叠加包装；包装模块可通过 `export type Context = { ... }` 与第二只读参数 `(in: Input, ctx: Context)` / `(in: Input, { ... }: Context)` 接收注入参数（旧 `{ $store }` 第二参数已彻底移除），生命周期与请求上下文分别由 `useEffect`/`useEmit` 与 `useRequest`/`useSignal`/`useDeadline` 承担。

```zx
import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(`[${name}] ${in}`)
}
```

### 3.3 纯类型文件

纯类型文件用于复用结构类型和枚举，可以导出多个类型，但不能包含执行函数或运行时变量：

```ts
export type Money = {
    amount: u64
    currency: string
}

export enum Currency {
    CNY,
    USD,
    EUR
}
```

纯类型文件是“一文件一公开函数”规则中的零函数文件（既不能包含默认导出函数，也不能定义文件内私有函数），不破坏可执行文件的公开单入口原则。

### 3.4 词法与命名约定

- 代码块使用 `{}`；
- 语句不使用 `;` 结束（仅 `throw` 后允许可选分号，其余位置使用 `;` 会报错）；
- 多行对象、列表和参数允许尾随逗号。已有换行的数组、调用和对象若只有 0–3 项、无注释且子项都能单行排版，整行含缩进和尾部标点不超过 90 列时，`zxc format` 会自动折回单行并去掉尾逗号，如 `[a, b]`、`fn(a, b)`、`{ a: 1, b: 2 }`。唯一实参必须多行时，外括号仍紧贴它，如 `foo({ ... })`。
- 词法支持 `//` 单行注释和 `/* ... */` 块注释，但本仓源码通过 `zxc lint --no-comments` 禁用注释；
- 文件名、字段名和局部变量推荐 `snake_case`；
- 导入的可调用符号推荐 `camelCase`；
- 类型和枚举使用 `PascalCase`；
- 双引号字符串仅支持 `\"`、`\\`、`\n`、`\r`、`\t`、`\0`、`\xNN` 转义；动态字符串使用反引号模板；单引号为单字节 ASCII `u8` 字符字面量（仅支持 ASCII `0–127` 与 `\'`、`\"`、`\\`、`\n`、`\r`、`\t`、`\xNN`）；
- 导出的 `Input`、`Output` 以及函数参数 `in` 是固定名称，不能重命名。

---

## 4. 最小类型系统

`.zx` 类型必须能够确定性映射到 Zig 内存布局，不提供 TypeScript 的高级类型系统。

### 4.1 标量与内置容器/向量/系统类型

ZX 共提供 11 个基础标量类型：

| `.zx` 类型                | Zig 映射      | 说明                 |
| ------------------------- | ------------- | -------------------- |
| `boolean`、`bool`         | `bool`        | `true` / `false`     |
| `u8`、`u16`、`u32`、`u64` | 同名 Zig 类型 | 无符号整数           |
| `i32`、`i64`              | 同名 Zig 类型 | 有符号整数           |
| `f32`、`f64`              | 同名 Zig 类型 | 浮点数               |
| `string`                  | `[]const u8`  | UTF-8 不可变字节切片 |
| `void`                    | `void`        | 没有业务输出         |

`number` 是 `f64` 的内建别名，`boolean` 是 `bool` 的内建别名。两种拼写分别获得相同的规范类型，不生成新的运行时包装。`number` 使用 IEEE 754 双精度浮点，可表达普通整数和小数；精确整数范围为 ±(2^53 − 1)。需要更大精确整数或固定宽度时显式使用 `u64`、`i64` 等类型。金额仍推荐最小货币单位的整数表示。

标量类型约束：

- 不提供 `usize`、`isize`、`i8`、`i16`、`u128`、`i128`；
- 不支持 `as` 类型强转；
- 移位运算（`<<` / `>>`）右操作数必须为无符号整数；
- `u8[] == u8[]` 不可直接比较，字节切片相等需使用 `bytes.equals`（`string` 支持 `==` / `!=`）。

`string` 保持 UTF-8 不可变字节序列，`void` 表示无业务输出。`Array<T>` 等价于 `T[]`，对象与元组保持静态布局。除 11 个标量外，语言已内置以下容器、SIMD 与系统原语类型：

- **键值集合**：`Map<K, V>`（字面量 `#{ k: v }`、`Map.withCapacity(n)`；只读零拷贝属性 `.size`、`.is_empty`、`.is_not_empty`、`.values: V[]`、`.keys: K[]`）与 `Set<T>`（`.size`、`.is_empty`、`.is_not_empty`、`.values: T[]`）；底层采用单块 64B 对齐列式存储，`.values`/`.keys` 直接零拷贝投影紧凑列（`m.keys[i]` 与 `m.values[i]` 一一对应，`delete` 后为末尾回填序），并在活跃视图存活期间受 `E3` 重叠借用保护，禁止对同一父容器执行 `mut` 重入或消费式改写；
- **SIMD 向量**：`Vec<T, N>`（如 `const v: Vec<u8, 16> = Vec.splat(0)`，调用省略 `<T, N>` 由目标类型推导；不提供 `Vec.from`；支持 `cond.select(a, b)` 及零参数规约属性 `.reduce_or` / `.reduce_max` / `.reduce_min` / `.reduce_add` / `.reduce_and`）；
- **数值转换**：内建属性用 `snake_case`。整数和浮点数支持 `.to_f32` / `.to_f64`，以及返回可空整数的 `.try_u8` / `.try_u16` / `.try_u32` / `.try_u64` / `.try_i32` / `.try_i64`。整数截取低位用 `.trunc_u8` / `.trunc_u16` / `.trunc_u32`。
- **系统与 C-ABI 原语**：`u32.to_f32_bits` / `u64.to_f64_bits`、`.sameStorage`、`std/src/` 限定的 `.unsafe_utf8_string`、`Atomic<T>`、`MemoryOrder`、`AlignedSlice<T, Align>`、`PageRegion`、`spinLoopHint` 以及 `export extern "c"`。

不提供 `bigint`、`symbol`、`any`、`unknown`、动态 `object`、独立 `undefined` / `null` 类型或 `never`。`null` 继续作为 `T?` 的空值；不能将任意精度 `bigint` 偷换为定宽 `i64`。

#### 按键的来源选择哈希表

内置 `Map<K, V>` 和 `Set<K>` 使用快速、确定性的非加密哈希算法 Wyhash，无需在运行时生成随机种子，适合可信的内部键。

当键来自 HTTP 请求头、查询参数或用户可控的字典等不可信输入时，应用必须使用 `std:secure_map`。其 `create` 为每个实例从 `std:random` 获取独立的 128 位随机密钥，配合 SipHash-1-3 防范攻击者利用大量哈希碰撞造成拒绝服务（HashDoS）。

### 4.2 可选值

独立可选类型使用 `T?`：

```ts
export type Output = string?
```

对象中的可选字段使用 TypeScript 风格的 `?`：

```ts
export type User = {
    id: u64
    nickname?: string
}
```

两者都映射到 Zig 的 `?T`。空值字面量为 `null`。

### 4.3 结构类型

结构类型使用对象类型字面量：

```ts
export type Address = {
    city: string
    zip_code: string
}

export type User = {
    id: u64
    address: Address
}
```

对象支持有限、明确的结构嵌套。通过 `A & B`、`A.Pick("field")` 和 `A.Omit("field")` 在编译期复用字段。对象字段在编译期确定。

### 4.4 枚举

有限状态使用扁平枚举：

```ts
export enum PaymentStatus {
    Success,
    Pending,
    Failed
}
```

枚举成员在编译期固定，不允许动态枚举或字符串联合类型模拟枚举。

### 4.5 不可变列表与消费式更新

列表使用 `T[]`，映射为 Zig 只读切片 `[]const T`：

```ts
export type Input = { item_ids: u64[] }
```

列表在 ZX 中默认不可直接修改，仅当缓冲由 `Array.withCapacity(cap)` 或 `Array.filled(len, value)` 创建（调用省略 `<T>`，由目标类型如 `const buf: u8[] = Array.withCapacity(cap)` 推导）且位于 `loop` 状态参数内通过唯一性校验时，允许原地写入 `s.buf[i] = v` 以及 `appendAssumeCapacity` / `appendSliceAssumeCapacity` / `assumeCapacitySlice`。其余情形的独占所有者可执行消费式操作；旧绑定失效：

- `.with` / `.slice` / `*AssumeCapacity` 直接返回 `T[]`；
- `.push` / `.pop` / `.concat` / `.splice` / `.reverse` / `.sort` / `.map` / `.filter` / `.reduce` 返回 `[T[], Payload]`，须显式解构：

```ts
const items = [1, 2]
const [next_items, _] = items.push(3)
```

| 操作                                | 业务值 | 约定                                                |
| ----------------------------------- | ------ | --------------------------------------------------- |
| `push(value)`                       | void   | 追加一个元素                                        |
| `pop()`                             | T?     | 空列表返回 null                                     |
| `reverse()`                         | void   | 反转顺序                                            |
| `sort()`                            | void   | 数值或字符串升序；NaN 排在非 NaN 后；不保证稳定排序 |
| `concat(other)`                     | void   | 连接同类型列表                                      |
| `splice(start, count, replacement)` | T[]    | 返回被删除元素；范围越界失败                        |

前置内建 `copy(x)`（无 `clone()` 方法）显式获得独立所有权。输入、`$state.*` 只读快照及借用的嵌套列表均保持只读；读取它们不需要 `copy`。只有要对共享容器执行消费操作时，才需要取得独占所有权。

只读提取字段时直接借用对应存储，不复制整个对象。独占对象的静态字段可分别转移，消费 `pair.left` 后仍可使用独立的 `pair.right`，但不能再次消费 `left` 或使用完整的旧 `pair`。借用对象的字段仍是借用。若某条继续执行的分支消费了值，汇合后不能再用旧绑定。

### 4.5.1 可变值语义 `mut` 与单一所有者 24B 布局

为了在不引入裸指针与 `'a` 生命周期注解的前提下消除高频热路径拷贝与冗余返回重构，ZX 提供受控的无指针可变值语义（Mutable Value Semantics）：

1. **`mut` 函数参数与 Scale A 调用点转发**：私有与导出纯 ZX 函数（非生成器、非 `State` 块、非 `extern "c"`）可声明 `mut name: Type` 参数（含 `mut` 参数的函数总参数上限为 31）。外层调用点必须在对应实参前显式写 `mut`（如 `bumpHead(mut xs, delta)`）；在 `mut` 函数或 `mut` 投影内部向下层继续转发该参数/投影时，允许按 Scale A 规则省略调用点 `mut`（如 `bumpTail(items, delta)`）。
2. **局部 `mut` 槽位投影与单次探测 Map 更新**：通过 `mut xs = buf`、`mut node = s.nodes[i]` 或 `mut bucket = s.m.get(k) ?? []` 为独占位置建立局部可变投影，可直接执行 `=`、`+=`/`-=` 等复合赋值及 `[i]` 下标写入。其中 `mut bucket = s.m.get(k) ?? init` 在代码生成层降级为 SwissTable 单次哈希探测与原地槽位更新，避免 `copy(m.get(k))` + `m.set(k, ...)` 二次探测与整桶克隆。
3. **单一所有者 24B 容器布局与确定性释放**：动态容器（`T[]` 等）采用统一的单一所有者 24 字节 `{ ptr, len, cap }` 布局，离域或覆写时由编译器自动发射确定性 `zx.drop` 回收存储；`copy(x)` 仅在确实需要保留旧值快照供后续读取时克制使用，严禁为绕开可变更新而编写单轮假 `loop`。
4. **排他性与零逃逸边界（`E1..E5`）**：
    - `E1`：只读根（`in`、`useState` 快照、`export const`、`walk` `frame` 与 `loop` 捕获的只读外层绑定）禁止作为 `mut` 传入、投影或写入；
    - `E2`：外层调用 `mut` 参数必须写 `mut`（仅 `mut` 函数/投影内部转发可省略），非 `mut` 参数禁止多写 `mut`；
    - `E3`：同一调用或活性区间内禁止重叠读取或双重 `mut` 借用（如 `step(mut xs, xs.length)`、`swap(mut a[i], mut a[j])`），编译器报告冲突位置 `line:col`；
    - `E4`：零逃逸——`mut` 绑定/投影不可经 `return` 返回，不可跨闭包（`.map`/`.parallelMap`、`async Task`）或生成器 `yield` 捕获，且不引入裸指针与 `'a` 生命周期；
    - `E5`：RX 编排边界（`<Call>`/`<Module>`/`<Loop>`）严禁调用含 `mut` 参数的 ZX 函数，RX 模块边界保持纯值进出。

```zx
export type Input = { base: u64, delta: u64 }

export type Output = { sum: u64, tail: u64 }

export default function (in: Input): Output {
    const xs: u64[] = [in.base, in.base + 1]

    mut view = xs

    view[0] = in.base + in.delta

    bumpHead(mut xs, in.delta)

    return {
        sum: xs[0] + xs[1],
        tail: xs[1]
    }
}

function bumpHead(mut items: u64[], delta: u64): void {
    items[0] += delta

    bumpTail(items, delta)
}

function bumpTail(mut items: u64[], delta: u64): void {
    items[items.length - 1] += delta
}
```

### 4.6 内置 effect 类型

本节与第 11 节为保留设计。用户已明确当前不实现数据库能力；Db、DbEffect、数据库调用及 Runtime 不计入本次实现范围，使用时应明确诊断为尚未开放。

Runtime 可以提供编译器内置的 effect 类型，例如：

```ts
Db
DbEffect<Order?>
```

`Db` 是只能由 `<Call in={...}>` 传入的受限 Runtime capability；`DbEffect<T>` 是它产生的命令描述。这些数据库内置类型由编译器内置，不需要从任何模块导入，也不能被保存到 State 或作为普通业务数据返回。

### 4.7 内建生成器类型

普通 `function` 以返回类型（可用 `Output` 别名）声明生成器。生成器不授予 State、hooks 或外部能力。需要效果时，产出命令，由调用方执行并回传结果。

| 返回类型          | 推进方式                                              | 返回的二元组                          |
| ----------------- | ----------------------------------------------------- | ------------------------------------- |
| `Seq<T>`          | 立即接入消费链，按需推送并融合                        | 无                                    |
| `Cursor<T>`       | 每次调用 `.next()`                                    | `[Cursor<T>, T?]`，以 `null` 结束     |
| `Cursor<Y, R>`    | 每次调用 `.next()`                                    | `[Cursor<Y, R>, CursorStep<Y, R>]`    |
| `Cursor<Y, R, N>` | 首次 `.start()`，此后 `.next(reply)`，其中 `reply: N` | `[Cursor<Y, R, N>, CursorStep<Y, R>]` |

`CursorStep<Y, R>` 是标签联合，`Yielded(v)` 携带产出值 `Y`，`Done(r)` 携带终值 `R`（`R` 为 `void` 时写 `Done`）。游标是单所有权的仿射值，每次推进消耗旧游标，只能继续使用返回的新游标。禁止复制、重复消费、存入 State 或 Ref、跨 `<Parallel>` 分支共享。

### 4.8 强类型零拷贝 JSON（`std:json`）

为了在不引入 `<T>` 泛型调用语法的前提下消除静态结构 JSON 的中间 `JsonValue` DOM 分配，`std:json` 提供编译期按上下文目标类型展开的单遍零拷贝编解码契约：

| 接口                      | 入参                        | 返回类型 | 核心语义                                                                                                                            |
| ------------------------- | --------------------------- | -------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `json.decode(raw)`        | `string` 或 `u8[]`          | 目标 `T` | 严格校验 RFC 8259 与 UTF-8，无转义字符串零拷贝切片，跳过未知字段，拒绝重复已知字段与缺失必填字段；失败抛有限错误                    |
| `json.tryDecode(raw)`     | `string` 或 `u8[]`          | `T?`     | 语法、类型、溢出或字段错误返回 `null`；内部 `OutOfMemory` 仍正常向上传播                                                            |
| `json.encode(value)`      | 可序列化静态类型 `T`        | `string` | 编译期按 `T` 静态布局直写紧凑 JSON（`-0.0` 归一化为 `"0"`，非有限浮点抛 `NonFiniteNumber`，深度上限 `128` 抛 `DepthLimitExceeded`） |
| `json.encodePretty(opts)` | `{ value: T, indent?: u8 }` | `string` | 直写缩进 JSON（`indent` 支持 `u8` / `u64` / `u8?` / `u64?`，默认 `2`，上限裁剪为 `16`）                                             |

- **上下文类型推导**：`json.decode` 与 `json.tryDecode` 通过 `const v: T = ...`、返回 `Output`、字段/实参期望类型或 `const [err, v]: [_, T] = try json.decode(raw)` 确定唯一目标类型；缺失目标类型或包含不支持类型（如 `Set<T>`、`Vec<T, N>`、`FixedArray`、函数、能力等）时编译期报带字段路径的诊断。
- **支持的类型闭包**：标量（`bool`、各整数位宽、`f32`、`f64`、`string`）、可空 `T?` 与可选字段 `name?: T`（缺键或 `null` 均解码为 `null`）、`T[]`、定长元组 `[A, B]`、对象/结构体、单元枚举（按变体名字符串）、标签联合（无载荷 `"Variant"` 或单键对象 `{"Variant": payload}`）、`Map<string, V>` 以及动态逃生口 `JsonValue`。
- **静态检查引导**：当 `json.parse` / `json.tryParse` 返回的 `JsonValue` 不逃逸且仅通过 `JsonValue.Object(...)` 配静态字符串字面量 `.key` 拆解时，`zxc lint` 产出 `warning[pitfall]`（`prefer-typed-json-decode`）引导迁移到 `json.decode` / `json.tryDecode`。

```zx
import json from "std:json"
import { JsonValue } from "std:json"

export type Packet = {
    id: u64,
    tags: string[],
    note?: string,
    extra: JsonValue
}

export type Input = string

export type Output = { compact: string, pretty: string }

export default function (in: Input): Output {
    const packet: Packet = json.decode(in)

    return {
        compact: json.encode(packet),
        pretty: json.encodePretty({ value: packet, indent: 2 })
    }
}
```

### 4.9 极简泛型与具名多参默认导出

为了在不引入 Trait / `where` / 运算符重载等复杂类型系统的前提下支持容器、结果枚举与通用辅助函数的静态复用，ZX 提供遵循四条铁律的编译期单态化极简泛型：

1. **声明位置**：仅 `export type Name<T, ...>`、带载荷 `export enum Name<T, ...>`、`export default function name<T, ...>(...): R` 与文件内私有 `function helper<T, ...>(...): R` 允许声明 `1..4` 个 `PascalCase` 类型参数（不得重名、不得遮蔽同模块类型，且每个参数必须被实际使用，否则报 `unused-type-param`；纯单元 `export enum` 不带类型参数）。同步统一具名默认导出支持 `0..N` 直接参数列表，并支持目录 `index.zx` Barrel 具名再导出普通与泛型 `Seq<T>` / `Cursor` 生成器。
2. **调用零 `<T>` + 双向推导**：调用点严禁写 `<T>` 类型实参（触发 `call-site-type-args` 与语法错误），类型参数 100% 由实参正向匹配与目标标注/返回类型反向合一推导；无法唯一确定时报 `cannot infer type parameter`。
3. **零 Trait / 刚性预检 + 实例化复检**：无 Trait、`where` 约束或运算符重载；定义处裸 `T` 视为不透明刚性类型（禁止 `x.foo`、`x + 1`、`x == y`）。单态化按具体类型元组跨包全局去重，并在实例化后复用 `hashableKey`、`ownership` / `validate_copy`（防止仿射 `owned ref`、`Atomic`、`PageRegion`、`Cursor` 被误 `copy`，且 `Task` 禁止传入泛型函数）与 `mut_check`。
4. **边界具体化**：RX `<Args>`、`*.state.zx` 与 `export extern "c"` 仅接受具体实例化类型（RX `<Call>` 可直接调用无 `mut` 参数的公开泛型 ZX 函数）；单态化类型嵌套深度硬上限为 `16`。

```zx
export type Box<T> = { value: T }

export enum LookupResult<V> {
    Hit(V),
    Miss
}

export type Input = u64

export type Output = u64

export default function (in: Input): Output {
    const boxed = wrap(in)
    const res = toHit(boxed.value)

    return match res {
        LookupResult.Hit(v) => v,
        LookupResult.Miss => 0
    }
}

function wrap<T>(x: T): Box<T> {
    return { value: x }
}

function toHit<V>(v: V): LookupResult<V> {
    return LookupResult.Hit(v)
}
```

---

## 5. 导入与复用

### 5.1 导入协议

| 路径形式                                         | 含义                                                                                                            | 示例                                                          |
| ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| `./`、`../`、`../../`                            | 0–2 层相对路径项目 `.zx`（`..1/`、`..2/` 由 `zxc format` 自动展开为 `../`、`../../`）                           | `import normalize from "./normalize"`                         |
| `..N/<subpath>`                                  | 数字回退 `N` 层父目录（`N >= 1` 无前导零、`N <= 64`，禁越出包根；`zxc format` 折叠 `>=3` 层 `../`）             | `import shared from "..3/domain/shared/const"`                |
| `^<dir>/<subpath>` / `^<parent>/<dir>/<subpath>` | 包内祖先目录锚点（同名祖先多处匹配时报 `ambiguous-ancestor-prefix`）                                            | `import helper from "^domain/calc/helper"`                    |
| `@/`                                             | 包或项目 `.zx` 根目录别名；API 使用 `root_dir`，CLI 使用当前工作目录或包根                                      | `import type { Money } from "@/types/money"`                  |
| `@<name>/<subpath>`                              | 100% 专属路径前缀：文件内 `import prefix <name> from "<base>"` 或 `pkg.yaml` `prefixes: { "@<name>": "<dir>" }` | `import add from "@calc/add"`                                 |
| `~<scope>/<pkg>[/<subpath>]`                     | 作用域包（替代旧 `@scope/pkg`；包名禁 `@`，与 `workspace:~` / `workspace:~scope/b@^2.0.0` 零歧义）              | `import round from "~scope/math/round"`                       |
| `<pkg>[/<subpath>]`                              | 无作用域包依赖                                                                                                  | `import render from "genz/printer/render_checked"`            |
| `std:`、`lib:`、`zig:`、`c:`                     | 标准库、已声明第三方 Zig 库、受限 Zig 内置接口与 C 头文件接口                                                   | `import fs from "std:fs"` / `import crypto from "lib:crypto"` |

项目 `.zx` 导入可以省略 `.zx` 后缀（`.state.zx` / `.listener.zx` 通过 `<path>.state` / `<path>.listener` 导入）。`.zx` 不能导入任何 `.rx` 文件，包括普通 `*.rx`、`*.gateway.rx` 和 `app.rx`。`zx:` 不是合法的导入协议。

### 5.2 允许的导入形式

类型导入：

```zx
import type { Money, User } from "@/types/models"
```

`import type` 只能读取纯类型或模块导出契约 `.zx` 文件；State 切片、选择器与动作由 `*.state.zx` 导出供 `useState` / `useSelector` / `useDispatch` 引用，`.zx` 仍需显式声明 `Input` / `Output` 契约，编译器根据调用者 Module、`<State>` 与 Call `in` 进行静态检查。

默认函数与包/协议导入：

```zx
import normalizePrice from "./normalize_price"
import shared from "..3/domain/shared/const"
import helper from "^domain/calc/helper"
import round from "~scope/math/round"
import crypto from "lib:crypto"
```

文件内局部路径前缀声明与消费：

```zx
import prefix calc from "@/domain/calc"

import add from "@calc/add"
import type { Scale } from "@calc/model"
```

`prefix` 为上下文修饰词：仅当 `import prefix <name> from "<base>"` 在 `prefix` 后紧跟标识符 `<name>` 与 `from` 时解析为局部路径前缀声明；普通默认导入 `import prefix from "./prefix"`（`prefix` 后直接接 `from`）保持完全合法。禁止 `export prefix` 与 `import type prefix`。

枚举导入：

```zx
import { PaymentStatus } from "@/types/payment"
```

### 5.3 复用边界

- 项目内函数复用仍遵循一文件一函数；
- 项目函数通过默认导入调用；
- 命名导出只用于类型和枚举，不用于定义多个 helper 函数；
- 普通函数只能调用纯函数；
- `lib:` 中会访问文件、网络、时钟、随机源或全局状态的 API 不能作为普通纯函数调用；
- 普通 Runtime 数据通过 Call 的 `in` 映射传入；共享 State 与环境能力通过 `std:state` hooks 与 `std:*` Effect Module 导入，并由编译器结合 `<State>` / `<Provider>` 静态校验；
- **包边界与路径锚点约束**：`..N/<subpath>` 与 `^<dir>/<subpath>` 严格限定在当前文件所属包根目录（`package_root`）之内，越出包根直接报跨包越界错误；`^<dir>/` 在包内祖先链命中多个同名目录时由编译器与 `zxc lint` 报 `ambiguous-ancestor-prefix`，需写成 `^<parent>/<dir>/<subpath>` 消歧；
- **局部前缀无链式与禁遮蔽约束**：`import prefix <name> from "<base>"` 的 `<base>` 禁止指向 `std:`/`zig:`/`c:`，禁止链式引用同一文件内声明的另一个局部 `prefix`；不得与同文件或所属包 `pkg.yaml` `prefixes` 中的 `@<name>` 冲突（否则报 `prefix-shadow-conflict`），声明后未在当前文件使用报 `unused-prefix`；
- **禁手写深层相对路径**：`>=3` 层原始 `../../../` 触发 `error[deep-relative-import]`，应改用 `^<dir>/`、`..N/`、`@/` 或 `@<name>/`；
- **5 组导入排序（`zxc format` 自动校验与排序）**：`import prefix` → `std:` / `zig:` / `c:` / `<pkg>` / `~scope/pkg` → `@/` / `@<prefix>/` / `^<dir>/` → `..N/` / `../../` / `../` / `./` → `import type`；
- 导入任何 `.rx` 配置文件都属于编译错误；
- 动态导入、运行时模块解析和循环依赖不进入最小语法。

---

## 6. 值、表达式与操作符

### 6.1 字面量

支持：

- 整数（十进制与 `0x...` 十六进制，也支持 `0b` 二进制与 `0o` 八进制）和浮点数字面量；
- ASCII 字符字面量 `'a'`（仅单引号 ASCII `0–127` 与 `\'`、`\"`、`\\`、`\n`、`\r`、`\t`、`\xNN`，固定类型 `u8`，可按整数 Lattice 无损隐式拓宽）；
- `true`、`false`；
- 双引号字符串（仅支持 `\"`、`\\`、`\n`、`\r`、`\t`；支持零拷贝隐式视图转换为只读 `u8[]`，无目标类型处可用显式 `: u8[]` 或 `.bytes`，禁止反向 `u8[] -> string`）；
- 模板字符串；
- `null`；
- 对象字面量、列表字面量与 Map 字面量 `#{ k: v }`；
- 一维 `export const` 标量/枚举数组及纯常量文件 `*.const.zx`（禁止包含函数）。

```ts
const active = true
const ch: u8 = 'a'
const mask: u32 = 0xff
const header: u8[] = "GET "
const label = `ORDER-${in.order_id}`
const result = { id: in.order_id, active: active }
const ids = [1, 2, 3]
const scores = #{ alice: 100, bob: 90 }
```

`match` 与 `switch` 整数/字符分支同时支持常量端点包含式区间模式 `lo..hi`（`lo <= hi`，校验分支重叠）及编译期整型/字符常量折叠（如 `case ascii_a + 1:`）。

### 6.2 访问表达式

```ts
in.user.id
in.items[0]
in.items.length
```

对象字段和列表元素都是只读值。由 `$state.*` 只读快照或 `useState` / `useSelector` 取得的当前视图同样不可原地修改。

### 6.3 操作符

| 类别      | 操作符                                              |
| --------- | --------------------------------------------------- |
| 算术      | `+`、`-`、`*`、`/`、`%`                             |
| 回绕/饱和 | `+%`、`-%`、`*%`、`-\|`（不提供 `+\|`、`*\|`）      |
| 位运算    | `&`、`\|`、`^`、`~`、`<<`、`>>`（右操作数须无符号） |
| 比较      | `==`、`!=`、`<`、`<=`、`>`、`>=`                    |
| 逻辑      | `!`、`&&`、`\|\|`                                   |
| 条件      | `condition ? a : b`                                 |
| 空值回退  | `value ?? fallback`                                 |

混用不同操作符家族（如位运算与算术/逻辑，或 `??` 与 `&&` / `||`）时必须显式加括号；`&&` 与 `||` 同样严禁无括号混用（ZX/RX 解析器与 `zxc lint` 对 `a || b && c`、`a && b || c` 及单个 `condition` 列表项内混用均报 `"&& cannot be mixed with || without parentheses"`，须显式加括号、拆为独立 `const` 绑定或拆为 `condition` 列表独立项）。字符串支持 `==` 和 `!=`（由 `zxc` 转译为 Zig 字节切片比较）；`u8[]` 相等比较须使用 `bytes.equals`。

#### 条件列表与多行逻辑表达式

`if` 直接条件最多 2 个逻辑项（写成 `if (( - a - and b ))` 时仍受最多 2 项限制），普通布尔表达式最多 3 个逻辑项（含括号内）；超过时须声明具名 `const` 布尔变量或使用竖排 `condition` 列表 `( - a - and/or b )`。

- 条件列表支持 `and`、`or`、`xor`、`nand`、`nor`（`&&`、`||` 分别为 `and`、`or` 的别名），严格从上到下左结合，保留短路与非空收窄。
- 列表内每项必须单行且宽度 ≤60 列（UTF-8 列数，不含缩进、`-` 与连接词），最多含 3 个逻辑子项（且禁止无括号混用 `&&` 与 `||`）；超 60 列或跨行的项必须拉平为外层具名 `const` 绑定，禁止嵌套条件列表。
- **多行逻辑表达式禁令（`multiline-logical-expression`）**：含 ≥2 个逻辑项的 `&&`/`||` 表达式在运算符处折行、包含跨行操作数，或在 `=` / `:` / `=>` / `return` / `if (` / 独立 `(` 后换行时，`zxc lint` 报错并要求改用竖排条件列表 `( - a - and/or b )`；单布尔项换行（如 `const eq =\n    sameText(...)` 或 `a ==\n    b`）及多行数组/元组/多参调用内保持单行的 `a && b` 项豁免。

#### `const expression` 表达式列表

算术、位运算或空合并的中缀表达式在运算符处折行（如 `a +\n    b`）时，`zxc lint` 报 `error[shortcut]`（`multiline-binary-expression`）。长表达式可绑定到具名常量，括号内首行写 `- 初值`，后续各行写 `- 连接词 操作数`。

```zx
export type Input = { preferred?: u64, backup?: u64, fallback: u64 }

export type Output = u64

export default function (in: Input): Output {
    const value = (
        - in.preferred
        - coalesce in.backup
        - coalesce in.fallback
    )

    return value
}
```

同一列表只用一个家族的小写连接词，不接受 `- +`、`- &`、`- ??` 等符号别名。

- 算术（左结合）：`add`、`sub`、`mul`、`div`、`rem`、`wrap_add`、`wrap_sub`、`wrap_mul`、`sat_sub`。
- 位运算（左结合）：`bit_and`、`bit_or`、`bit_xor`、`shl`、`shr`。
- 空合并（右结合）：`coalesce` 等价于 `a ?? (b ?? c)`，按 `T? ?? T -> T` 从上到下求值，遇到首个非空值即停止。

至少 2 项，每项单行，含缩进、`-` 和连接词的整行 ≤90 列。表达式列表与条件列表都不能嵌套。项内仍按普通表达式优先级计算。解析器直接构造等价的二元表达式，不新增 IR 节点种类或运行时开销。

### 6.4 对象构造与更新

对象只能通过一次性构造产生。允许在对象字面量中展开旧值，生成一个新对象：

```ts
const next_state = {
  ...in.state,
  cursor: in.state.cursor + in.batch_size,
  meta.updated: true,
}
```

嵌套子字段更新可直接写点路径展开（如 `{ ...s, a.b: v }`），无需逐层展开外层字段。对象展开不会修改 `in.state`，而是创建一个新的不可变值。普通对象禁止属性赋值：

```ts
in.state.cursor = 10
```

唯一需要更新共享状态时通过 `std:state` 提供的 `setState` / `useDispatch`（及位置局部 `useState` / `useReducer` / `useRef`）提交，见第 7.5 节和第 10 节。

### 6.5 函数调用

项目内默认函数接收一个与 Input 类型匹配的参数，Input 可以是标量、对象或列表；Input 为 void 时允许无实参调用：

```ts
import normalizePrice from "./normalize_price"

const normalized_price = normalizePrice({
  amount: in.amount,
  currency: in.currency,
})
```

文件内私有纯函数允许声明 0–5 个具名位置参数；具名默认导出函数同样支持 `0..N` 直接参数列表（例如 `export default function get<K, V>(...): V?`），与经典的单参数 `(in: Input): Output` 契约并存。`std:*` / `zig:*` / `lib:*` 提供的编译器已知 API 拥有各自固定签名，其中 State hooks 与 Effect Module 的 effect 行与权限由编译器沿调用图自动推断。

---

## 7. 语句与局部控制流

最小语句集合包括：

1. `const` 声明；
2. `if / else`；
3. `switch / case / default`；
4. `return`；
5. `loop` / State hooks 更新调用；
6. 生成器内的 `yield` 与 `yield ...`。

### 7.1 const

```ts
const base_price = in.raw_price
const final_price = in.is_vip
  ? (base_price * 80) / 100
  : base_price
```

变量声明后不能重新赋值。`let`、`var`、`++`、`--` 和复合赋值全部非法。

导出的契约必须显式标注类型；局部 `const` 可以由其初始化表达式进行简单、唯一的类型推导。如果推导存在歧义则编译失败，不进入复杂类型推导。

### 7.2 if / else

`if` 用于局部业务判断，可以直接返回，但不能依赖可变变量累积状态：

```ts
if (!in.enabled) {
  return { ok: false, error: ErrorCode.Disabled }
}

return { ok: true, value: in.value }
```

### 7.3 switch

`switch` 用于枚举或有限标量匹配：

```ts
switch (in.status) {
  case PaymentStatus.Success:
    return { label: "paid" }
  case PaymentStatus.Pending:
    return { label: "pending" }
  default:
    return { label: "failed" }
}
```

### 7.3.1 match 表达式

ZX 采用双模式 `match` 表达式：无操作数时按完整布尔条件选择结果，有操作数时按目标值选择结果，`_` 表示默认分支。它用于局部赋值或返回，不要求新增可变变量，也不替代 RX 的业务编排。

```ts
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

编译器支持这两种形式。必须有唯一的末尾 `_`，匹配项按顺序检查，结果类型统一，值模式的目标只求值一次。单行且 ≤60 列（≤3 个逻辑项）的条件分支可直接书写 `&&` / `||`（禁止无括号混用）；当多项条件跨行或超过 60 列时，允许并优先在分支左侧直接写内联条件列表 `( - a - and/or b ) => ...`（列表内超 60 列的单项须拉平为外层 `const` 绑定），单逻辑项跨行/超 60 列或分支左侧出现 `expression` 列表时必须拉平提取为外层具名 `const` 绑定。完整实现契约见 [ZX match 设计](zx_match设计.md)。

值模式把主体与模式的求值结果比较。在 `match value` 中，模式不能写主体自身、`value == true`、`value == false`、`value == expr` 或 `value != expr`（交换两侧也禁止），否则 `zxc lint` 报 `error[shortcut]`。对布尔值，`flag == (flag == true)` 在 `flag` 为真、假时都成立，`flag == (flag == false)` 则恒假。要区分真假，直接写 `match flag { true => A, _ => B }`。自动改写可能改变结果，因此格式化器不替换模式。

上例的 `status` 只求值一次。若 `match { ... }` 至少有两个非默认分支，且每个条件的顶层都是同一无副作用主体 `S` 的等值比较（`S == a` 或 `a == S`），当 `S` 属于 `Scalar`（含 `string`、`bool`、整数）、`Enumeration`、`ErrorSet` 或 `TaggedUnion` 时，须写成 `match S { a => ..., b => ..., _ => ... }`，否则 `zxc lint --semantic` 报 `error[shortcut]`。

`Optional`（`T?`）、`List`（`u8[]`）、`Object`、`Tuple`、有副作用的调用、不同主体或混合条件（`&&`、`||`、`!=`、大小比较）保留条件式 `match { ... }`（含分支左侧内联 `( - a - and/or b ) => ...` 条件列表）。

### 7.4 return

- 普通函数中非 `void` Output 的每条可达路径都必须返回值；
- 普通函数返回值必须与 `Output` 完全匹配；
- `void` 函数可以使用 `return`，也可以在函数末尾隐式结束；
- 每次 return 返回一个值；多个业务结果可以组成对象或显式元组。

### 7.5 State 更新与原子提交

```ts
const [state, set_state] = useState(counter)

set_state({
    ...state,
    count: state.count + 1
})
```

新状态或动作载荷必须与对应 slice 契约一致。更新先暂存于当前请求/事务视图，在单次 Call 或 `<Transaction>` 成功返回时原子发布新 epoch，失败自动丢弃，不保留已释放调用 arena 指针。

### 7.6 生成器控制流

- `Seq<T>` 和 `Cursor<T>` 用 `yield v` 产出元素，函数结束即停止。带终值的游标用 `return r` 完成，返回值类型为 `R`。
- 双向游标支持表达式 `const reply = yield request`。执行暂停，调用方用 `.next(reply)` 恢复，表达式取值为传入的答复。
- `yield ...sub(args)` 转发子生成器的产出。游标委托还转发答复，`const r = yield ...sub(args)` 接收子游标的终值（`R` 非 `void`）。委托链必须无环。

---

## 8. 集合变换

最小集合操作与查找/追加原语包括：

| 操作        | 签名                  | 语义                                                                                |
| ----------- | --------------------- | ----------------------------------------------------------------------------------- |
| `map`       | `T[] → [U[], void]`   | 把每个元素映射为新元素，返回等长新列表（结果在 `.value`）                           |
| `filter`    | `T[] → [T[], void]`   | 保留满足条件的元素，返回新列表（结果在 `.value`）                                   |
| `reduce`    | `T[] → [T[], A]`      | 把列表归约为一个值（归约结果在 `.result`）                                          |
| `find`      | `T[] → T?`            | 返回第一个满足断言的元素（借用视图，零拷贝，提前终止），无匹配返回 `null`           |
| `findIndex` | `T[] → u64?`          | 返回第一个满足断言的元素下标（提前终止），无匹配返回 `null`                         |
| `indexOf`   | `T[] / string → u64?` | 按值相等查找（支持标量、`string`、枚举及字节级 `string.indexOf(b)`），无匹配 `null` |
| `includes`  | `T[] / string → bool` | 按值相等判断是否包含（支持可比较 `T[]` 及字节级 `string.includes(b)`），提前终止    |
| `append`    | `T[] → [T[], u32]`    | 末尾追加元素并返回新列表与追加前下标（`u32`）；长度超过 `u32` 上限时抛 `TableFull`  |

```ts
export type Input = { scores: u64[] }

export type Output = u64[]

export default function (in: Input): Output {
    const scores = copy(in.scores)

    return scores
        .filter((score) => score >= 60).value
        .map((score) => score + 10).value
}
```

集合 lambda 是唯一允许的内联函数形式，并受到严格限制：

- 只能出现在 `map`、`filter`、`reduce`、`find`、`findIndex` 等集合操作参数位置；
- 内联集合 lambda **可以只读捕获**外层局部变量和 `in`，但不能修改外层绑定，也不能逃逸；
- 类型、枚举和已导入纯函数的静态名称解析不属于变量捕获，不创建运行时环境；
- 不能赋值、逃逸、保存或作为返回值；
- 不能执行 effect；
- 不能递归。

`forEach` 不进入最小集合，因为它依赖副作用才能产生价值。`zxc` 可以把连续的 `filter + map + reduce` 融合为一个 Zig 循环，并在满足类型条件时生成 SIMD；对任意切片源（含 `T[]`、`m.values`、`m.keys`、`s.values`）上的单消费、不逃逸 `.filter(pred).value.length` / `.is_empty` / `.is_not_empty`，编译器同样会自动融合为零分配无分支计数循环或短路扫描。这些属于编译优化，不改变源码语义。

生成的 Zig 可以在编译器控制的局部实现中使用循环和临时可变计数器；不可变约束作用于 `.zx` 源码和用户可观察语义，而不是限制编译器选择底层机器实现。

### 8.1 结构化遍历原语（walk）

对树与有向无环图的多阶段前/后序遍历使用内建 `walk` 原语（编译器在分析器阶段全量降低为现有 `Scope` + `Iteration` IR，零新表达式节点、零隐式递归）：

```ts
const out = walk({
  state: init_state,
  node: root,
  context: root_ctx,
  local: init_local,
}, {
  limit: max_depth, // 可选 u64，超限抛 WalkDepthExceeded（可用 try 捕获）
  step: frame => match {
    descend => {
      state: frame.state,
      local: next_local,
      next: Walk.Visit({ node: child, context: child_ctx }),
    },
    _ => {
      state: updated_state,
      local: frame.local,
      next: Walk.Done(agg(frame.values)),
    },
  },
})
```

- `step` 在每次访问栈顶帧时接收 `{ state, node, context, local, values }`，并返回 `{ state, local, next }`（可调用同文件内私有纯函数，不可捕获修改外层绑定）；
- `Walk.Visit({ node, context })` 将更新后的当前帧与新子帧压栈并刷新子帧的 `values` 栈帧起始偏移 `base`（子帧初值固定为初始 `local`）；
- `Walk.Done(value)` 弹出当前帧、将 `values` 截断回 `base` 并压入子节点返回值 `value`；`frame.values` 始终提供当前节点直接子节点已完成结果的只读零拷贝切片；
- 返回 `{ state, value }`；`limit` 超限抛出有限错误 `WalkDepthExceeded`（不重映射为 OOM），可直接使用 `try walk(...)` 捕获。`walk` 与 `Walk` 在全局命名空间不设为保留关键字，`Walk.Visit`/`Walk.Done` 仅在活跃 `walk` 的 `step` 上下文内解析。

---

## 9. 错误处理与错误作为值

业务失败优先作为普通 `Output` 返回；有限错误通道支持 `throw error.<Name>` / `throw <err>`、`const [err, val] = try ...`（平坦双槽）与 `try!`（无空格），`loop` 的 `next` 与 `walk` 的 `step` 支持直接 `throw`，`cursor` 块内仍禁止 `throw`，仍禁止动态异常对象与 `try { ... } catch` / `finally`：

```ts
export enum ErrorCode {
    InsufficientBalance,
    AccountLocked
}

export type Input = { balance: u64, amount: u64 }

export type Output = { ok: bool, remaining_balance?: u64, error?: ErrorCode }

export default function (in: Input): Output {
    if (in.amount > in.balance) {
        return { ok: false, error: ErrorCode.InsufficientBalance }
    }

    return { ok: true, remaining_balance: in.balance - in.amount }
}
```

这样 `.rx` 可以像判断普通字段一样，根据 `$ctx.result.ok` 或 `$ctx.result.error` 选择分支。

需要区分两类失败：

- **业务失败**：属于 `Output`，必须显式建模并正常返回；
- **有限类型化错误通道**：支持通过 `throw error.<Name>` 或 `throw <err>`（`<err>` 须为有限错误集类型，通常源自 `const [err, value] = try ...` 判空窄化）提前退出，或使用 `try!`（无空格）向上传播（`core/error_effects` 静态推导全量错误集合并合并至外层 `try` / Zig `error{...}!T`，触发出错路径时跳过事务提交与 `Output` 包装）；禁止动态异常对象、`try { ... } catch` 或 `finally`。在 `throw` 与 `try` 早退路径上，局部 `owned ref` 绑定会自动按 LIFO 顺序 `errdefer`/`defer` 释放；手写 `const [err, v] = try ...` 后紧跟仅调用已注册 `owned ref` `dispose(...)` 并重抛 `err` 的 `if (err != null)` 会触发 `zxc lint --semantic` 警告 `redundant-manual-ref-dispose-try`（建议改用 `try!` 或交由编译器自动释放）。

---

## 10. State 与 Hooks 运行时语义

应用级共享 State 切片归属应用根实例（或 `<Provider state={...}>` 指定根），普通 ZX 模块不持有隐藏全局可变变量。编译器静态解析 `<State>` 能力边界与 `useState`/`setState`/`useSelector`/`useDispatch` 调用并生成无锁三纪元读取、per-slice 增量疏散压缩与事务提交代码：

1. 读取通过当前 epoch 无锁快照借用切片；未写入前看到快照视图，同一事务内更新后可实现 read-your-writes；
2. 不可变对象展开仅更新变化字段，未修改的列表共享只读切片，不做默认深拷贝；
3. 单次 Call 顶层或 `<Transaction>` 成功返回时原子发布新 epoch 与版本槽位，检测并拒绝并发冲突；
4. 失败时回滚丢弃本次事务暂存更新（含副作用 `useEffect` / `<Emit>` 不触发）；
5. 支持位置局部状态（`useState(initial)` / `useReducer` / `useMemo`）与 `owned ref` / `useRef` 确定性资源生命周期管理；
6. 状态仅跨调用与请求保留于内存，不自动生成配置同步、文件锁、磁盘快照或重启恢复逻辑；旧规范已归档至 [Store 设计](archive/Store设计.md)。

编译期通过生命周期分析保证长期状态只晋升持久存储（`promote_T`）与受控疏散（`SliceArena`），绝不悬挂已释放的请求 arena 指针，且不引入通用引用计数框架或专有动态 runtime。

### 10.1 `owned ref` 确定性自动释放与 `createRef` 作用域形态

zray 不新增 `using` 或 `defer` 关键字；资源释放完全基于 `.d.zx` 类型声明与静态作用域分析降级为普通 Zig `defer`/`errdefer`（零运行时、零引用计数、零动态表）：

- **静态析构绑定**：`.d.zx` 中 `export declare ref Name { ownership: owned, dispose: closeFn, sync?: bool }` 绑定唯一的非抛错析构函数 `dispose: (x: Name) -> void`（`sync` 默认 `false`）。
- **局部确定性 LIFO 释放**：直接持有、`T?` 包装或嵌套在结构体/元组/数组中的 `owned ref` 局部 `const` 绑定（以及未返回的 RX `$ctx.*` 步骤），在块/循环迭代退出与 `throw`/`try` 早退时按严格 LIFO 顺序自动释放。
- **借用、所有权转移与覆写**：非 `dispose` 调用只读借用 `owned ref`；返回或移动时转移所有权（保留 `errdefer` 或零堆开销栈 bool 守卫 `var __zx_ref_live_* = true`）；显式调用 `dispose(x)` 提前消费且块退出不重复关闭；覆写持有 `owned ref` 的 `mut` 或 `loop` 状态槽位时会先释放旧句柄。
- **静态拒绝**：禁止 `copy(owned_ref)`、释放后使用（use-after-dispose）、重复释放（double-dispose），以及在 `parallelMap` 或 RX `<Parallel>` 分支间共享 `sync: false`（默认）句柄。
- **`createRef` 三种形态**：纯作用域槽位 `createRef<TxConn>({ dispose: closeTx })`（0 字节全局状态、无全局 `init`）、参数化作用域工厂 `createRef({ init: (prefix: string) => fsNative.mkWorkDir(prefix), dispose: removeWorkDir })`，以及仍可被 `<Provider ref="...">` 遮蔽的全局单例 `createRef({ init: () => ..., dispose })`。与 RX `<Provider ref="...">` 的包裹/自闭合语义及并发/悬垂检查见 [RX 设计文档](rx_design_doc.md#33-module-级-state-能力声明state--provider--dispatch--transaction)。

`.d.zx` 声明（片段）：

```zx
export declare ref TxConn {
    ownership: owned,
    dispose: closeTx
}

export declare function closeTx(tx: TxConn): void
```

`*.state.zx` 作用域槽位与工厂（片段）：

```zx
export const currentTx = createRef<TxConn>({ dispose: closeTx })

export const workDir = createRef({
    init: (prefix: string) => fsNative.mkWorkDir(prefix),
    dispose: removeWorkDir
})
```

---

## 11. 数据库 effect

本节为未开放的保留设计，当前不实现数据库操作。未来数据库操作属于 `.zx` 的受控能力，但函数不能持有连接或直接执行 I/O。RX 通过 `in` 只传入当前 Call 需要的 `ctx.db` capability；`.zx` 返回数据库 effect 描述，由 Runtime 解释执行。

### 11.1 查询示例

```xml
<Call
  fn="query_order"
  in={{ order_id: $in.order_id, db: $ctx.db }}
/>
```

```ts
import type { Order } from "@/types/order"

export type Input = {
  order_id: u64
  db: Db
}

export type Output = DbEffect<Order?>

export default function (in: Input): Output {
  return in.db.queryOne<Order>(
    "SELECT order_id, amount, status FROM orders WHERE order_id = $1",
    [in.order_id],
  )
}
```

`in.db.queryOne<Order>` 是通过 `in` 精确传入的编译器内置 effect 构造器，不属于用户泛型调用语法（用户调用点始终禁止写 <T>）。它只生成有类型的命令描述，不在函数内打开连接或执行 SQL。

### 11.2 最小数据库能力

| 能力                | 作用                                |
| ------------------- | ----------------------------------- |
| `Db.queryOne<T>`    | 查询零或一条记录                    |
| `Db.queryMany<T>`   | 查询多条记录                        |
| `Db.insert<T>`      | 插入并返回结果                      |
| `Db.update<T>`      | 更新并返回结果                      |
| `Db.delete<T>`      | 删除并返回结果                      |
| `Db.transaction<T>` | 把多个数据库命令组成一个事务 effect |

Runtime 负责：

- 连接池；
- 参数绑定和 SQL 注入防护；
- 事务开始、提交和回滚；
- 非阻塞执行和取消；
- 把 effect 的解析结果交给 `<Call>` 的 `out`；
- 释放所有数据库资源。

数据库 effect 与 State 写入不得出现在同一个 `.zx` 调用中。需要“查数据库 → 计算 → 更新 State”时，应拆成多个 RX Call，从而让数据库执行和 State 提交保持可验证边界。

除通过 `in` 传入的 `Db` 外，网络、文件、时钟、随机数等 Runtime 能力只有在单独完成设计后才能加入；在 `.zx` 中书写未知的全局名称不能获得新权限。

---

## 12. 并发模型

当前 `.zx` 支持结构化任务并发表达式 `async` / `await` / `cancel` 与线性 `Task` 句柄（任务句柄须显式消费，不可逃逸或重复 await/cancel），但不提供：

- JavaScript `Promise` 与 `async function` 函数染色声明；
- `parallel`；
- `parallelMap`；
- `race`；
- 裸线程、锁、Fiber 或自定义调度器对象。

多个独立业务步骤的并发由普通 RX 的 `<Parallel>` 表达。`.zx` 集合操作保持确定性的顺序语义，`zxc` 可以在不改变结果的前提下自动进行循环融合、SIMD 或安全并行化。

数据库 effect 在源码中仍是普通返回值。Runtime 可以使用 Fiber、事件循环或线程池执行它，但这些实现细节不会进入 `.zx` 语法，也不会造成函数染色。

---

## 13. 内存与生命周期

开发者不能在 `.zx` 中创建或传递 allocator。

`zxc` 和 Runtime 负责：

- 标量和小结构的栈/寄存器布局；
- 字符串模板、列表变换和序列化所需的 Arena 分配；
- 把输出生命周期提升到当前 Call/Pipeline 所需范围；
- Pipeline 结束后统一释放 Arena；
- effect 资源的申请、取消和释放。

`.zx` 禁止返回：

- 原始指针；
- allocator；
- 文件句柄；
- Socket 或数据库连接；
- 线程、Fiber、锁；
- 指向局部调用帧的引用。

函数调用结束后不留下模块级变量、缓存、连接或后台任务。通过 `setState` / `useDispatch` 成功提交的状态属于应用实例的共享 State，不属于函数调用帧。

---

## 14. 明确禁止的语法

### 14.1 可变状态

- `let`、`var`；
- 重新赋值（仅 `loop` 状态参数内的唯一可写缓冲 `s.buf[i] = v` 为受控例外）；
- 普通对象的属性或非受控索引赋值；
- `++`、`--`、`+=` 等复合赋值；
- 函数自行持有的可变全局变量、静态变量、单例和隐藏缓存；应用级共享状态必须通过 `*.state.zx` 与 `<State>` 显式声明。

旧版 `{ $store }` / `$store.*` 语法已完全退役并禁止使用。

### 14.2 TypeScript 复杂类型

- `any`、`unknown`；
- 复杂泛型系统（Trait / where 约束、调用点 <T> 实参、运算符重载、高阶类型、comptime/反射；仅支持四铁律编译期单态化极简泛型）；
- 复杂联合类型；
- 对象交叉以外的交叉类型；
- `interface extends`、类继承；
- `keyof`、`typeof`、条件类型、映射类型；
- 用户定义的类型运算；
- 函数重载和隐式公共契约推导。

对象类型支持 `A & B`、`A.Pick("field")` 和 `A.Omit("field")`。这些表达式解析为普通对象类型。`&` 合并字段，同名字段必须具有相同类型。`.Pick()` 和 `.Omit()` 接受静态字符串字段名，保留字段原有类型及可空性。

### 14.3 对象与运行时模型

- `class`、`this`、`new`、原型链；
- getter/setter 对象成员；
- 装饰器；
- 反射、`eval`、动态属性；
- 动态 import 和 CommonJS 模块加载。

这里禁止的是用户定义对象成员中的 getter/setter，不影响 RX `$state.*` 只读视图与 `std:state` hooks。

### 14.4 控制流与函数

- 动态异常对象（`throw "msg"` / `new Error()`）、`try { ... } catch`、`finally`（仅支持有限静态错误集的 `throw error.<Name>` / `throw <err>` 与 `const [err, val] = try ...`）；
- `for`、`while`、`do while`；
- 私有函数和生成器递归、互递归或跨文件循环调用（树和 DAG 用 `walk`）；
- 闭包捕获和可逃逸 lambda；
- 嵌套函数、具名函数导出以及导出多个函数（文件内私有纯函数允许，禁止导出与递归）；
- `function*`、`yield*` 及生成器外的 `yield`；
- `Promise` 与 `async function` 函数声明（允许表达式级 `async` / `await` / `cancel` 与线性 `Task` 句柄）。

### 14.5 隐式能力

- 在未于 `<Module>` 声明 `<State>` 的作用域中读取或写入该 State 切片；
- 在条件/循环分支内有条件地调用 `use*` hooks，或将 State 写能力函数逃逸出作用域；
- 在 `createSelector` / `reducer` / `updater` / 私有纯函数内执行 State 写操作或 Effect Module 副作用；
- 在已退役旧语法中使用 `$store`、`setter` 或 `{ $store }`；
- 直接读写底层裸指针或未声明 capability 的文件、网络、时钟或随机源；
- 使用 `zx:` 或其他伪造协议导入 Runtime 能力；
- 绕过 RX `<Parallel>` / `<Task>` 自行启动未受控裸线程或隐式共享可变状态；
- 调用未经允许的 `zig:` / 第三方副作用 API。

---

## 15. 编译期检查

`zxc` 至少执行以下检查：

1. 文件角色只能是可执行文件、纯类型/导出文件或 `*.state.zx` / `*.listener.zx`；
2. 可执行文件导出 `Input`、`Output` 与默认函数（或带 `0..N` 直接参数列表与可选 `<T, ...>` 类型参数头的具名默认导出）；若定义了文件内私有纯函数，须位于默认导出之后、声明 0–5 个具名位置参数、支持可选 `<T, ...>` 类型参数头、呈无环 DAG 且均被默认导出可达调用；
3. 默认函数签名使用 `(in: Input): Output`、具名默认导出直接参数列表 `name<T, ...>(...): R`，或可选第二只读对象参数 `(in: Input, ctx: Context): Output` / `(in: Input, { ... }: Context): Output`（须导出对象类型 `Context`，禁止 `mut`、生成器与 `extern "c"`，仅由 `<Provider args>` 注入，不支持旧 `{ $store }` 参数）；
4. `Input` 和 `Output` 都是受支持的有效类型，不要求对象结构；
5. 所有非 `void` 路径都返回与 `Output` 匹配的值；
6. 只出现允许的类型、语句、表达式和操作符；
7. 所有局部绑定均为 `const`（允许受控 `loop` 状态参数更新与显式可变引用除外），不存在任意变量重新赋值；
8. 项目函数导入不存在循环依赖；
9. 所有项目文件导入都指向 `.zx` / `.state` / `.listener`，不存在任何指向 `.rx` 的依赖；
10. 枚举与标签联合 `switch` 的覆盖情况可静态确定；
11. 集合 lambda 无捕获、不逃逸且不产生受禁副作用；
12. 所有 hooks 与无状态环境能力（Effect Module）必须从 `std:*` / 本地模块显式导入，且效应边界在 `<Module>` `<State>` / `<Provider>` 下合法；
13. State 读写集合由编译器自动推断，`<Parallel>` 并发切片冲突与 `<Transaction>` 语义静态校验；
14. `createSelector`、`reducer`、`updater` 与私有纯函数严格保持无写入与无环境副作用；
15. 输出与写入提升符合所有权与生命周期契约，不包含非法悬挂引用；
16. 数据库 effect 与契约类型一致（保留边界）。

编译错误应包含文件、行列、规则编号、实际语法和允许的修复方式，使 AI 能根据诊断直接重写失败文件。

---

## 16. 最小语法总览

下面是面向实现的简化语法轮廓，不替代正式 parser grammar：

```text
ExecutableFile := Import* ExportConstDecl* TypeDecl* InputDecl ContextDecl? OutputDecl DefaultFunction PrivateFn*
TypeOnlyFile   := ImportType* ExportConstDecl* ExportedType+
ConstOnlyFile  := ExportConstDecl+

TypeParams     := "<" PascalIdent ("," PascalIdent)* ">"
TypeDecl       := "export type" PascalIdent TypeParams? "=" Type
                | "export enum" PascalIdent TypeParams? "{" EnumMember+ "}"
ExportConstDecl:= "export const" Identifier (":" Type)? "=" ConstExpr
InputDecl      := "export type Input =" Type
ContextDecl    := "export type Context =" ObjectType
OutputDecl     := "export type Output =" Type
DefaultFunction:= "export default function" TypeParams? FunctionParams ":" ("Output" | GeneratorType) Block
                | "export default function" Identifier TypeParams? (FunctionParams | "(" ParamList? ")") ":" ("Output" | GeneratorType | Type) Block
FunctionParams := "(in: Input)"
                | "(in: Input," (Identifier | ObjectPattern) ": Context)"

Type           := Scalar
                | "string"
                | "void"
                | Type "?"
                | Type "[]"
                | "Map<" Type "," Type ">"
                | "Set<" Type ">"
                | "Vec<" Type "," IntLit ">"
                | "Atomic<" Type ">"
                | "AlignedSlice<" Type "," IntLit ">"
                | "PageRegion"
                | "Task<" Type ">"
                | ObjectType
                | EnumType
                | "[" Type ("," Type)* "]"
                | GeneratorType
                | "CursorStep<" Type "," Type ">"
                | BuiltinCapabilityType
                | BuiltinEffectType

GeneratorType  := "Seq<" Type ">"
                | "Cursor<" Type ("," Type ("," Type)?)? ">"

Statement      := ConstDecl
                | IfStatement
                | SwitchStatement
                | ReturnStatement
                | ThrowStatement
                | LoopStatement
                | YieldStatement
                | ExpressionStatement

ThrowStatement := "throw" Expression ";"?
YieldStatement := "yield" Expression | "yield" "..." FunctionCall

Expression     := Literal
                | MapLiteral
                | "yield" Expression              // 双向游标接收答复
                | "yield" "..." FunctionCall     // 接收子游标终值
                | "async" Expression             // 生成线性 Task 句柄
                | "await" Expression             // 消费并等待 Task
                | "cancel" Expression            // 消费并取消 Task
                | "try" Expression               // 平坦双槽 [err, val]
                | "try!" Expression              // 无空格错误传播
                | Identifier
                | FieldAccess
                | IndexAccess
                | ObjectLiteral
                | ListLiteral
                | TemplateString
                | UnaryExpression
                | BinaryExpression
                | TernaryExpression
                | NullishExpression
                | FunctionCall
                | CollectionTransform
                | EffectConstructor
```

绝对核心可以压缩为：

```text
Input / Output / export default function / export const
const / tuple destructuring / if / switch / match / loop / walk / return / throw / try / try! / yield / yield ...
async / await / cancel / Task<T>
Seq<T> / Cursor<T> / Cursor<Y, R> / Cursor<Y, R, N> / CursorStep<Y, R>
std:state hooks (useState / useSelector / useDispatch) & useContext / useRef / useEffect / useEmit
owned ref (zero-new-syntax LIFO defer/errdefer auto-disposal) & scoped/parameterized createRef
Direct Effect Modules (std:fs / std:time / std:http / ...)
scalar / string / optional / object / enum / immutable & loop-writable list / tuple / Map / Set / Vec / Atomic / AlignedSlice / PageRegion
operators (arith, wrapping/saturating, bitwise, cmp, logic, ??) / template string / map / filter / reduce / copy / consuming list operations
import / import type / export extern "c"
```

按需能力包括：

```text
State & Hooks    = createState + <State> 边界 + useState/useDispatch/useSelector + 三纪元无锁提交
Effect Modules   = export declare capability + 自动 effect 行推断 + <Provider> 静态替换
Database         = 保留设计，当前不实现
```

这套最小集合的扩展方式不是增加语言特性，而是增加更多具体类型、更多单文件函数、更多 RX 组合，以及少量经过审查的 Runtime capability。
