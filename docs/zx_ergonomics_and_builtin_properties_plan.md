# ZX / RX 表达力优化与零成本内建快捷属性设计方案

> **历史说明**：全部 67 项驼峰命名内建/扩展属性后续已按 [zx_builtin_properties_snake_case_plan.md](zx_builtin_properties_snake_case_plan.md) 统一迁移为 `snake_case`；本文保留原设计正文作为历史记录。

> **定位**：面向 `zxc` 编译器与格式化/检查工具链的表达力与排版增强方案，覆盖六项任务：
>
> 1. 二元组 `[res, part]` 协议快捷属性 `.value` / `.part`；
> 2. 数组与元组的序号快捷属性 `.first` ~ `.sixth`、`.last` 及 `.last(n)`；
> 3. 统一值层 `pick`/`omit` 与类型层 `Pick`/`Omit` 为连续字面量参数；
> 4. 全类型零成本内建快捷属性体系（含现有 `std:utils` / `std:*` 高频纯函数的属性化）；
> 5. 函数参数、对象与数组的灵活换行规则（单元素不换行、`≤3` 且不长时也不换行）；
> 6. 编译器 / `zxc lint` 层面检测冗长旧写法并提示使用快捷属性，以及对全仓现有代码的系统改造与门禁清零。
>
> **核心原则**：全部特性在编译期静态降级为标准 IR 或 Zig 内建原语（Zero-runtime、Zero-copy、无堆分配、不新增运行库），并与 RX 表达式边界、流敏感类型收窄（Refinement）及自举三阶段固定点完全兼容。

---

## 1. 目标与边界总览

### 1.1 六项核心任务

| 编号   | 主题                              | 优化前典型写法                                           | 优化后写法                                                                                | 运行时开销                              |
| :----- | :-------------------------------- | :------------------------------------------------------- | :---------------------------------------------------------------------------------------- | :-------------------------------------- |
| **E1** | 二元组 `[res, part]` 协议属性     | `arr.push(x)[0].push(y)[0]`、`arr.reduce(...)[1]`        | `arr.push(x).value.push(y).value`、`arr.reduce(...).part`                                 | 0（直接降级为 `Projection`）            |
| **E2** | 数组 / 元组序号属性与 `.last(n)`  | `arr.length > 1 ? arr[1] : null`、`arr[arr.length - 2]`  | `arr.second`、`arr.sixth`、`arr.last`、`arr.last(2)`                                      | 0（边界检查 + 直接索引）                |
| **E3** | 统一 `pick` / `omit` 连续参数     | `$in.omit(["entry"])` vs `Input.Omit("entry")`           | `$in.omit("entry")` 与 `Input.Omit("entry")` 完全对称                                     | 0（纯前端/分析器语法统一）              |
| **E4** | 全类型零成本内建快捷属性          | `x != null`、`n == 0`、`s.length > 0`、`x` 的类型查询    | `x.isNotNull`、`n.isZero`、`s.isNotEmpty`（无损整数拓宽见 `zx_integer_widening_plan.md`） | 0（直接降级为标量运算 / `@builtin`）    |
| **E5** | 函数参数 / 对象 / 数组灵活换行    | 短对象 `{ a: 1 }` / 短数组 `[a, b]` / 单参调用被强拆多行 | 单项不换行、`≤3` 项且未超宽时保持单行                                                     | 0（纯 `zxc fmt` / `zxc lint` 排版规则） |
| **E6** | `zxc lint` 快捷属性检测与全仓改造 | 存量冗长写法缺乏静态提示、风格不统一                     | 语法级 + 语义级 lint 精准提示，全仓分包改造并清零告警                                     | 0（编译期静态检查）                     |

### 1.2 属性 vs 方法的设计红线

1. **无括号属性（`.prop`）必须同时满足**：无参数、纯只读、**零堆分配**、**永不抛错**、复杂度为 `O(1)`（唯一允许的轻微边界扫描为字符串零拷贝 `trimmed*` / `isBlank`）。
2. **带括号方法（`.fn(...)`）用于**：需要参数（如 `.last(n)`、`.pick(...)`、`.slice(...)`）、`O(n)` 全量遍历（如 `sum()`/`min()`/`max()`）、堆分配（如 `split()`/`toUpper()`）或可失败操作。
3. **字段命名冲突优先级**：
    - 标量、列表、字符串、元组、Map、Set、枚举、标签联合、错误集、可空类型 `T?`：无用户自定义字段，**100% 零冲突**。
    - 普通非空对象 `Object`：**用户显式声明字段永远优先**；未命中用户字段时才检查对象级内建属性。
4. **RX 属性值边界**：所有无副作用快捷属性均降级为数据投影或简单标量运算，允许在 RX 表达式（如 `<If on={$in.items.isNotEmpty}>`、`<If on={$ctx.user.isNotNull}>`、`in={$in.omit("entry")}`）中直接使用；`.last(n)` 仅在 `n` 为简单值表达式且 receiver 满足 RX 边界时放开（或在第一阶段仅限 ZX、确认无歧义后再同步 RX）。
5. **求值次数保证（Single Evaluation）**：当 receiver 为非平凡表达式（函数调用、方法链、集合操作等）且展开后需要多次引用 receiver（如 `expr.length > 1 ? expr[1] : null`、`expr.isPowerOfTwo`）时，编译器**必须先绑定到临时作用域局部变量**，确保 receiver 严格只求值一次，不重复执行副作用或重复构造临时值。

---

## 2. E1：二元组 `[res, part]` 快捷属性 `.value` / `.part`

### 2.1 语义契约

适用于所有 **长度为 2 的元组类型 `[A, B]`**（包含 `push`/`pop`/`splice`/`concat`/`sort`/`reverse`/`map`/`filter`/`reduce`/`Map.set`/`Map.delete`/`Set.add`/`Set.delete` 的返回值，以及用户自定义的二元组）：

| 属性      | 类型约束              | 结果类型 | 编译期等价展开 | 说明                              |
| :-------- | :-------------------- | :------- | :------------- | :-------------------------------- |
| `t.value` | `Tuple` 且 `len == 2` | `A`      | `t[0]`         | `[res, part]` 协议的主值 / 新容器 |
| `t.part`  | `Tuple` 且 `len == 2` | `B`      | `t[1]`         | `[res, part]` 协议的附带返回值    |

### 2.2 边界与安全规则

- **仅限二元组**：长度 `!= 2` 的元组访问 `.value` / `.part` 报 `type_mismatch`（提示仅支持二元组，3+ 元组请使用 `.first`..`.sixth` / `.last` 或索引）。
- **`void` 第二槽位保护**：对于 `[T[], void]`（如 `push`、`map`、`filter`），`t.part` 的类型为 `void`，后续在值位置使用会被既有 `void` 类型检查自动拒绝。
- **与 `try` 不冲突**：`try` 在语法上仍强制要求平坦二槽位解构 `const [err, val] = try ...`，不会生成裸露可投影的二元组值，避免槽位 0 为 `err` 的语义反转。
- **零新 IR**：直接生成现有 `ExpressionKind.Projection(tuple: true, index: 0 / 1)`，所有权分析、借用推导与 `genz` 后端零改动。
- **支持链式写法**：`state.items.push(a).value.push(b).value`、`items.filter(...).value.map(...).value`、`items.reduce(...).part`。

---

## 3. E2：数组、字符串与元组的序号快捷属性及 `.last(n)`

### 3.1 位置快捷属性表（`.first` ~ `.sixth` 与 `.last`）

