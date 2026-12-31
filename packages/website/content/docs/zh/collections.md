ZX 让列表转换和所有权显式可见。输入集合应视为借用数据；需要进行消耗式操作时，先使用 `copy(x)` 复制出自己拥有的值。

### 不用通用循环完成转换

```zx
export type Input = u64[][]

export type Output = u64[]

export default function (in: Input): Output {
    return in.map(
        (row) =>
            row.filter((item) => item > 2).value.reduce(
                (sum, item) => sum + item,
                0
            ).part
    ).value
}
```

`map`、`filter`、`every`、`some` 的回调参数依次为元素、输入索引和原数组；可以只声明需要的参数前缀。`reduce` 的参数依次为累加值、元素、输入索引和原数组。

```zx
values.map((item, index) => item + index)
values.filter(item => item > settings.minimum)
values.reduce((sum, item) => sum + item, 0).part
values.reduce((sum, item) => sum + item)
```

回调以词法方式读取外层绑定，编译器把实际引用的值作为循环输入，生成普通 Zig 循环；不分配动态闭包。引用数据保持借用，不能捕获 Task 句柄或通过回调访问 State。回调体是表达式，可以调用导入的函数。

省略 `reduce` 初值时，以首项开始，从第二项调用回调；空数组返回 `IndexOutOfBounds` 错误。索引类型为 `u64`，`filter` 使用输入位置。`every`、`some` 短路执行，空数组分别返回 `true`、`false`。非 reduce 方法的可选第二实参按顺序求值一次，但箭头回调不通过它取得上下文；外层数据直接按名字引用。

### 按状态条件重复执行

`loop` 接收初始状态和内联规则，返回同类型的最终状态。`while` 先判断，`next` 在条件为真时产生下一状态；不依赖预先构造的计数列表。

```zx
const result = loop(initial, {
    while: state => state.remaining > 0,
    next: state => {
        state.remaining -= 1
        state.processed += 1
    }
})
```

将 `next` 换成 `do`，则至少执行一次步骤，再判断更新后的状态。两者不能同时出现。条件返回 `bool`，步骤必须使用更新块；更新块可包含局部 `const`、`if` 和 `switch`，不能 `return` 或写入 State。

`loop` 只接受初始状态与规则两个参数，回调只声明自身状态参数。当前函数作用域中的输入与 const 可按名字向下只读访问；只有循环状态可以更新，不创建可保存或逃逸的闭包。已有初值绑定仍可读取，状态更新不直接改写它。结果由外层新的 `const` 接收。RX 必须通过 `Call.fn` 调用包含 `loop` 的 ZX 模块，属性值中不允许函数或方法调用；不提供 `forEach`。