| 属性      | 对应索引  | `T[]`（列表）结果类型 | `string` 结果类型 | `Tuple`（长度 `N`）结果类型 | 编译期等价展开（`T[]` / `string`）                  |
| :-------- | :-------- | :-------------------- | :---------------- | :-------------------------- | :-------------------------------------------------- |
| `.first`  | `0`       | `T?`                  | `u8?`             | `T0`（要求 `N >= 1`）       | `tmp.length > 0 ? Some(tmp[0]) : null`              |
| `.second` | `1`       | `T?`                  | `u8?`             | `T1`（要求 `N >= 2`）       | `tmp.length > 1 ? Some(tmp[1]) : null`              |
| `.third`  | `2`       | `T?`                  | `u8?`             | `T2`（要求 `N >= 3`）       | `tmp.length > 2 ? Some(tmp[2]) : null`              |
| `.fourth` | `3`       | `T?`                  | `u8?`             | `T3`（要求 `N >= 4`）       | `tmp.length > 3 ? Some(tmp[3]) : null`              |
| `.fifth`  | `4`       | `T?`                  | `u8?`             | `T4`（要求 `N >= 5`）       | `tmp.length > 4 ? Some(tmp[4]) : null`              |
| `.sixth`  | `5`       | `T?`                  | `u8?`             | `T5`（要求 `N >= 6`）       | `tmp.length > 5 ? Some(tmp[5]) : null`              |
| `.last`   | `len - 1` | `T?`                  | `u8?`             | `T_{N-1}`（要求 `N >= 1`）  | `tmp.length > 0 ? Some(tmp[tmp.length - 1]) : null` |

**说明**：

- 对 `T[]` 和 `string`：统一返回可空类型 `T?` / `u8?`，**永不发生越界错误**，可直接与 `??` 或 `if (arr.second.isNotNull)` 配合使用。
- 对 `Tuple`：长度编译期静态已知，若索引越界（如二元组访问 `.third`）直接**编译期报错**（`tuple index is out of bounds`），合法时直接降级为非空 `Projection(tuple: true, index: k)`。
- `T[]` 的 `.first` / `.last` 与现有 [utilities/edge.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/utilities/edge.zx) 中 `utils.head` / `utils.last` 语义完全一致，可直接复用同一套 IR 构造逻辑。

### 3.2 `.last(n)` 用法规范

> **[!IMPORTANT] 语义约定确认点（默认采用方案 A，执行前如用户偏好方案 B 请按备选切分）**
>
> - **默认方案 A（推荐：倒数第 `n` 个单元素，1-based，返回 `T?`）**：
>     - `arr.last(1)` 等价于 `arr.last`（最后一个元素 `arr[len - 1]`）
>     - `arr.last(2)` 为倒数第二个元素（`arr[len - 2]`），`arr.last(3)` 为倒数第三个元素，以此类推
>     - 边界规则：`n == 0` 或 `n > arr.length` 时安全返回 `null`（永不无符号下溢、永不越界错误）
>     - 参数类型：`n` 接受整数类型（默认提示 `u64`；若传入有符号整数 `i32`/`i64` 且 `n <= 0` 时同样返回 `null`；建议首版要求无符号整数 `u64` 或同整数自动提升到 `u64`）
>     - **推荐理由**：
>         1. 与 `.first`~`.sixth`、`.last` 返回类型完全统一（均返回单元素 `T?`），避免“无括号返回 `T?`、带括号突变为切片 `T[]`”的直觉割裂；
>         2. 正向已有 `.first`~`.sixth`，反向无需造 `.secondLast`/`.thirdLast` 等冗长命名，一个 `.last(n)` 覆盖任意倒数位置，直接消除 `arr[arr.length - 2]` 的丑陋写法与无符号下溢隐患；
>         3. 对齐安全可空访问契约，编译期降级为纯零拷贝 IR：
>             ```text
>             const __t = target;
>             const __n = n;
>             (__n > 0 && __n <= __t.length) ? Some(__t[__t.length - __n]) : null
>             ```
>     - 同步支持 `string`（`s.last(n)` 返回 `u8?`）与 `Tuple`（当 `n` 为编译期整数字面量且 `1 <= n <= len` 时降级为 `Projection(tuple: true, index: len - n)`，越界编译期报错）。
> - **备选方案 B（如用户偏好取末尾 `n` 个元素切片 `T[]`）**：
>     - `arr.last(n)` 返回 `T[]`（零拷贝子切片 `arr[len - min(len, n) .. len]`，等价于 `utils.takeRight(arr, n)`），并对称增加 `arr.first(n)` 返回前 `n` 个元素 `T[]`。
>     - 如需切换为方案 B，仅需把 `.last(n)` 的 lowering 改为 `CollectionKind.Slice(start: __n >= __t.length ? 0 : __t.length - __n, end: __t.length)` 即可。

---

## 4. E3：统一 `pick` / `omit` 为连续字面量参数

### 4.1 统一后的语法契约

| 位置                         | 统一前                                               | 统一后                                                        |
| :--------------------------- | :--------------------------------------------------- | :------------------------------------------------------------ |
| 类型层 `Pick` / `Omit`       | `HostInput.Pick("a", "b")`、`Context.Omit("entry")`  | **不变**：`HostInput.Pick("a", "b")`、`Context.Omit("entry")` |
| ZX 值层方法                  | `obj.pick(["a", "b"])`、`obj.omit(["entry"])`        | `obj.pick("a", "b")`、`obj.omit("entry")`                     |
| RX 属性表达式                | `$in.pick(["user", "items"])`、`$in.omit(["entry"])` | `$in.pick("user", "items")`、`$in.omit("entry")`              |
| `std:utils` 函数式（若保留） | `utils.pick(obj, ["a", "b"])`                        | `utils.pick(obj, "a", "b")`                                   |

### 4.2 语义边界

- 全部参数必须是静态字符串字面量（允许单引号/双引号，遵循现有字符串解码规则），禁止运行时变量、表达式或数组。
- 重复字段名或对象中不存在的字段名在编译期报错（沿用既有 `duplicate_field_message` / `unknown_key`）。
- 0 参数规则：`obj.pick()` → 空对象 `{}`，`obj.omit()` → 原对象（仍保留 receiver 唯一求值，与原空数组行为一致）。
- 格式化（`zxc fmt`）：不再受“≥2 元素数组必须换行”强制拆成 4 行，短调用保持单行 `$in.pick("user", "items")`，超 90 列按普通调用参数列表自然换行。

### 4.3 自举两阶段迁移约束（关键红线）

> **[!CAUTION] 自举顺序硬约束**
> 当前编译器自身源码（`packages/{compiler,genz,lint}/`）大量使用 `.pick([...])` / `.omit([...])`，且由固定 `stage0` 引导器（`w235-stage2`）编译。**严禁在单个波次内既删除旧数组写法又改写编译器自身源码**，否则 `stage0` 无法编译新源码！
>
> 必须严格分两阶段执行：
>
> 1. **阶段 1（兼容赋能 + 晋升引导器）**：编译器前端、ZX 分析器、RX `value_rules`、RX `inference` **同时兼容**连续参数 `("a", "b")` 与旧数组参数 `(["a", "b"])`（判定规则：若 `arguments.length == offset + 1` 且该参数为 `ExprKind.List` 则走旧兼容路径，否则按连续 `ExprKind.String` 解析）。添加完备单测并晋升新 `stage2` 引导器。
> 2. **阶段 2（全仓切换 + 移除旧兼容）**：使用新 `stage2` 引导器作为 `stage0`，批量将仓内 `.pick([...])`/`.omit([...])` 迁移为连续参数、更新 `zxc fmt` / `zxc lint` / `packages/skills/rx/编码约定.md` / `rules/RX开发约定.md`，验证全绿后移除旧数组兼容路径并更新诊断文案。

---

## 5. E4：全类型零成本内建快捷属性规范表

### 5.1 可空类型 `T?`（含 `Obj?`、`u64?`、`string?`、`T[]?` 等）