生成的程序使用普通 Zig 循环，是否复用对象或列表存储由编译器的所有权与别名分析决定。完整语法及已验证边界见 [loop 使用参考](https://github.com/MatrixAges/zray/blob/master/docs/2026-10-06/loop使用参考.md)。

### 继续传递更新后的列表

消耗式操作返回元组。将结果列表绑定到新名称，不需要的结果用 `_` 丢弃。

```zx
export type Input = u64[]

export type Output = u64[]

export default function (in: Input): Output {
    const items = copy(in)

    const [with_item, _] = items.push(7)
    const [rest, removed] = with_item.pop()
    const [ordered, _] = rest.sort()
    const [reversed, _] = ordered.reverse()

    return reversed
}
```

消耗式操作之后，不要复用旧列表绑定。如果另一个分支还需要保留原值，应在所有权分开的地方用 `copy(x)` 复制。

### 操作结果

| 操作                                 | 结果          | 约束                                              |
| ------------------------------------ | ------------- | ------------------------------------------------- |
| `push(item)`                         | `[T[], void]` | 消耗原列表                                        |
| `concat(items)`                      | `[T[], void]` | 产生更新后的列表                                  |
| `pop()`                              | `[T[], T?]`   | 被移除的值是可选值                                |
| `sort()`                             | `[T[], void]` | 仅数值或字符串元素；无比较器回调                  |
| `reverse()`                          | `[T[], void]` | 返回重排后的列表                                  |
| `with(index, value)`                 | `T[]`         | 替换一个元素；索引为 `u64`，不改变长度            |
| `splice(start, count, replacements)` | `[T[], T[]]`  | `start` 和 `count` 为 `u64`；第二个结果是被移除项 |

列表索引会检查边界，并可能失败。不要把越界访问当成返回可选值的查找方式。

`with` 可在普通函数中表达单元素替换，直接返回更新后的列表。它沿用 ZX 状态下标更新的求值顺序：先求目标列表和索引，检查边界后再求替换值；越界返回 `IndexOutOfBounds`。原列表的可观察值保持不变，编译器只在证明独占消费时复用存储。它不接受负索引，也不扩展列表。完整契约见[列表替换与根导出参考](https://github.com/MatrixAges/zray/blob/master/docs/2026-10-09/流程状态自举/列表替换与根导出参考.md)。

### 可变值语义（`mut`）

对拥有所有权的容器或定长数组做多步更新时，ZX 提供函数内局部 `mut` 投影与 `mut` 参数，在保持值语义和确定性内存释放的同时避免多余复制。

- **单所有者 24 字节容器布局与确定性释放**：列表（`T[]`）、`Map<K, V>` 与 `Set<T>` 采用单所有者 24 字节容器表示，在所有权结束时确定性释放，不依赖垃圾收集器或引用计数。`mut` 原地更新直接修改已拥有存储；仅在确实需要于修改后保留旧快照时，才显式调用 `copy(x)`。
- **局部 `mut` 槽位与元素投影**：可以对拥有所有权的位置表达式建立局部 `mut` 投影（`mut xs = buf`、`mut node = s.nodes[i]`），也可以通过 `mut bucket = s.m.get(k) ?? []` 完成单次哈希探测的 `Map` 原地更新。建立投影后即可直接就地改写元素或字段（如 `xs[0] = 1`、`node.count += 1`、`bucket = bucket.push(v).value`）。右值必须是位置表达式或 `m.get(k) ?? init`，不能直接写裸字面量或构造调用。
- **`mut` 函数参数与向下转发**：私有或导出的 ZX 函数都可以声明 `mut` 参数（`function step(mut items: u64[], delta: u64): void`）。外层调用时必须在对应实参前写 `mut`（`step(mut items, delta)`）；而在 `mut` 函数或 `mut` 投影内部向下转发已有 `mut` 参数或投影时，内层调用点省略 `mut`（`bumpAt(items, delta)`）。

```zx
export type Entry = { key: u64, value: u64 }

export type Input = { entries: Entry[], bonus: u64 }

export type Output = { grouped: Map<u64, u64[]>, total: u64 }

export default function (in: Input): Output {
    const buf: u64[] = Array.filled(in.entries.length, 0)
    const grouped: Map<u64, u64[]> = Map.empty()

    mut xs = buf

    if (xs.is_not_empty) {
        xs[0] = 1
    }

    return loop({ i: 0, totals: xs, grouped }, {
        while: s => s.i < in.entries.length,
        next: s => {
            const entry = in.entries[s.i]
            mut bucket = s.grouped.get(entry.key) ?? []
            bucket = bucket.push(entry.value).value
            stepTotals(mut s.totals, s.i, in.bonus)
            s.i += 1
        },
        return: s => ({
            grouped: s.grouped,
            total: s.totals.reduce((acc, v) => acc + v, 0).part
        })
    })
}

function stepTotals(mut totals: u64[], index: u64, bonus: u64): void {
    bumpAt(totals, index, bonus)
}

function bumpAt(mut totals: u64[], index: u64, bonus: u64): void {
    totals[index] += bonus
}
```

`mut` 借用严格遵守函数内独占与零逃逸边界：

- **只读根不可借用为 `mut`**：函数入参（`in`、`in.*`）、`useState` 快照、模块 `export const`、`walk` 帧以及 `loop` 捕获的外层只读绑定不能作为 `mut` 投影、传入或写入。
- **调用点 `mut` 规范**：外层调用 `mut` 参数必须显式写 `mut`，非 `mut` 参数严禁多写 `mut`；在 `mut` 函数或投影内部转发时则省略 `mut`。
- **禁止重叠读取与双重 `mut` 借用**：同一调用或活性区间内不能同时出现同一根或重叠下标的读取与 `mut` 借用（例如先写 `const n = xs.length` 再调用 `step(mut xs, n)`，而不要写 `step(mut xs, xs.length)`；禁止 `swap(mut a[i], mut a[j])`；在 `mut` 投影存活期间不要读取其父容器）。
- **零逃逸约束**：`mut` 绑定与投影不能经 `return` 返回，不能被闭包（`.map`、`.parallelMap`、`async` 任务）或生成器 `yield` 捕获，也不能用于 `extern "c"` 参数。
- **纯编排边界**：RX `<Call>`、`<Module>` 与 `<Loop>` 边界保持纯值进出，不能调用带有 `mut` 参数的 ZX 函数。

分配的生命周期由宿主负责。返回列表不会把它的 arena 移交给垃圾收集器。继续阅读[宿主集成](/docs/host-integration)。