| 属性         | 适用范围                | 结果类型         | 编译期等价降级                            | IR / 后端需求 |
| :----------- | :---------------------- | :--------------- | :---------------------------------------- | :------------ |
| `.isNull`    | `T?`                    | `bool`           | `x == null`（接入 `refinement` 非空收窄） | 零新 IR       |
| `.isNotNull` | `T?`                    | `bool`           | `x != null`（接入 `refinement` 非空收窄） | 零新 IR       |
| `.orZero`    | `Num?`（整数/浮点可空） | `Num`            | `x ?? 0` / `x ?? 0.0`                     | 零新 IR       |
| `.orEmpty`   | `string?` / `T[]?`      | `string` / `T[]` | `x ?? ""` / `x ?? []`                     | 零新 IR       |
| `.orFalse`   | `bool?`                 | `bool`           | `x ?? false`                              | 零新 IR       |
| `.orTrue`    | `bool?`                 | `bool`           | `x ?? true`                               | 零新 IR       |

> **非可空对象/值访问 `.isNull` / `.isNotNull` 的策略**：
>
> - **默认推荐**：对非 `Kind.Optional` 类型直接编译期报错（`type_mismatch: .isNull/.isNotNull requires an optional type`），防止“误以为字段可空而写出死分支”的隐蔽 bug；若对象存在同名用户字段，正常按用户字段读取。
> - **备选兼容**：若需与现有 `utils.isNil` 保持完全一致，可在非 `Object`（或 `Object` 无同名字段）时静态折叠为常量 `false` / `true`。

### 5.2 整数类型（`u8` / `u16` / `u32` / `u64` / `i32` / `i64`）

| 属性                             | 适用范围              | 结果类型                | 编译期等价降级                                                                                                                   | IR / 后端需求 |
| :------------------------------- | :-------------------- | :---------------------- | :------------------------------------------------------------------------------------------------------------------------------- | :------------ |
| `.isZero`                        | 全部整数              | `bool`                  | `x == 0`                                                                                                                         | 零新 IR       |
| `.isNotZero`                     | 全部整数              | `bool`                  | `x != 0`                                                                                                                         | 零新 IR       |
| `.isPositive`                    | 全部整数              | `bool`                  | `x > 0`                                                                                                                          | 零新 IR       |
| `.isNegative`                    | `i32` / `i64`         | `bool`                  | `x < 0`（无符号编译期拒绝）                                                                                                      | 零新 IR       |
| `.isNonNegative`                 | `i32` / `i64`         | `bool`                  | `x >= 0`                                                                                                                         | 零新 IR       |
| `.isNonPositive`                 | `i32` / `i64`         | `bool`                  | `x <= 0`                                                                                                                         | 零新 IR       |
| `.isEven`                        | 全部整数              | `bool`                  | `(x % 2) == 0`（Zig/LLVM 降为单条位测指令）                                                                                      | 零新 IR       |
| `.isOdd`                         | 全部整数              | `bool`                  | `(x % 2) != 0`                                                                                                                   | 零新 IR       |
| `.sign`                          | `i32` / `i64`         | `i32`                   | `tmp < 0 ? -1 : (tmp > 0 ? 1 : 0)`                                                                                               | 零新 IR       |
| `.isPowerOfTwo`                  | 无符号整数            | `bool`                  | `std.math.isPowerOfTwo(x)`                                                                                                       | 内建一元原语  |
| `.abs`                           | `i32` / `i64`         | `u32` / `u64`           | `@abs(x)`（无溢出）                                                                                                              | 内建一元原语  |
| `.leadingZeros`                  | 无符号整数            | `u8`                    | `@clz(x)`                                                                                                                        | 内建一元原语  |
| `.trailingZeros`                 | 无符号整数            | `u8`                    | `@ctz(x)`                                                                                                                        | 内建一元原语  |
| `.onesCount`                     | 无符号整数            | `u8`                    | `@popCount(x)`                                                                                                                   | 内建一元原语  |
| `.byteSwap`                      | `u16` / `u32` / `u64` | 同类型                  | `@byteSwap(x)`                                                                                                                   | 内建一元原语  |
| `.toU32` / `.toU64` / `.toI64`   | —                     | —                       | 已由隐式无损整数拓宽替代（无 coercion 位置用 `const r: u64 = x`），见 [zx_integer_widening_plan.md](zx_integer_widening_plan.md) |
| `.toF64`                         | 全部整数              | `f64`                   | `@floatFromInt(x)`                                                                                                               | 内建一元原语  |
| `.tryU8` / `.tryU16` / `.tryU32` | 更宽或有符号整数      | `u8?` / `u16?` / `u32?` | `std.math.cast(T, x)`（溢出返回 `null`）                                                                                         | 内建一元原语  |

#### `u8`（ASCII 字节）专属属性（全部零分配、零新 IR）

| 属性            | 结果类型 | 编译期等价降级                                                              |
| :-------------- | :------- | :-------------------------------------------------------------------------- |
| `.isAscii`      | `bool`   | `b < 128`                                                                   |
| `.isDigit`      | `bool`   | `b >= 48 && b <= 57`                                                        |
| `.isHexDigit`   | `bool`   | `(b >= 48 && b <= 57) \|\| (b >= 65 && b <= 70) \|\| (b >= 97 && b <= 102)` |
| `.isAlpha`      | `bool`   | `(b >= 65 && b <= 90) \|\| (b >= 97 && b <= 122)`                           |
| `.isAlnum`      | `bool`   | `isAlpha \|\| isDigit`                                                      |
| `.isUpper`      | `bool`   | `b >= 65 && b <= 90`                                                        |
| `.isLower`      | `bool`   | `b >= 97 && b <= 122`                                                       |
| `.isWhitespace` | `bool`   | `b == 32 \|\| (b >= 9 && b <= 13)`                                          |
| `.toLower`      | `u8`     | `(b >= 65 && b <= 90) ? (b + 32) : b`                                       |
| `.toUpper`      | `u8`     | `(b >= 97 && b <= 122) ? (b - 32) : b`                                      |

### 5.3 浮点类型（`f32` / `f64` / `number`）

| 属性                                     | 适用范围      | 结果类型      | 编译期等价降级                                       | IR / 后端需求 |
| :--------------------------------------- | :------------ | :------------ | :--------------------------------------------------- | :------------ |
| `.isZero` / `.isNotZero`                 | `f32` / `f64` | `bool`        | `x == 0.0` / `x != 0.0`                              | 零新 IR       |
| `.isPositive` / `.isNegative`            | `f32` / `f64` | `bool`        | `x > 0.0` / `x < 0.0`                                | 零新 IR       |
| `.isNonNegative` / `.isNonPositive`      | `f32` / `f64` | `bool`        | `x >= 0.0` / `x <= 0.0`                              | 零新 IR       |
| `.isNaN` / `.isNotNaN`                   | `f32` / `f64` | `bool`        | `tmp != tmp` / `tmp == tmp`                          | 零新 IR       |
| `.sign`                                  | `f32` / `f64` | 同类型        | `tmp < 0.0 ? -1.0 : (tmp > 0.0 ? 1.0 : 0.0)`         | 零新 IR       |
| `.isFinite`                              | `f32` / `f64` | `bool`        | `std.math.isFinite(x)`                               | 内建一元原语  |
| `.isInfinite`                            | `f32` / `f64` | `bool`        | `std.math.isInf(x)`                                  | 内建一元原语  |
| `.isInteger`                             | `f32` / `f64` | `bool`        | `std.math.isFinite(x) and @trunc(x) == x`            | 内建一元原语  |
| `.abs`                                   | `f32` / `f64` | 同类型        | `@abs(x)`                                            | 内建一元原语  |
| `.floor` / `.ceil` / `.round` / `.trunc` | `f32` / `f64` | 同类型        | `@floor(x)` / `@ceil(x)` / `@round(x)` / `@trunc(x)` | 内建一元原语  |
| `.fract`                                 | `f32` / `f64` | 同类型        | `x - @trunc(x)`                                      | 内建一元原语  |
| `.sqrt`                                  | `f32` / `f64` | 同类型        | `@sqrt(x)`                                           | 内建一元原语  |
| `.toF64` / `.toF32`                      | `f32` / `f64` | `f64` / `f32` | `@as(f64, x)` / `@floatCast(x)`                      | 内建一元原语  |
| `.bits`                                  | `f32` / `f64` | `u32` / `u64` | `@bitCast(x)`                                        | 内建一元原语  |

### 5.4 布尔类型（`bool` / `boolean`）

| 属性               | 结果类型     | 编译期等价降级              | IR / 后端需求 |
| :----------------- | :----------- | :-------------------------- | :------------ |
| `.not`             | `bool`       | `!b`（`UnaryOperator.Not`） | 零新 IR       |
| `.toU8` / `.toU64` | `u8` / `u64` | `@intFromBool(b)`           | 内建一元原语  |

### 5.5 字符串类型（`string`）

| 属性                                         | 结果类型 | 编译期等价降级                                         | IR / 后端需求                  |
| :------------------------------------------- | :------- | :----------------------------------------------------- | :----------------------------- |
| `.length`                                    | `u64`    | 已有 `ValueKind.Length`                                | 已有                           |
| `.isEmpty` / `.isNotEmpty`                   | `bool`   | `s.length == 0` / `s.length > 0`                       | 零新 IR                        |
| `.first` ~ `.sixth` / `.last`                | `u8?`    | 见 3.1 节安全下标                                      | 零新 IR                        |
| `.last(n)`                                   | `u8?`    | 见 3.2 节倒数第 `n` 字节                               | 零新 IR                        |
| `.lastIndex`                                 | `u64?`   | `s.length > 0 ? Some(s.length - 1) : null`             | 零新 IR                        |
| `.bytes`                                     | `u8[]`   | 零拷贝视图（`string` 与 `u8[]` 底层同为 `[]const u8`） | 内建一元原语（零指令类型转换） |
| `.trimmed` / `.trimmedStart` / `.trimmedEnd` | `string` | `std.mem.trim*`（零拷贝子切片）                        | 内建一元原语                   |
| `.isBlank` / `.isNotBlank`                   | `bool`   | `std.mem.trim(...).len == 0` / `> 0`                   | 内建一元原语                   |

### 5.6 列表（`T[]`）、`Map<K, V>`、`Set<T>` 与元组（`Tuple`）

| 类型            | 属性                                       | 结果类型     | 编译期等价降级                                   | IR / 后端需求 |
| :-------------- | :----------------------------------------- | :----------- | :----------------------------------------------- | :------------ |
| `T[]`           | `.length`                                  | `u64`        | 已有 `ValueKind.Length`                          | 已有          |
| `T[]`           | `.isEmpty` / `.isNotEmpty` / `.isSingle`   | `bool`       | `len == 0` / `len > 0` / `len == 1`              | 零新 IR       |
| `T[]`           | `.first` ~ `.sixth` / `.last` / `.last(n)` | `T?`         | 见第 3 节                                        | 零新 IR       |
| `T[]`           | `.lastIndex`                               | `u64?`       | `len > 0 ? Some(len - 1) : null`                 | 零新 IR       |
| `T[]`           | `.tail`                                    | `T[]`        | `len > 0 ? tmp.slice(1, len) : []`（零拷贝）     | 零新 IR       |
| `T[]`           | `.init`                                    | `T[]`        | `len > 0 ? tmp.slice(0, len - 1) : []`（零拷贝） | 零新 IR       |
| `Map` / `Set`   | `.size`                                    | `u64`        | 已有 `ValueKind.Length`                          | 已有          |
| `Map` / `Set`   | `.isEmpty` / `.isNotEmpty`                 | `bool`       | `size == 0` / `size > 0`                         | 零新 IR       |
| `Tuple`（2元）  | `.value` / `.part`                         | `A` / `B`    | `Projection(tuple: true, index: 0 / 1)`          | 零新 IR       |
| `Tuple`（任意） | `.first` ~ `.sixth` / `.last` / `.length`  | `Tk` / `u64` | `Projection` / 常量 `Integer`                    | 零新 IR       |

### 5.7 枚举（`enum`）、标签联合（`TaggedUnion`）、错误集（`ErrorSet`）与类型级常量

| 目标                 | 属性                                                                 | 结果类型         | 编译期等价降级                        | IR / 后端需求           |
| :------------------- | :------------------------------------------------------------------- | :--------------- | :------------------------------------ | :---------------------- |
| 枚举值 `e`           | `.ordinal`                                                           | `u32`            | `@intFromEnum(e)`                     | 内建一元原语            |
| 枚举值 `e`           | `.name`                                                              | `string`         | `@tagName(e)`（静态切片，零分配）     | 内建一元原语            |
| 枚举类型 `E`         | `E.count`                                                            | `u64`            | 编译期常量（成员数）                  | 零新 IR（`special.zx`） |
| 标签联合值 `u`       | `.tagName`                                                           | `string`         | `@tagName(u)`（静态切片，零分配）     | 内建一元原语            |
| 错误值 `err`         | `.name`                                                              | `string`         | `@errorName(err)`（静态切片，零分配） | 内建一元原语            |
| 标量类型 `u8`..`i64` | `.min` / `.max` / `.bitWidth` / `.byteSize`                          | 对应类型 / `u64` | 编译期常量折叠                        | 零新 IR（`special.zx`） |
| 浮点类型 `f32`/`f64` | `.nan` / `.inf` / `.negInf` / `.epsilon` / `.bitWidth` / `.byteSize` | 对应浮点 / `u64` | `std.math.*` / 编译期常量             | 零新 IR / 内建常量      |

---

## 6. E5：函数参数、对象与数组灵活换行规范（`zxc fmt` / `zxc lint`）

### 6.1 现状问题

当前排版引擎存在三处过度僵硬的强制换行：

1. **对象强制纵向**：[should_wrap.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/should_wrap.zx#L37)、[measure.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/measure.zx#L63) 与 [scan.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/scan.zx#L162) 对任意非空对象统一 `token.object => true`，哪怕只有 1–2 个极短字段（如 `{ state, value: 0 }`、`{ a: u64, b: bool }`、`in={{ user: $ctx.load }}`）也被拆成 3–4 行。
2. **数组 ≥2 即强拆**：[projection/list.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/projection/list.zx#L15) 中 `if (in.count < 2)` 导致任意 `≥2` 元素数组（如 `[a, b]`、`[type_id_u64, in.element]`）被强制设 `multiline: true`。
3. **单参数 / 短多参调用容易外层拆行**：调用仅传 1 个参数（如 `fn(arg)`、`fn({ a: 1 })`）或 `2~3` 个短参数时，外层括号不应无必要地把唯一参数拆到独立行。

### 6.2 统一灵活换行规则表

以下规则统一作用于 **函数调用参数列表 `(...)`**、**对象字面量 / 对象类型 / RX 属性对象 `{...}`** 与 **数组 / 元组字面量 `[...]`**（行宽上限沿用默认 `print_width = 90` 列）：

| 项数 `count`                | 换行策略                                       | 示例（单行保留）                                                                                                         | 触发换行的例外条件                                                                                                                        |
| :-------------------------- | :--------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------- |
| `0`（空）                   | 始终单行                                       | `fn()`、`{}`、`[]`                                                                                                       | 仅当内部含注释时换行                                                                                                                      |
| `1`（单项）                 | **外层括号不强制换行**                         | `fn(value)`、`{ value: 0 }`、`[item]`、`in={{ user: $in.user }}`、`fn({ state, value: 0 })`                              | 仅当内部含注释、或单项自身就是跨行条件列表/块（此时内层自然多行，外层 `fn({\n...\n})` 仍不额外在 `(` 后断行）                             |
| `2 <= count <= 3`（短多项） | **平铺不超宽且结构简单时保持单行**             | `fn(a, b, c)`、`{ state, value: 0 }`、`{ a: u64, b: string }`、`[a, b, c]`、`in={{ user: $ctx.load, items: $in.items }}` | 满足任一条件即拆为多行：① 整行平铺后超过 `print_width`（90 列）；② 任一项本身已是多行结构（如含嵌套多行对象/数组/回调块）；③ 内部包含注释 |
| `count >= 4`（长多项）      | **强制纵向多行展开**（每项一行，闭括号另起行） | 4+ 字段对象 / 4+ 元素数组 / 4+ 参数调用按纵向排版                                                                        | —                                                                                                                                         |

### 6.3 关键细节与边界约束

- **枚举声明不受影响**：`enum Foo { ... }` 维持现有纵向每成员一行规范（`rules/代码规范.md`），避免枚举和对象字面量规则混淆。
- **单行间距规范**：
    - 单行非空对象 `{ a: 1, b: 2 }`：花括号内侧保留单空格（检查 `gap.zx` 与 `render_edits.zx`），逗号后单空格，无尾逗号。
    - 单行数组 `[a, b, c]` 与单行调用 `fn(a, b, c)`：括号内侧无空格，逗号后单空格，无尾逗号。
    - RX 属性单行对象 `in={{ user: $ctx.load, items: $in.items }}`：外层 `in={...}` 与内层 `{ ... }` 之间无多余空格，内层遵循对象单行空格规则。
- **单参数不外拆保护（Hug Single Argument）**：
    - 当调用仅有 1 个参数且该参数自身为多行对象/数组/回调（例如 `foo({\n    ...\n})`、`items.map(x => {\n    ...\n})`）时，外层 `(` 和 `)` 紧贴内层定界符，不拆成 `foo(\n    {\n        ...\n    }\n)`。
    - 当调用仅有 1 个普通表达式参数且单行未超 90 列时，绝不在 `(` 后换行；仅当该单表达式自身超 90 列且内部无法在操作符/成员处合理折行时，才在 `(` 后回退折行。
- **避免 RX 标签 `object` 标志误伤**：
    - [packages/lint/src/rx/tag_input.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/rx/tag_input.zx#L89) 目前借用了 `Token.object: scanned.force` 来表示“含多行属性的 XML 开始标签必须多行排版”。改造时须将 `tag_input.zx` 改为设置 `multiline: scanned.force`（或独立区分 XML 标签与 ZX 对象），避免取消对象强制换行时破坏 RX 多行标签排版。
- **规范文档同步修订**：
    - 本规则正式落地时，必须同步修订 [rules/代码规范.md](file:///Users/xwd/Documents/MatrixAges/zxc/rules/代码规范.md) 与 [packages/skills/rx/编码约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/编码约定.md) 中“非空对象一律垂直多行”“≥2 元素数组纵向多行”的旧条目，保持规则文档与 `zxc fmt` / `zxc lint` 行为 100% 一致。

---

## 7. E6：编译器 / `zxc lint` 快捷属性检测与全仓现有代码改造

### 7.1 分层检测策略（语法级零误报 + 语义级类型感知）

为确保检测精准且**零误报**，规则分为两层：

#### 层级 1：语法级 Lint（`packages/lint/src/syntax/style/` + `packages/lint/src/rx/`）

无需类型表即可 100% 精准识别的模式（同时覆盖 `.zx` 与 `.rx` 属性表达式）：

| 检测到的冗长写法                                                                        | 提示使用的快捷属性 / 写法                               | 备注                                                             |
| :-------------------------------------------------------------------------------------- | :------------------------------------------------------ | :--------------------------------------------------------------- |
| `expr.{push,pop,splice,concat,sort,reverse,map,filter,reduce,set,add,delete}(...)[0]`   | `...value`                                              | 精准匹配已知返回二元组的集合方法                                 |
| `expr.{pop,splice,reduce,set,add,delete}(...)[1]`                                       | `...part`                                               | 精准匹配已知返回二元组的集合方法                                 |
| `x == null` / `null == x`                                                               | `x.isNull`                                              | ZX/RX 中仅可空值允许判空，零误报                                 |
| `x != null` / `null != x`                                                               | `x.isNotNull`                                           | 同上                                                             |
| `x.length == 0` / `0 == x.length` / `x.size == 0` / `x == ""` / `"" == x`               | `x.isEmpty`                                             | 列表、字符串、Map、Set 均适用                                    |
| `x.length > 0` / `x.length != 0` / `x.size > 0` / `x.size != 0` / `x != ""` / `"" != x` | `x.isNotEmpty`                                          | 同上                                                             |
| `x.length == 1`                                                                         | `x.isSingle`                                            | 列表/字符串单元素判断                                            |
| `x.length > k ? x[k] : null`（`k` ∈ `0..5`）                                            | `x.first` ~ `x.sixth`                                   | 安全位置访问                                                     |
| `x.length > 0 ? x[x.length - 1] : null`                                                 | `x.last`                                                | 安全末位访问                                                     |
| `x.length >= n ? x[x.length - n] : null`                                                | `x.last(n)`                                             | 安全倒数第 `n` 位访问                                            |
| `x.length > 0 ? x.length - 1 : null`                                                    | `x.lastIndex`                                           | 末位索引                                                         |
| `x.length > 0 ? x.slice(1, x.length) : []` / `...slice(0, x.length - 1) : []`           | `x.tail` / `x.init`                                     | 零拷贝去首/去尾切片                                              |
| `x == 0` / `0 == x` / `x == 0.0`                                                        | `x.isZero`                                              | 数值零值判断（若与枚举比较冲突则交语义层）                       |
| `x != 0` / `0 != x` / `x != 0.0`                                                        | `x.isNotZero`                                           | 数值非零判断                                                     |
| `x > 0` / `x > 0.0`                                                                     | `x.isPositive`                                          | 正数判断                                                         |
| `x < 0` / `x < 0.0`                                                                     | `x.isNegative`                                          | 负数判断                                                         |
| `x % 2 == 0` / `x % 2 != 0` / `x % 2 == 1`                                              | `x.isEven` / `x.isOdd`                                  | 奇偶判断                                                         |
| `x ?? 0` / `x ?? 0.0` / `x ?? ""` / `x ?? []` / `x ?? false` / `x ?? true`              | `.orZero` / `.orEmpty` / `.orFalse` / `.orTrue`         | 可空常用默认值                                                   |
| `utils.{isNil,isNotNil,head,last}(x)`、`utils.{drop,dropRight}(x, 1)`                   | `.isNull`/`.isNotNull`/`.first`/`.last`/`.tail`/`.init` | 替代 `std:utils`                                                 |
| `integers.{widen,widenShort,widenByte}(x)`、`integers.widenSigned(x)`                   | 由隐式拓宽取代，按 `redundant-widen` 删除               | 见 [zx_integer_widening_plan.md](zx_integer_widening_plan.md) §5 |
| `floats.{isFinite,bits,widen,narrow}(x)`                                                | `.isFinite`/`.bits`/`.toF64`/`.toF32`                   | 替代 `std:float`                                                 |
| `math.{abs,floor,ceil,round,sqrt}(x)`                                                   | `.abs`/`.floor`/`.ceil`/`.round`/`.sqrt`                | 替代 `std:math` 单目函数                                         |
| `strings.{trim,trimStart,trimEnd}(s)`、`bytes.fromText(s)`                              | `.trimmed`/`.trimmedStart`/`.trimmedEnd`/`.bytes`       | 替代 `std:string` / `std:bytes`                                  |
| `obj.pick([...])` / `obj.omit([...])`                                                   | `obj.pick(...)` / `obj.omit(...)`                       | 兼容过渡期提示，收口后编译器直接报错                             |

#### 层级 2：语义级 Lint（`packages/cli/src/cli/lint/semantic.zig` + `packages/compiler/src/zx/analysis/`）

依赖 `TypeTable` 精准判定，消除语法级潜在歧义：

- **任意二元组变量索引**：已知 `target.kind == Kind.Tuple && target.second == 2` 时，检测 `pair[0]` / `pair[1]` 并提示改用 `pair.value` / `pair.part`；
- **多元组字面量索引**：已知 `target.kind == Kind.Tuple && target.second >= 3 && target.second <= 6` 时，可选提示 `tup[0..5]` → `.first`..`.sixth` / `.last`；
- **非可空数组索引豁免（关键防误报红线）**：
    - 当 `arr[0]`、`arr[1]` 等处于已证明非越界的上下文并直接按非可空类型 `T` 使用时，**禁止提示改用 `arr.first`（`T?`）**，避免强迫引入多余空值解包；
    - 仅在安全可空包装模式或可下溢的 `arr[arr.length - 1]` / `arr[arr.length - k]` 模式时提示。
- **标量比较精准归类**：若存在自定义同名字段（如对象含 `isZero` 字段）或非数值类型参与比较，语义层精准跳过不误报；对 `bool` 仅在明确可读性收益场景（如 `!a.b.c` 链式或按需）提供建议，**不强制把简短 `!flag` 改成 `flag.not`**。

### 7.2 现有全仓代码改造策略

1. **改造顺序严格防卡死**：
    - 必须等 **Wave A + Wave B 全部落地并晋升新 `stage2` 引导器作为 `stage0`** 之后，再启动全仓存量改造；否则 `stage0` 无法编译使用新快捷属性的编译器自身源码。
    - 新增 lint 规则先在单测验证精准度，再随分包改造推进开启门禁，避免在改造完成前让 `zxc lint` 全仓红灯阻断中间波次。
2. **分包渐进改造（严格控制单波体积与可归因性）**：
    - 按依赖从底层到上层分批改造现有源码（优先配套确定性 AST/文本辅助迁移脚本减少手工遗漏）：
        1. `packages/core` + `packages/lint`
        2. `packages/genz`
        3. `packages/compiler/src/rx` + `packages/compiler/src/verification` + `packages/compiler/src/backends`
        4. `packages/compiler/src/zx`
        5. `packages/cli` + `packages/pkgs` + `packages/test`（注：`packages/test` 中专门测试原始 `[0]` / `== null` / `== 0` 底层运算符语义的用例保留不改）
    - 同步清理因改用 `.toU64` / `.bytes` / `.trimmed` / `.abs` 等快捷属性而变成未使用的 `import integers from "std:integer"` / `std:bytes` / `std:string` / `std:math` / `std:float` 导入；
    - 每个批次改造后统一执行 `zxc fmt --write`（同时落地 E5 灵活换行）→ `zxc lint` 零告警验证 → 对应包测试 + `smoke_stage1.py`。
3. **最终门禁收口**：
    - 全仓改造完毕后，将快捷属性 lint 规则正式启用为 `zxc lint` 默认检查项，确保未来新增代码不会回退到 `[0]` / `== null` / `.length == 0` / `.pick([...])` 等冗长写法。

---

## 8. 编译器与工具链改动架构及精确文件落点

### 8.1 零新 IR 部分（Batch 1 核心，改动最小、零后端风险）

1. **ZX 属性分派（主入口）**：
    - [packages/compiler/src/zx/analysis/analyzer/expressions/projections/field.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/field.zx)
        - 保持现有 `Kind.List`/`type_id_string` 的 `.length` 和 `Kind.Map`/`Kind.Set` 的 `.size`；
        - 拆出独立子模块（例如 `projections/builtin/`），按 `target.kind` 分派：
            - `Kind.Tuple` → `.value` / `.part` / `.first`..`.sixth` / `.last` / `.length`；
            - `Kind.Optional` → `.isNull` / `.isNotNull` / `.orZero` / `.orEmpty` / `.orFalse` / `.orTrue`；
            - `Kind.List` / `type_id_string` → `.isEmpty` / `.isNotEmpty` / `.isSingle` / `.first`..`.sixth` / `.last` / `.lastIndex` / `.tail` / `.init`；
            - `Kind.Map` / `Kind.Set` → `.isEmpty` / `.isNotEmpty`；
            - `Kind.Scalar` → 整数/浮点谓词、`.sign`、`bool.not`、`u8` ASCII 谓词与大小写。
        - **Single-evaluation 辅助**：当展开需要引用 `in.target` ≥ 2 次且 `in.target` 不是简单 `Reference` 时，自动包一层单绑定 `Scope`（复用现有 `expressions/selection/reusable.zx` 与 `utilities/bindings.zx` 模式）。
    - [packages/compiler/src/zx/analysis/analyzer/expressions/projections/special.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/special.zx)
        - 处理类型名静态属性：`u8.max`..`i64.min`、`Enum.count`、`T.bitWidth`/`T.byteSize`。
2. **ZX `.last(n)` 方法调用**：
    - [packages/compiler/src/zx/analysis/analyzer/expressions/calls/list/const.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/calls/list/const.zx) & [plan.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/calls/list/plan.zx) & [finish.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/calls/list/finish.zx)
        - 识别 `List` / `string` 上的 `.last(n)`（1 个参数 `u64`），直接降级为安全倒数索引 IR（`Scope` 绑定 `target` 与 `n` → `(__n > 0 && __n <= __t.length) ? Some(__t[__t.length - __n]) : null`），**无需新增 `CollectionKind`**。
        - 同步检查元组上的 `.last(literal)`（可在调用分派入口拦截编译期整数字面量）。
3. **流敏感类型收窄联动**：
    - [packages/compiler/src/zx/ir/canonical/refinement/compare.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/ir/canonical/refinement/compare.zx)
        - 因 `.isNull` / `.isNotNull` 直接生成标准 `BinaryOperator.Equal(x, None)` / `BinaryOperator.NotEqual(x, None)`，验证 `if (x.isNotNull)`、`if (!x.isNull)`、`const ok = x.isNotNull; if (ok)` 与 RX `<If on={$in.x.isNotNull}>` 均自动触发非空收窄。
4. **`pick` / `omit` 连续参数兼容与统一**：
    - ZX 值层：[packages/compiler/src/zx/analysis/analyzer/expressions/selection/keys.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/selection/keys.zx)
    - RX 边界规则：[packages/compiler/src/rx/analysis/value_rules/selection.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/value_rules/selection.zx)
    - RX 类型推导：[packages/compiler/src/rx/analysis/inference/expr/eval_node_compound.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/inference/expr/eval_node_compound.rx) 及键提取辅助函数
    - RX 生成 / lowering（检查 `packages/compiler/src/rx/analysis/` 中所有读取 `pick`/`omit` 参数节点处，统一共享键列表提取逻辑）
5. **RX 属性推导同步**：
    - [packages/compiler/src/rx/analysis/inference/expr/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/inference/expr/) 中处理 `ExprKind.Field` 的路径，同步支持 `Tuple`（`.value`/`.part`/`.first`..`.sixth`/`.last`/`.length`）、`Optional`（`.isNull`/`.isNotNull`/`.or*`）、`List`/`string`/`Map`/`Set`（`.isEmpty`/`.isNotEmpty`/`.first`..`.sixth`/`.last`）及标量基础属性的类型推导，确保 RX 表达式与 ZX 行为一致。
    - [packages/compiler/src/rx/analysis/value_rules/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/value_rules/)：属性访问（`ExprKind.Field`）原本就被允许，无需破坏 RX 无函数调用红线。
6. **Formatter 与 Linter 同步（含 E5 灵活换行）**：
    - [packages/lint/src/layout/model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/model.zx) & [projection.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/projection.zx)：为对象（字面量/对象类型）、数组/元组与函数调用记录精确项数 `count`（或区分 `count == 1` / `<= 3` / `>= 4` 标记）；
    - [packages/lint/src/layout/projection/list.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/projection/list.zx)：将数组强制多行阈值由 `count >= 2` 调整为 `count >= 4`（并同样适用于对象/参数 `count >= 4`）；
    - [packages/lint/src/layout/should_wrap.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/should_wrap.zx)、[measure.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/measure.zx) 与 [scan.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/scan.zx)：移除 `token.object => true` 的无条件强制多行，改为按项数（`1` 不强拆、`2~3` 按 90 列宽度 + 子结构是否多行 + 注释决定、`≥4` 强制多行）统一决策，并修正 `vertical_counts` 统计；
    - [packages/lint/src/layout/gap.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/gap.zx) & [breaks.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/layout/breaks.zx)：核对单行对象 `{ a: 1, b: 2 }` 的内侧空格、单行数组/参数无内侧空格、以及单参数 `fn({ ... })` 紧贴括号不外拆；
    - [packages/lint/src/rx/tag_input.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/rx/tag_input.zx) & [packages/compiler/src/zx/frontend/format_xml.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/format_xml.zig)：将 XML 开始标签的多行强制标志从 `object` 迁至 `multiline`，并确保 RX 属性内短对象 `in={{ user: $ctx.load, items: $in.items }}` 遵循同一灵活换行规则；
    - [packages/lint/src/syntax/boundaries.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/syntax/boundaries.zx) & `packages/lint/src/syntax/style/`：检查并更新对对象/数组/调用的项数收集与旧强制多行检查；
    - **快捷属性 Lint 规则落点（E6）**：
        - 语法级规则：在 `packages/lint/src/syntax/style/` 新增 `shortcut.zx`（或拆分为 `shortcut/{tuple_index,null_check,empty_check,numeric_check,std_call}.zx`）接入 [packages/lint/src/syntax/style/walk.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/syntax/style/walk.zx) 与 [packages/lint/src/source/entry.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/source/entry.rx)；RX 属性表达式同步接入 `packages/lint/src/rx/`；
        - 语义级规则：接入 [packages/cli/src/cli/lint/semantic.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/src/cli/lint/semantic.zig)（消费已分析的 `TypeTable` + `ExpressionTable`，检测任意二元组变量 `pair[0]`/`pair[1]` 及类型相关快捷属性）。

### 8.2 内建一元原语扩展部分（Batch 2，统一单枚举零膨胀）

为避免在 `ExpressionKind` 中为每个 `@builtin` 爆炸式新增十几个种类，建议在 `packages/core` 中引入**一个统一的一元内建转换/查询原语**（扩展 `UnaryOperator` 或新增单一 `BuiltinUnary` 枚举），包含：

- `IntToF64` / `IntTryU8` / `IntTryU16` / `IntTryU32`（`IntWiden*` 合并为 `zx_integer_widening_plan.md` 中的单一 `UnaryOperator.Widen`）
- `IntAbs` / `IntClz` / `IntCtz` / `IntPopCount` / `IntByteSwap` / `IntIsPowerOfTwo`
- `FloatIsFinite` / `FloatIsInfinite` / `FloatIsInteger` / `FloatAbs` / `FloatFloor` / `FloatCeil` / `FloatRound` / `FloatTrunc` / `FloatFract` / `FloatSqrt` / `FloatWiden` / `FloatNarrow` / `FloatBits`
- `BoolToU8` / `BoolToU64`
- `StringBytes` / `StringTrim` / `StringTrimStart` / `StringTrimEnd` / `StringIsBlank` / `StringIsNotBlank`
- `EnumOrdinal` / `EnumName` / `UnionTagName` / `ErrorName`

在 `packages/genz/src/zx/` 的表达式发射器中通过单一结构化 `genz` AST 节点映射到对应 Zig 内建原语（`@abs`/`@clz`/`@ctz`/`@popCount`/`@byteSwap`/`@floatCast`/`@floatFromInt`/`@intFromBool`/`@intFromEnum`/`@tagName`/`@errorName`/`@bitCast`/`std.math.*`/`std.mem.trim*`），严格遵守 `AGENTS.md` 的结构化 `genz` 生成红线（严禁字符串拼接或 `RawCode`）。

---

## 9. 面向 `/goal` 会话的分波实施路线（严格遵循 `WAY.md` 先试点再扩面）

> **调度前提**：按 `AGENTS.md` 规定，本方案属于**功能实现波**，应与高危 ABI/性能/Ownership 架构修复波**严格分离**，不要与 P0 Ownership 清理混在同一未提交工作树内。

### Wave A（核心高收益零新 IR 波 — 建议先做）

- **范围（纯 ZX/RX 前端、分析器与排版引擎，`genz` 零改动）**：
    1. **E1**：二元组 `.value` / `.part`。
    2. **E2**：`T[]` / `string` / `Tuple` 的 `.first`、`.second`、`.third`、`.fourth`、`.fifth`、`.sixth`、`.last` 与 `.last(n)`（单元素倒数索引，含 single-evaluation 保护）。
    3. **E3（阶段 1 兼容期）**：`pick` / `omit` 在 ZX 与 RX 中**同时支持**连续参数 `("a", "b")` 与旧数组参数 `(["a", "b"])`。
    4. **E4（零新 IR 核心高频子集）**：
        - `T?`：`.isNull` / `.isNotNull`（验证流敏感收窄）/ `.orZero` / `.orEmpty` / `.orFalse` / `.orTrue`；
        - 整数 / 浮点：`.isZero` / `.isNotZero` / `.isPositive` / `.isNegative` / `.isNonNegative` / `.isNonPositive` / `.isEven` / `.isOdd` / `.isNaN` / `.isNotNaN` / `.sign`；
        - `u8`：全部 ASCII 字符判断与 `.toLower` / `.toUpper`；
        - `bool`：`.not`；
        - `string` / `T[]` / `Map` / `Set`：`.isEmpty` / `.isNotEmpty` / `.isSingle` / `.lastIndex` / `.tail` / `.init`；
        - `Tuple`：`.length`；数值/枚举类型级常量 `T.min`/`T.max`/`T.bitWidth`/`T.byteSize`/`Enum.count`。
    5. **E5（独立或同波收口，视改动量二选一）**：升级 `packages/lint/src/layout/` 与 RX 格式化引擎，落地“单项不换行、`≤3` 项且不超 90 列且无多行子结构/注释时不换行、`≥4` 项纵向多行”的灵活排版规则（**注意：本波仅改格式化/检查逻辑并跑专属单测，不在本波顺手全仓 `zxc fmt --write` 制造数千行无关 diff**）。
- **试点与验证（Tier 1 快验）**：
    - 先以 1–2 个最小 ZX/RX 单元测试用例验证单次求值（receiver 带调用/副作用只执行 1 次）、越界返回 `null`、`if (x.isNotNull)` 类型收窄、RX `<If>` 表达式及 `zxc fmt`/`zxc lint` 幂等性（格式化两次输出逐字节一致），再扩至完整回归矩阵。
    - 必过：`smoke_stage1.py`（默认红线 `<= 12s / <= 1200 MB / <= 13 MB`）、`packages/compiler` (`test` + `test-rx`)、`packages/lint`、`packages/cli`、`packages/test`、`check_repo_rules.py`、`audit_wave.py`。

### Wave B（全量内建一元原语波 — `core` + `genz` + `compiler`）

- **范围**：
    - 引入统一 `BuiltinUnary`（或扩展 `UnaryOperator`），补齐 5.2–5.7 节中需 Zig `@builtin` / `std.math` / `std.mem.trim*` 降级的属性：
        - 整数：`.toF64` / `.tryU8` / `.tryU16` / `.tryU32` / `.abs` / `.leadingZeros` / `.trailingZeros` / `.onesCount` / `.byteSwap` / `.isPowerOfTwo`（无损整数拓宽归并至 `zx_integer_widening_plan.md`）；
        - 浮点：`.isFinite` / `.isInfinite` / `.isInteger` / `.abs` / `.floor` / `.ceil` / `.round` / `.trunc` / `.fract` / `.sqrt` / `.toF64` / `.toF32` / `.bits`；
        - 布尔：`.toU8` / `.toU64`；
        - 字符串：`.bytes` / `.trimmed` / `.trimmedStart` / `.trimmedEnd` / `.isBlank` / `.isNotBlank`；
        - 枚举 / 联合 / 错误：`.ordinal` / `.name` / `.tagName`。
- **验收**：因触及 `core` IR 与 `genz` 发射，先过 `smoke_stage1.py` 默认红线，再按 Tier 2 关口与 [zx_integer_widening_plan.md](zx_integer_widening_plan.md) W3 合并执行一次清缓存 3 阶段自编译（`stage1 == stage2 == stage3`），**并晋升新 `stage2` 引导器**（为 Wave C 铺路）。

### Wave C（`pick` / `omit` 连续参数全仓切换、快捷属性 Lint 上线与文档收口波）

- **前置**：Wave A + Wave B 已晋升新 `stage2` 引导器作为 `stage0`。
- **范围**：
    1. 批量迁移仓内 `.pick([...])` / `.omit([...])` 为连续参数 `.pick(...)` / `.omit(...)`，移除旧数组参数兼容路径并更新诊断提示；
    2. 实现 **E6 快捷属性 Lint 检测规则**（语法级 `packages/lint/src/syntax/style/` + RX + 语义级 `semantic.zig`），配齐正/反例单测（先通过标志位或专属测试套件验证精准度，确保零误报后再在 Wave D 清零后默认开启）；
    3. 同步更新用户与内部规范文档：[packages/skills/rx/编码约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/skills/rx/编码约定.md)、[rules/RX开发约定.md](file:///Users/xwd/Documents/MatrixAges/zxc/rules/RX开发约定.md)、[rules/代码规范.md](file:///Users/xwd/Documents/MatrixAges/zxc/rules/代码规范.md)（完整写入 E1–E6 新规范，移除旧强制多行条目）。

### Wave D（全仓现有代码分包改造 + `zxc lint` 快捷属性默认门禁清零波）

- **前置**：Wave C 完结，新 `stage2` 引导器已全面支持 E1–E6。
- **范围（可按改动规模拆为 D1/D2 两个独立小波，严禁单波塞入不可控巨量手工 diff）**：
    1. **Wave D1（底层包改造）**：按 E1–E6 改造 `packages/core`、`packages/lint`、`packages/genz` 中的 `[0]`/`[1]`、`== null`/`!= null`、`.length == 0`/`.length > 0`/`== ""`、`== 0`/`!= 0` 等冗长写法（`integers.widen*` 按 `zx_integer_widening_plan.md` W4–W5 `redundant-widen` 同步清理），清理多余 `std:*` 导入并执行 `zxc fmt --write` 统一 E5 灵活换行；
    2. **Wave D2（上层包改造 + 默认门禁启用）**：改造 `packages/compiler`、`packages/cli`、`packages/pkgs`（及非底层运算符专项的 `packages/test`），将快捷属性 lint 规则正式升为 `zxc lint` 默认硬门禁，全仓跑通 `zxc lint` 零告警 + `smoke_stage1.py` + 回归矩阵（收口按需跑一次 Tier 2 刷新最新固定 `stage2` 引导器）。

---

## 10. 验收用例清单（供 `/goal` 会话逐项核验）

1. **二元组 `.value` / `.part`**：
    - `arr.push(1).value.push(2).value` 等价 `[0]` 链式调用；
    - `arr.pop().part` 类型为 `T?`；`arr.reduce(...).part` 类型为 `Acc`；
    - `[1, 2, 3].value` / `[1, 2, 3].part` 编译期报错；
    - `arr.push(1).part`（`void`）用于赋值或返回非 `void` 时编译期报错。
2. **数组 / 字符串 / 元组序号属性与 `.last(n)`**：
    - 空数组 `[]` 的 `.first` ~ `.sixth`、`.last`、`.last(0)`、`.last(1)` 全部安全返回 `null`；
    - 6 元素数组 `.first`..`.sixth` 与 `.last` / `.last(1)`..`.last(6)` 逐一命中正确元素，`.last(7)` 返回 `null`；
    - 带调用的 receiver（如 `buildList().second`、`buildList().last(2)`）严格只执行一次 `buildList()`；
    - 元组 `[10, "ok"].second` 类型为 `string`（非可空），`[10, "ok"].third` 编译期报错；
    - `string` 的 `.first` / `.last` / `.last(2)` 返回 `u8?`。
3. **`pick` / `omit` 连续参数**：
    - ZX 与 RX 均支持 `obj.pick("a", "b")`、`obj.omit("a")`、`obj.pick()`、`obj.omit()`；
    - 重复键、未知键、非字面量变量参数均在编译期准确报错；
    - 与类型工具 `T.Pick("a", "b")` / `T.Omit("a")` 行为、顺序、字段类型复用完全一致。
4. **零成本内建属性**：
    - `if (opt.isNotNull) { ... opt.field ... }` 与 `if (!opt.isNull)` 自动完成非空类型收窄；
    - 非可空对象定义同名字段 `isNull: bool` 时，访问 `obj.isNull` 命中用户字段；
    - 数值 `.isZero`/`.isPositive`/`.isNegative`/`.isEven`/`.isOdd`/`.toU64`/`.tryU32`/`.abs`/`.leadingZeros`/`.isFinite`/`.floor` 等边界值（`0`、`i64.min`、`u64.max`、`NaN`、`Inf`）行为精确无 UB；
    - 字符串 `.isEmpty`/`.isNotEmpty`/`.trimmed`/`.isBlank`/`.bytes` 零拷贝（`sameStorage` 校验通过，无堆分配）；
    - RX 中 `<If on={$in.items.isNotEmpty && $in.user.isNotNull && $in.count.isPositive}>` 正常通过类型推导与代码生成。
5. **函数参数 / 对象 / 数组灵活换行（E5）**：
    - 单项不换行：`fn(x)`、`{ a: 1 }`、`[x]`、`in={{ user: $in.user }}`、`fn({ state, value: 0 })` 经 `zxc fmt` 后均保持单行，且单参数包多行对象 `fn({\n    ...\n})` 不在外层 `(` 拆行；
    - `2~3` 项短结构保持单行：`fn(a, b, c)`、`{ state, value: 0 }`、`{ a: u64, b: string, c: bool }`、`[a, b, c]`、`in={{ user: $ctx.load, items: $in.items }}` 在 `≤ 90` 列且无多行子结构/注释时不换行；
    - `2~3` 项超 90 列、含嵌套多行子块或含注释时自动多行展开；`≥ 4` 项统一纵向多行展开；
    - `enum` 声明保持纵向每成员一行；RX 多行开始标签不受取消 `token.object` 强制多行的影响；
    - `zxc fmt` 满足二次格式化幂等，且 `zxc lint` 对格式化结果零告警。
6. **快捷属性 Lint 检测与全仓改造（E6）**：
    - `zxc lint` 准确检出并给出清晰替换建议：集合方法 `[0]`/`[1]`（→ `.value`/`.part`）、二元组变量 `[0]`/`[1]`（语义层）、`== null`/`!= null`（→ `.isNull`/`.isNotNull`）、`.length == 0`/`.length > 0`/`== ""`/`.size == 0`（→ `.isEmpty`/`.isNotEmpty`）、`== 0`/`!= 0`/`> 0`/`< 0`（→ `.isZero`/`.isNotZero`/`.isPositive`/`.isNegative`）、安全边界三元（→ `.first`..`.sixth`/`.last`/`.last(n)`）以及可由快捷属性替代的 `std:*` / `std:utils` 调用；
    - **零误报验证**：非可空数组正常下标 `arr[0]`、有同名字段的对象访问、简短 `!flag` 均不误报；
    - 全仓改造完成后，全仓 `zxc lint` 零告警、冗余 `std:*` 导入清零、`zxc fmt` 二次幂等。
7. **性能与门禁**：
    - 所有新增属性生成的 Zig 代码无额外堆分配、无运行库依赖、无 `RawCode`；
    - `smoke_stage1.py` 耗时、峰值 RSS、二进制体积相对基线零退化（`STAGE1_SMOKE=PASS`）；
    - `check_repo_rules.py` 与 `audit_wave.py` 全绿。
