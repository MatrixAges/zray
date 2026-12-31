# RX 开发约定

本文统一整合原应用侧 RX 编排约定（`编码约定`、`消除循环依赖`、`验证与交付`）与 zray 编译器内部 RX 实现和回归规范。ZX 语法、类型、所有权速查及 `zxc lint` 检查规则见 [代码规范](代码规范.md)，文档读者边界见 [文档分工](文档分工.md)。

---

## 一、RX 编排与编码约定

### 基本原则与组织业务文件

- RX 描述流程和模块协作，ZX 承载具体业务计算。
- 一个模块承担清晰的业务职责，以规范化文件路径作为唯一身份。
- 父模块编排子模块，子模块不反向调用父模块；模块之间通过明确的输入输出交换数据。
- RX 可以调用其他 RX 和 ZX；**ZX 依赖中禁止出现 RX**，导入、类型导入、再导出及包别名遵守同一方向。
- 组合多个效果和阶段时，把调用顺序放在 RX 中；算法本身的循环和只读查询保留在 ZX。
- 禁止循环依赖；需要双向协作时，按 [消除循环依赖](#消除循环依赖) 重新划分职责和调用顺序。
- 仅使用当前 `zxc` 版本公开支持的语法和能力。

按业务用途命名和分组，例如：

```text
checkout.rx
users/
  load.rx
orders/
  create.rx
```

`checkout.rx` 负责协调结算流程；`users/load.rx` 负责取得用户信息；`orders/create.rx` 负责创建订单。

每个普通 RX 文件以 `Module` 为根。不要给 `Module` 添加 `name`，也不要再套一层 `Pipeline`。模块由完整文件路径区分，因此 `users/load.rx` 和 `orders/load.rx` 可以同时存在。

### 编排复杂度与复用

- 顺着 RX 标签应能读出阶段顺序、数据来源和效果边界。审查分支或循环时，看它是否改变后续调用、停止时机、执行顺序或效果。单个阶段内部的筛选、遍历、字段转换和状态推进归该阶段的 ZX 函数。
- 如果复用已有 RX 要求增加模式开关、叠加分支或反复组装中间状态，就重审 ZX 函数的职责和输入输出。由 ZX 提供调用方真正共享的计算和规则，返回决定下一步所需的结果。各自的 RX 直接调用共享函数。整段流程、顺序和效果都相同，才复用整段 RX。
- 同一阶段的复杂逻辑应收进职责明确的 ZX 函数。在多个 RX 文件之间移动标签只会增加阅读跳转。比如，RX 用 `Loop` 和 `on` 表达何时再次调用目标模块，ZX 计算下一轮的输入和决定是否继续所需的结果。
- `genz` 内部线性 `mut` AST 构建流水线（如各运行时的 `build.zx`，因 RX `<Call>` 有意禁止传入 `mut` 参数）属于原地状态累积的底层发射入口，豁免“禁用顺序 ZX 总控”约束。

### 声明输入输出

在 `Module` 顶部可先声明纯编译期局部前缀 `<Prefix as="<name>" from="<base>" />`（由 `zxc format` 自动置于 `<Type>`、`<State>`、`<Args>` 及所有执行节点之前），再用 `<Type>` 引入类型、`<State>` 声明状态边界、`<Args>` 声明接口。`Type` 的 `as` 必填且当前模块唯一，`from` 默认省略前导 `./` 和 `.zx`（与 `Call.fn`、`Call.module`、`Module.fn`、`State.from`、`Import.from` 一样支持 `../`、`../../`、`..N/`、`^<dir>/`、`@/`、`@<name>/`、`~scope/pkg/...` 与 `<pkg>/...`）；`in`/`out` 使用类型表达式：

```xml
<Module>
    <Type from="calculate_total" as="Total" />

    <Args in={Total.Input} out={Total.Output} />

    <Call fn="./calculate_total" in={$in} />

    <Return value={$ctx.calculate_total} />
</Module>
```

复杂类型在 ZX 中定义一次，RX 通过别名引用。`Type` 可以多个，别名不得冲突；`Args` 置于类型声明之后、编排之前，最多一个。标量可直接写内建类型，没有输入或输出时使用 `void`。接口约束调用和所有返回路径，保留未使用的声明字段。

只转发完整输入并返回一个 ZX 函数结果时，直接使用 `Module.fn` 简写：

```xml
<Module fn="./calculate_total" />
```

简写自动继承函数的 `Input`/`Output`，且与子节点互斥（不能再添加子标签）。需要组装参数、处理结果或增加阶段时保留完整 `Module`。`Input`/`Output` 标签及 `Module.in`/`out` 名称标注已移除，新编排明确写出 `Args`。

### 复用目录接口

目录中的 `index.zx` 只负责汇总本目录及子目录的对外公开接口（`./...`，且至少汇总 `2` 个不同的本地来源模块），不写本地函数或类型实现，也不转发 `../`、`..N/`、`^<dir>/`、`@/`、`@<prefix>/`、`~scope/`、`std:`、`zig:`、`c:` 等外部路径。例如 `totals/index.zx`：

```zx
export { default as calculateTotal } from "./calculate_total"

export type { Input, Output } from "./model"
```

ZX 消费者可以通过 `import { calculateTotal } from "./totals"` 调用函数，通过 `import type { Input, Output } from "./totals"` 复用类型；`as` 支持显式别名。

除 `0–2` 层相对路径（`./`、`../`、`../../`）、`<pkg>/...` 与作用域包 `~scope/pkg/...` 外，跨深层目录或模块内高频前缀复用统一支持四种正交路径语法（适用于 ZX `import`/`export` 与 RX `<Type from>`、`<State from>`、`<Import from>`、`<Call fn>`、`<Call module>`、`<Module fn>`）：

1. **`..N/<subpath>`**：数字回退 `N` 层父目录（`N = 1..64`，严禁越出包根）。`zxc lint` 对原始 `≥3` 层 `../` 报阻断 `error[deep-relative-import]`，`zxc format --write` 自动将 `≥3` 层 `../` 折叠为 `..N/`，并将 `..1/` / `..2/` 展开为 `../` / `../../`。
2. **`^<dir>/<subpath>`**：沿当前文件到包根的祖先链匹配目录锚点；包内命中多个同名祖先时报阻断 `error[ambiguous-ancestor-prefix]`，须改写为 `^<parent>/<dir>/<subpath>` 消歧。
3. **文件内局部前缀（`import prefix` / `<Prefix>` + `@<name>/<subpath>`）**：RX 在 `<Module>` 顶部写 `<Prefix as="part" from="genz/analysis/partition" />`（`as` 不带 `@`，`from` 禁 `std:*`/`zig:*`/`c:` 与同文件前缀套娃），模块内按 `"@part/exports/indexed"` 引用；与包级 `prefixes` 重名遮蔽报 `prefix-shadow-conflict`，零次引用报 `unused-prefix`。
4. **包根 `@/` 与 `pkg.yaml` `prefixes`（`@<name>/<subpath>`）**：`@/` 指向当前包源码根；在 `pkg.yaml` 顶层声明 `prefixes: { "@<name>": "<dir>" }` 后，包内可用 `@<name>/<subpath>` 引用对应目录。

RX 使用 `<Type from="totals" as="Total" />` 后，通过 `Total.Input`、`Total.Output` 声明 `Args`。

`export * from "./const"` 汇总命名类型、常量和函数；`export type * from "./model"` 只汇总类型。普通 `import` 不自动公开，星号不包含默认函数。需要让默认调用 `<Module fn="./totals" />` 或 `Call.fn` 调用目录时，在 `index.zx` 中明确写出 `export { default } from "./calculate_total"`。

调用上例的命名导出写 `<Call fn="totals.calculateTotal" in={$in} />`（同样支持 `^dir/totals.calculateTotal`、`@part/totals.calculateTotal`、`..3/totals.calculateTotal`、`~scope/pkg/totals.calculateTotal` 等展开路径），结果为 `$ctx.calculateTotal`。完整名称对应的 ZX 文件或目录入口优先，找不到时在 `totals.zx` 或 `totals/index.zx` 中查找 `calculateTotal`。

引用目录 barrel 时直接写目录路径 `./totals` 或 `@/totals`（若目录下存在子目录 barrel `./index/index.zx`，同目录写成 `./index` 允许访问该子桶）。存在 `totals.zx` 时优先选择文件，否则选择 `totals/index.zx`。公开名字必须唯一，所有导入和重导出均参与无环检查。

`zxc lint` 会以阻断式错误强制执行以下 6 条目录聚合规范（后 5 条均按展开后的规范化目标路径检查）：

- **`prefer-barrel-import`**：从同一非当前、非祖先目录导入 `2` 个及以上不同非子桶模块时，必须通过该目录的 `index.zx` 合并导入（同目录 `./`、纯祖先上溯 `../` 及子目录 barrel 目标豁免）；
- **`no-barrel-bypass`**：当目标非当前、非祖先目录已存在 `index.zx` 时，禁止直接导入其内部子文件；
- **`barrel-explicit-index`**：ZX `import`/`export` 与 RX `from`/`module`/`fn` 禁止显式书写冗余 `/index` 后缀（子目录 barrel 目标除外），应直接写目录路径；
- **`barrel-self-import`**：禁止同目录 `.zx` / `.rx` 回引自身目录的 `index.zx`（如 `"."`、`"./"`、`"./index"` 或 RX 中的 `index` / `index.*`），目录内部直接引用 `./` 兄弟文件；
- **`barrel-local-exports-only`**：`index.zx` 只能再导出本目录及子目录下的 `./...` 模块，禁止重导出 `../`、`..N/`、`^<dir>/`、`@/`、`@<prefix>/`、`~scope/`、`std:`、`zig:`、`c:` 等外部依赖；
- **`barrel-min-sources`**：`index.zx` 必须汇总至少 `2` 个不同的本地来源模块，禁止只包装单一来源的转发空壳。

### 包入口与导出

应用、可执行程序和服务在 `pkg.yaml` 中用 `entry` 指定入口，只接受包内的 `.rx` 文件（含 `.gateway.rx`）。
库包用 `exports` 声明公开模块，与 `entry` 互斥。编排模块直接指向 `.rx`，纯计算、类型或常量模块直接指向 `.zx`，禁止添加空的 `.rx` 包装文件。
作用域包名使用 `~scope/pkg`（替代旧 `@scope/pkg`，包名禁用 `@`，误写报 `invalid package name; use lowercase name or ~scope/name`）；`pkg.yaml` 顶层可选声明 `prefixes: { "@<name>": "<dir>" }` 供包内模块通过 `@<name>/<subpath>` 引用。

### 调用其他模块与 ZX 函数

在 `checkout.rx` 中组合用户和订单模块：

```xml
<Module>
    <Call module="users/load" in={$in.user_id} />

    <Call
        module="orders/create"
        in={{ user: $ctx.load, items: $in.items }}
    />

    <Return value={$ctx.create} />
</Module>
```

`module` 对本地 RX 按当前文件所在目录填写，通常省略 `.rx`（同时支持 `..N/`、`^<dir>/`、`^<parent>/<dir>/`、`@/`、`@<name>/`、`~scope/pkg/...` 与 `<pkg>/...`；原始 `≥3` 层 `../` 触发阻断 `error[deep-relative-import]`，由 `zxc format --write` 自动折叠为 `..N/`）：

| 当前文件         | module          | 调用的文件    |
| ---------------- | --------------- | ------------- |
| checkout.rx      | `users/load`    | users/load.rx |
| users/profile.rx | `load`          | users/load.rx |
| users/profile.rx | `./load`        | users/load.rx |
| orders/create.rx | `../users/load` | users/load.rx |

引用必须对应实际文件。不要把目录当作模块入口，也不要通过更换路径写法或复制文件来回避循环依赖。

RX 模块中的具体计算使用 `Call.fn`（与 `Call.module`、`Module.fn`、`Type.from`、`State.from`、`Import.from` 共用同一静态路径展开规则，支持 `./`、`../`、`../../`、`..N/`、`^<dir>/`、`@/`、`@<name>/`、`~scope/pkg/...` 与 `<pkg>/...`），例如 `users/load.rx`：

```xml
<Module fn="load_user" />
```

`Call.fn` 和 `Call.module` 必须二选一，不能同时填写；`service` 仅用于 `Route`。

命名调用使用 `<Call fn="operations.normalize" in={$in} />`（同样支持 `^dir/operations.normalize`、`@part/operations.normalize` 等）：先解析完整文件名及对应目录入口，找不到时按最后一个点拆分，解析模块并查找其公开函数。命中完整文件后，该文件的编译错误或缺少默认函数直接报错。`Call.fn` 只能解析模块的默认导出或显式 `export` 的公开函数，禁止并会在编译期拒绝指向 ZX 文件内私有纯函数。同一写法始终用 `$ctx.normalize` 绑定结果。名字、类型、State 授权、依赖图和 CLI 使用相同的静态选择。

`[...]`、`fn(...)`、`{ ... }` 已分行时，若只有 0–3 项、无注释且整行能放进 90 列，`zxc format` 会折回单行并去掉尾逗号。唯一的实参或数组元素必须分行时，外层括号仍紧贴它，如 `foo({ ... })`、`[{ ... }]`。

#### 传递数据与默认输入省略

- `$in` 表示当前模块接收的输入；`in` 明确传给被调用模块或函数的数据。
- `Call` 不接受 `name` 也不接受 `out`。普通调用取目标最后路径段并去掉源码后缀；点号 `fn` 取末段函数名，绑定为 `$ctx.<name>`；`Task`（包括带 `out` 的顺序 `Task`）使用 `$ctx.task.<name>`。`Task.out` 为可选花括号表达式，在子步骤结束后聚合结果，不能与同一任务的 `Return` 并用。
- `Call` 目标文件名不得为保留名 `task`；两类结果可同名，同一作用域同类结果不得重名。返回 `void` 的调用保留执行但不产生 `$ctx` 值绑定；`Input` 为 `void` 的 `Call.module` 可直接调用。无返回值的 ZX 函数写法见 [代码规范 — 无返回值与函数内自递归](代码规范.md#无返回值与函数内自递归)。
- 顺序步骤可省略对同层紧邻 `Call`、`Loop` 或 `Task.out` 输出的直接 `in` 引用（使用 `zxc format --write` 会自动省略，`zxc lint` 会提示需要格式化）。分支分别计算自己的默认输入，直属并行 `Call` 独立传参。传入 `$in`、显式字段访问、其他值和跨步骤引用保留 `in`。
- 只传递完成当前职责所需的数据；不要用全局共享状态代替明确的输入输出。

### 组合与控制流程

| 标签                  | 用途                                                                        |
| --------------------- | --------------------------------------------------------------------------- |
| Module                | 一个普通 RX 文件的业务流程                                                  |
| Prefix                | 在模块顶部声明局部路径前缀（`as`、`from`）                                  |
| Type                  | 引入带明确命名空间的 ZX 公开类型                                            |
| Args                  | 声明模块输入输出类型                                                        |
| Call                  | 调用 RX 模块或 ZX 函数                                                      |
| Task                  | 为一组相关步骤命名                                                          |
| Parallel              | 组合可并行的 Task 或 Call                                                   |
| If、Else              | 按布尔条件选择分支                                                          |
| Switch、Case、Default | 按值匹配多个分支                                                            |
| Return                | 返回流程结果                                                                |
| Emit                  | 发出业务事件                                                                |
| Import                | 声明可选的模块组合依赖                                                      |
| Loop                  | 跨编排边界重复执行单个 Call                                                 |
| State                 | 声明模块可访问的共享状态边界                                                |
| Provider              | 容器包裹或自闭合替换 State、Context 或能力实现（含 `cap.method` 与 `args`） |
| Dispatch              | 向 State 分发动作更新共享状态                                               |
| Transaction           | 将多项 State 更新作为原子提交                                               |

旧 `<Store>` 标签已移除，统一改用 `*.state.zx` 与 `<State from="..." as="..." />`。

直接 `Call` 不需要重复写 `Import`。`Import` 不提供模块别名，也不代表立即执行被引用模块。模块身份必须来自规范化文件路径，`Import` 与所有嵌套节点中的 `Call.module` 都构成依赖边；自引用、间接环、条件分支环及未使用 `Import` 的环都必须拒绝（不提供关闭环检测选项，共享子模块、重复调用和合法菱形依赖不应误判为环）。

`Parallel` 中的步骤应能够独立处理输入，不能依赖彼此尚未产生的结果。直属 `Task` 是独立分支，`Return` 结束该分支，全部分支完成后通过 `$ctx.task.<Task.name>` 公开返回值。顺序 `Task` 可用 `out={...}` 聚合内部结果，并通过 `$ctx.task.<name>` 公开。未写 `out` 时仍是局部分组，其 `Return` 结束所在模块或并行分支。`Task.out` 与同一任务的 `Return` 不可同时使用；`out` 必须用花括号表达式，不能写字符串绑定路径。`Task` 不能直接嵌套 `Task`。`Case` 和 `Default` 只能放在 `Switch` 中。

布尔条件使用 `<If on={condition}>`，直属步骤是真分支；可选 `<Else>` 包裹假分支，必须是 `If` 的最后一个子标签且只能出现一次（不增加 `Then`）。`on` 必须为布尔表达式，省略 `Else` 时假分支继续后续步骤。分支内部结果只在当前分支及子层可见；需要返回时在各分支显式 `Return`。多值与标签联合匹配使用 `<Switch on={subject}>` 与 `<Case value={Union.Variant}>`（检查穷尽或 `<Default>`），并在匹配分支内直接通过 `<subject>.<Variant>` 读取对应变体的载荷。

需要重复同一个调用时，使用 `<Loop on={$in.running}>` 包一个静态 `Call`。`Call.in` 是初值，`on` 中的 `$in` 是每轮的当前状态。`Call` 必须返回同型非 `void` 状态。条件变为 `false` 后，最终状态沿用 `Call` 目标的结果名（如 `$ctx.step`）。只在循环跨越实际编排边界时使用 `Loop`（禁止在 `Call` 上声明 `while`）；集合遍历等纯算法放在 ZX 中。

#### 用 ZX 函数做分支判断或分类

RX 把分类交给 ZX 时，若至少有两个非默认分支，且每个分支都用 `==` 比较同一个无副作用的主体（`Scalar`、`Enumeration`、`ErrorSet` 或 `TaggedUnion`），应写成 `match <subject> { ... }`，否则 `zxc lint --semantic` 报 `error[shortcut]`。

```zx
export type Input = u16

export type Output = string

export default function (in: Input): Output {
    return match in {
        200 => "OK",
        404 => "Not Found",
        _ => "Other"
    }
}
```

分支只写匹配值，禁止重复比较主体，如 `match flag { flag == true => ... }`，否则 `zxc lint` 报 `error[shortcut]`。对 `T?`、`u8[]`、对象、元组或混合条件，保留条件式 `match { ... }`。

ZX 辅助函数里的长算术、位运算或空合并表达式用 `const expression` 列表。括号内首行写 `- a`，下一行写 `- add b`。在中缀运算符处折行会触发 `zxc lint` 的 `multiline-binary-expression` 错误。

### 属性字符串、表达式与对象复用

引号表示字符串，花括号表示 ZX 表达式。写 `in="hello"` 传入字符串，写 `in={$in}` 传入模块输入；`in="$in"` 只会传入字面字符串。对象使用双层花括号，如 `in={{user: $in.user}}`，外层是属性边界，内层是 ZX 对象。

RX 属性值仅负责数据引用、组装、内建零成本快捷属性读取（含 `Map` 的 `.size`、`.is_empty`、`.is_not_empty`、`.values`、`.keys` 及 `Set` 的 `.size`、`.is_empty`、`.is_not_empty`、`.values`，例如直接传递 `$state.sessions.last_seen.values` 或判断 `$ctx.users.is_not_empty`）、标签联合变体构造（`Union.Variant(value)` / 单位变体）和简单运算；禁止普通函数/方法调用、lambda、状态更新块和 `loop`，包括嵌套对象、分支或模板中的普通调用。`pick`/`omit` 仅作为静态字段组装：接受连续字符串字面量参数（允许 0 个参数，不再接受数组包装），解码后拒绝未知与重复字段，receiver 递归执行同一值边界；不得据方法名放开导入函数调用。普通属性编译、项目类型推导和 `State` 初值必须共用这一边界。

复用整个对象时使用展开，修改的字段放在展开之后；嵌套子字段可直接写点路径展开（如 `{ ...$in, user.age: 18 }`），字段名与局部变量同名时使用简写。只需部分字段时用 `object.pick("field")` / `object.omit("field")`：

```rx
<Call
    fn="validate"
    in={{
        ...$in.pick("user", "items"),
        limit: $ctx.configuration.limit
    }}
/>
```

每个参数都必须是静态字符串字面量，不能传入运行时变量、数组包装或调用。结果按来源类型的字段顺序保留并直接复用字段类型，类型须由 `Args`、调用接口或明确构造确定；空 `pick` 得空对象、空 `omit` 保留原对象，来源的求值和错误仍会发生。展开和覆盖保留来源求值，不改变调用次序、短路或覆盖语义。

表达式内部直接写 `<`、`&&`、模板，不使用 XML 实体转义；字符串中的特殊标签字符仍按 `&amp;`、`&quot;` 等规则转义。调用路径和 `Task.name` 是静态字符串；`fn="load"`、`module="orders"` 已分别省略 `.zx`、`.rx` 后缀。`Type` 来源导出的枚举成员可用于值属性（如 `Total.Status.Ready`），不同来源的同名枚举不能互换。RX 整数属性值（如 Gateway 字节上限、`Route.timeout_ms` 等）使用带花括号的静态整数；状态写入直接由编译器对 `useState`/`useDispatch` 与 Effect Module 自动推导，无需 `setter`。

RX 的 `value` 出现嵌套三元时，使用 `If` 或 `Switch` 标签组织分支，或把判断移到 ZX 函数合并后取得判断值。何时能原地更新、何时要 `copy(x)`，见 [代码规范 — 所有权一页速查](代码规范.md#5-所有权一页速查)。

### 对外接口与持续状态

- 对外接口写在 `*.gateway.rx`：`Gateway` 声明接口配置，`Group` 组织路径，`Route` 将入口映射到业务模块。
- 持续状态写在 `*.state.zx`：通过 `createState` 声明类型与 `initialState`（可按职责导出默认或具名 slice，并配套 `createSelector`/`createAction`/`createListener`），由业务 `<Module>` 经 `<State from="..." as="..." />` 声明可读能力边界，并在 ZX 中通过 `useState` / `setState` / `useSelector` / `useDispatch` 访问，或通过 `$state.<alias>` 在 RX 表达式中读取不可变视图。

`Gateway` 和 `State` 的 `name` 表达接口或状态的业务名称，不是普通模块的身份。`<State>` 的 `as` 仅用于模块内状态命名空间与 `<Provider state={...}>` 根覆盖。不要用接口文件编排普通业务流程，也不要用全局 `State` 代替所有业务输入输出。

#### 容器式 `<Provider>`、洋葱包装与 `Context` 注入

- **容器作用域与自动恢复**：`<Provider context="..." value={...}>`、`<Provider state={...}>` 与 `<Provider capability="..." with="..." args={...}>` 均支持容器包裹形态 `<Provider ...> ... </Provider>`，支持任意层嵌套，离开 `</Provider>` 立即自动恢复外层绑定，块内 `$ctx.*` 绑定对块外完全透明（同时保留无子节点自闭合 `<Provider ... />` 对当前外围块剩余步骤生效的兼容语义）。
- **`capability="cap.method"` 单方法直绑**：写 `capability="cap"` 时替换整组能力（可达调用图中被调用的任何方法缺失仍报错，守护测试沙箱）；写 `capability="cap.method"` 时仅绑定单个方法，`with` 可指向默认导出单函数的 `.zx` 或导出同名成员的模块，其余方法自动透传外层。
- **统一 `with` 洋葱叠加与截断覆盖**：被包裹步骤永远命中最近内层 `<Provider>`；若内层 `with` 实现内部**调用**了同能力，因实现本身处在外层 `<Provider>` 作用域中，编译期自动串接外层形成洋葱叠加；若内层实现**未调用**同能力（如静默实现或 `std:test/log`），外层不可达即自然截断覆盖。跨 `.rx` 子模块边界同样遵守封口语义：只要子模块包装体保留对原能力的调用，父模块外层 `<Provider>` 即可继续叠加。
- **`args={{ ... }}` 与 ZX `Context` 注入**：`args` 仅允许搭配 `capability` + `with` 使用；静态常量 `args` 直接在克隆期常量内联进结构化 IR（零额外参数），含 `$in`/`$ctx`/`$state` 的动态 `args` 走只读证据槽沿纯 ZX 辅助函数链自动冒泡；接收方在 `.zx` 中导出对象类型 `export type Context = { ... }` 并在默认函数第二参数写只读 `(in: Input, ctx: Context): Output` 或 `(in: Input, { ... }: Context): Output`（不可加 `mut`，禁用于 `Seq`/`Cursor`/`export extern "c"` 及普通 `<Call>`）。处理函数体内的 `useEffect` 自动继承所在 `<Call>` 的词法 `<Provider>` 栈。

`tag_error.zx`（包装实现，只读第二参数 `Context` 接收每层参数）：

```zx
import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(`[${name}] ${in}`)
}
```

`log_event.zx`（业务函数，签名保持不变）：

```zx
import log from "std:log"

export type Input = string

export type Output = void

export default function (in: Input): Output {
    log.error(in)
}
```

`wrap_dynamic.rx`（`std:test/log` 截断真实输出，内层用动态 `$in.tenant` 包装并在出块后自动恢复）：

```rx
<Module>
    <Type from="std:test/log" as="TestLog" />

    <Args in={{ tenant: string, message: string }} out={TestLog.LogEntry[]} />

    <Provider capability="logger" with="std:test/log">
        <Provider
            capability="logger.error"
            with="./tag_error"
            args={{ name: $in.tenant }}
        >
            <Call fn="./log_event" in={$in.message} />
        </Provider>

        <Call fn="./log_event" in={$in.message} />

        <Call fn="std:test/log.entries" />
    </Provider>

    <Return value={$ctx.entries} />
</Module>
```

### 驱动 ZX 导出的双向游标

1. 用 `<Call fn="./workflow" in={$in} />` 创建游标，调用 `./workflow.start` 一次。由 ZX 函数匹配返回的 `CursorStep<Y, R>`，将 `Yielded(cmd)` 解为待处理命令，将 `Done(r)` 解为停止条件和终值。
2. `<Loop>` 只包一个调用，传入新游标和解出的步骤。被调用模块用 `<Switch>` 分派命令，ZX 处理函数按需在 `<State>` 授权下访问状态或调用外部能力。
3. 用 `<Call fn="./workflow.next" in={[$in.cursor, $ctx.reply]} />` 回传答复，解出新步骤并返回同型循环状态。遇到 `Done` 直接结束。循环只通过状态推进，模块依赖保持无环，游标不得存入 `State` 或交给并行分支。

先用 `decode.zx` 把步骤转换成循环条件和对应的值。运行中按 `cache` 选择查询方式，结束后返回 `found`：

```zx
export type Input = CursorStep<{ cache: bool, key: u64 }, bool>

export type Output = {
    running: bool,
    cache: bool,
    key: u64,
    found: bool
}

export default function (in: Input): Output {
    return match in {
        Yielded(v) => {
            running: true,
            cache: v.cache,
            key: v.key,
            found: false
        },
        Done(r) => {
            running: false,
            cache: false,
            key: 0,
            found: r
        }
    }
}
```

入口创建并启动游标，把新游标和解出的步骤传给 `drive.rx`：

```rx
<Module>
    <Call fn="./workflow" in={$in} />

    <Call fn="./workflow.start" />

    <Call fn="./decode" in={$ctx.start.part} />

    <Call module="./drive" in={{ cursor: $ctx.start.value, step: $ctx.decode }} />

    <Return value={$ctx.drive.step.found} />
</Module>
```

`drive.rx` 每轮只调用一次 `step.rx`。如果启动时就已完成，循环直接返回初始状态：

```rx
<Module>
    <Loop on={$in.step.running}>
        <Call module="./step" in={$in} />
    </Loop>

    <Return value={$ctx.step} />
</Module>
```

`step.rx` 用 `<Switch>` 选择查询函数（假设已有接收键并返回布尔值的 ZX 函数 `cached` 和 `fetch`）：

```rx
<Module>
    <Switch on={$in.step.cache}>
        <Case value={true}>
            <Call fn="./cached" in={$in.step.key} />
            <Call fn="./workflow.next" in={[$in.cursor, $ctx.cached]} />
            <Call fn="./decode" in={$ctx.next.part} />

            <Return value={{ cursor: $ctx.next.value, step: $ctx.decode }} />
        </Case>

        <Case value={false}>
            <Call fn="./fetch" in={$in.step.key} />
            <Call fn="./workflow.next" in={[$in.cursor, $ctx.fetch]} />
            <Call fn="./decode" in={$ctx.next.part} />

            <Return value={{ cursor: $ctx.next.value, step: $ctx.decode }} />
        </Case>
    </Switch>
</Module>
```

### 编写前后检查

- [ ] 每个业务文件都有一句话可以描述的职责。
- [ ] `module` 指向正确的文件或已声明包模块，`fn` 对应应用提供的函数。
- [ ] 各调用的输入输出衔接明确。
- [ ] 子模块没有反向调用父模块，模块之间不存在循环。
- [ ] 并行步骤不依赖彼此的执行顺序。
- [ ] 失败处理与最终返回值符合业务要求。

---

## 消除循环依赖

模块不能相互调用，但业务仍然可以完成多阶段协作。关键是让一个明确的父模块安排顺序，并通过输入输出把各阶段连接起来。

### 先判断为什么形成环

遇到 A → B → A，先记录实际文件路径和形成环的调用位置，然后回答：

1. A 为什么需要 B 的结果，B 又为什么需要 A？
2. B 需要的是 A 的已有数据、A 的某项计算能力，还是 A 的整个流程？
3. 谁负责调用顺序、事务、失败处理与最终输出？
4. 所谓循环是模块相互依赖，还是业务时间线上需要多个处理阶段？

业务顺序 `处理 A → 处理 B → 再处理 A 的结果` 并不要求存在 `A → B → A` 的模块依赖。通常缺少的是一个明确的协调者，或模块职责划分过粗。

### 方案选择

| 真实需求                         | 合适的方案                   | 重构后的关系                         |
| -------------------------------- | ---------------------------- | ------------------------------------ |
| A、B 需要按顺序协调业务          | 提取父模块编排               | Parent → A，Parent → B               |
| A、B 都需要一项相同能力          | 提取独立共享模块             | A → Common，B → Common               |
| B 只是缺少 A 已经持有的数据      | 从调用方传入数据，返回结果   | Parent 传递结果，下层不反向调用      |
| 两者共同维护一个不可分割的不变量 | 收拢到一个职责完整的模块     | 一个模块拥有该流程，内部使用 ZX 能力 |
| 算法确实需要迭代                 | 在受支持的计算层定义有界算法 | RX 模块图仍保持 DAG                  |
| 业务确实允许异步完成             | 单独设计状态推进与事件契约   | 明确终止条件，不能形成隐藏同步环     |

#### 方案一：父模块负责顺序和协调

原问题：订单模块调用库存，库存又回调订单提交，形成双向依赖。

将“订单准备”和“订单提交”分开，由 `checkout.rx` 协调：

```text
checkout.rx
orders/prepare.rx
orders/commit.rx
inventory/reserve.rx
```

`checkout.rx`：

```xml
<Module>
    <Type from="checkout_types" as="Checkout" />

    <Args in={Checkout.Input} out={void} />

    <Call module="orders/prepare" in={$in} />

    <Call
        module="inventory/reserve"
        in={$ctx.prepare.items}
    />

    <Call
        module="orders/commit"
        in={{ order: $ctx.prepare, reservation: $ctx.reserve }}
    />
</Module>
```

```mermaid
flowchart TD
    Parent[checkout.rx] --> Prepare[orders/prepare.rx]
    Parent --> Reserve[inventory/reserve.rx]
    Parent --> Commit[orders/commit.rx]
```

库存只接收必要输入并返回预留结果，不调用订单模块。订单提交只接收准备结果和预留结果，不重新调用库存。

示例中的模块需要在应用中实现。这个编排关系不会自动提供跨阶段事务或失败补偿；如果预留库存后提交订单失败，必须按照业务要求和目标环境支持的机制处理，不能默认已经自动回滚。

父模块也可以多次调用同一个独立子模块。`Parent → A`、`Parent → B`、`Parent → A` 的执行顺序不会产生 `A → B` 或 `B → A` 的依赖边。是否应复用同一个子模块，由其职责和输入输出决定。

#### 方案二：提取共享能力

如果用户模块和订单模块互相调用，只是都需要“购买资格计算”，把这项独立计算放入 `eligibility/check.rx`：

```mermaid
flowchart TD
    Users[users/check.rx] --> Eligibility[eligibility/check.rx]
    Orders[orders/prepare.rx] --> Eligibility
```

共享模块只依赖更底层能力，所需用户、订单事实通过输入传入。它不能再调用 `users/check.rx` 或 `orders/prepare.rx`，否则只是把两节点环扩大成三节点环。

不要把整个业务搬进一个没有明确职责的 `common` 模块。只有稳定、独立、确实复用的能力才值得提取。

#### 方案三：传递数据，取消反向查询

当库存为了获得订单明细而调用订单模块时，先检查调用方是否已经持有明细。已有数据应通过 `in` 传入，处理结果通过 `out` 返回父模块。

输入应是明确的数据或快照，不是“回调调用方”的函数、动态模块名或服务查找句柄。不要把相同的反向调用藏进输入对象。

通过已存在的数据切断依赖前，还要确认快照时效性和并发版本语义；不能为了无环而偷偷改变一致性要求。

#### 方案四：收拢不能合理分离的职责

如果 A、B 总是一起维护同一个不变量、必须共同完成才能有意义，而且无法给出独立输入输出，当前拆分可能本身有问题。

将这一个业务过程收拢到单一 RX 模块，以多个职责清晰的 ZX 调用表达内部计算。只有一项共同职责时才合并；不要把无关领域都放进一个大模块，也不要把模块循环偷偷转移成 ZX 函数之间的不受控递归。

#### 方案五：真正的迭代不使用模块互调模拟

收敛计算、树遍历和分页处理可能需要迭代，这和 RX 模块依赖成环是两个问题。

若计算层已经支持所需算法，应在那里实现，并明确有限输入、最大步数或严格递减的度量，以及超出边界的结果。不能仅声称“通常会结束”。

不要自行发明未支持的循环标签。跨越实际编排边界的循环使用已支持的 `<Loop on={...}>` 包裹单个 `<Call>`，纯算法迭代放在 ZX 的 `loop` 或 `walk` 中。如果所用版本无法表达需要的算法，说明这部分需求暂不能完成，或与使用方确认可行替代方案；不要通过模块互调或根据示例数据写死展开次数来冒充算法。

#### 方案六：异步业务需要显式的推进与终止

只有业务不要求在当前调用栈立即获得结果时，才考虑异步事件。事件契约至少需要明确事实、处理方、关联标识、幂等规则、允许的状态迁移及终止状态。

例如，“订单已创建 → 发起通知 → 通知完成”可以是单向事实传播；“A 收到 B 事件后再发 A 事件，B 又重新触发 A”仍可能无限运行。

处理重复投递不能再次触发已经完成的同一迁移。重试和运行预算是执行保护，不是证明没有反馈循环的替代品。

**能写出 Emit 声明，不代表目标环境已经具备完整的事件处理能力。** 使用前确认所用版本和应用环境是否提供订阅、调度与状态推进机制。缺少这些能力时，将异步方案标为尚不可运行，不要发明 `On`、`Subscribe` 等标签。

### 不要这样修复

- 不把反向调用移到另一个分支或包装模块中；调用关系没有改变，环就仍然存在。
- 不换路径拼写、复制一份同逻辑模块、使用符号链接或仅改名来隐藏环。
- 不把“回调父模块”的要求藏进输入数据、全局对象或服务查找操作。
- 不发明允许递归的属性或标签，不通过放宽次数限制把非法依赖变成合法。
- 不把 A 的同步调用换成“发事件并等待 B，再由 B 回调 A”，然后宣称没有循环。

### 重构后的检查

沿着实际业务文件重新检查调用关系，包含被调用模块继续调用的其他文件。确认原来的反向调用已删除，父模块和共享模块没有形成新的环，再按 [应用验证与交付](#应用验证与交付) 检查业务行为。

- [ ] 原来形成环的反向调用已经删除。
- [ ] 子模块没有回调父模块，共享模块没有依赖使用方。
- [ ] 输入输出、状态一致性和失败处理没有被悄悄改变。
- [ ] 已检查所有相关模块的调用关系，而不只是本次修改的两个文件。
- [ ] 尚不可运行的方案与已验证的应用代码有明确区分。

---

## 应用验证与交付

交付应用代码前，确认业务行为、文件依赖和失败处理是否符合要求。明确哪些检查实际执行过，不把能够阅读的示例描述成已经可运行的应用。

### 准备验证范围

- 本次修改的 `.rx`、`.zx` 文件及其业务职责。
- 所有直接和间接依赖的模块，包括嵌套分支中的调用。
- 输入输出约定、状态所有者以及目标环境支持的能力。
- 预期的正常结果、边界行为、失败处理和一致性要求。

### 检查文件与依赖

1. 从本次业务入口出发，确认每一个 `service` 都指向预期的实际文件。
2. 继续检查这些文件调用的其他模块，包括条件分支中的调用。
3. 检查应用的其他入口和 `Import` 声明，避免遗漏未走到的调用关系。
4. 确认没有任何模块沿调用链回到自身；出现环时按 [消除循环依赖](#消除循环依赖) 重构。
5. 用应用已有的检查与运行方式验证本次变更，保存实际结果。

不要为了得到成功结果而删掉业务必需的文件或忽略某些分支。一个文件可以正常读取，不代表整个业务流程能够正确完成。

如果当前环境没有可用的检查入口，说明已经完成的人工审查和仍未执行的工具验证。不要编造命令，也不要声称未运行的检查已经通过。

### 检查业务行为

使用应用现有的测试方式，按本次任务需要覆盖：

| 场景       | 需要确认的行为                               |
| ---------- | -------------------------------------------- |
| 正常输入   | 最终输出符合业务要求，模块间传递的数据完整   |
| 边界输入   | 空值、空集合、范围边界等得到明确处理         |
| 子模块失败 | 错误传播和后续步骤符合预期，不假定自动回滚   |
| 状态变化   | 并发版本、重复请求和一致性要求得到处理       |
| 重复调用   | 是否可安全重试，是否会重复产生副作用         |
| 异步流程   | 若目标环境支持，检查幂等、终止条件和重复消息 |

保持测试与业务需求相对应，不根据给定示例硬编码结果。测试文件的位置遵循应用项目约定。

### 说明无环保证的范围

从父模块到子模块检查调用关系，任何一条调用链都不应回到已经经过的模块。父模块先后多次调用同一个子模块是允许的；子模块再调用父模块则形成环。

无环依赖只保证静态模块调用链不会回到自身。它不能单独证明计算函数一定结束、事件不会反复触发，或业务结果必然正确。算法终止、事件收敛和业务不变量需要分别检查。

### 使用目标环境的工具

遵循应用已有的构建、检查、测试和运行文档，确认工具版本及命令含义。区分检查器验证了哪些文件、测试执行了哪些业务场景，以及哪些只是手工审查。

例如修改结算流程，应验证真实的结算入口、订单输入、库存不足时的处理和最终返回值。只展示一段 XML，或直接给出预期结果，都不能说明这条业务流程已经验证。

### 构建函数流程

`zxc check-rx` 支持显式普通模块文件集合，以及 `--entry` 的普通模块/Gateway 可达依赖装载与 `.state.zx`/`.listener.zx` 检查。Gateway 先沿所有嵌套 `Route.service` 找到普通模块；普通模块沿 `Import`、所有嵌套 `Call.module` 和 `<State from=...>` 装载。入口装载检查物理身份和项目根边界，普通模块子集最终仍调用完整集合校验；Gateway 仅进入 Gateway Schema 校验。它不扫描不可达文件。

`zxc build` 支持普通 RX 模块中 `Call.fn`、`Call.module`、`Return`、`Loop`、`Task`、`If`、`Switch`、`Dispatch`、`Transaction`、`Provider` 与 `Emit` 的项目推导与应用构建：

```sh
zxc build workflow.rx --out build/workflow

./build/workflow '{"value": 41}'
```

按实际推导出的输入类型提供 JSON；没有输入的模块直接运行可执行文件。需要持续构建时使用 `--watch`，需要指定包配置时使用 `--project pkg.yaml`。类型与所有权错误必须修复后再交付，函数返回的新建集合和借用输入不能混为一谈。

同一个 `service` 文件在所有调用处共享一套输入输出类型。仅透传输入的子模块可以由调用者确定类型；不相容的调用需要调整业务契约，不能靠调用顺序消除冲突。`Import` 声明依赖，不表示执行。

普通 `Task` 是顺序分组，内部绑定局部可见；可选 `out` 表达式在子步骤结束后求值并通过 `$ctx.task.<name>` 公开聚合值。条件分支绑定仍仅本地可见；`If` 和 `Switch` 只执行选中分支，`Return` 结束所在模块或并行 `Task` 执行边界。非 `void` 输出必须覆盖全部返回路径。

`Parallel` 执行直接、独立的 `Call` 或 `Task`。直属 `Task` 内顺序执行，通过可选 `out` 表达式或内部 `Return` 返回该分支，二者不能并用；通过 `$ctx.task.<name>` 与直接 `Call` 的结果一起在汇合后公开。无 `out` 且无 `Return` 的 `Task` 为 `void`，不产生结果值；非 `void` 分支必须覆盖全部返回路径。输入不能依赖兄弟结果，全部分支结束后才公开直接 `Call` 的命名结果；`void` 调用仍会执行并传播错误。编译器按 `State` effect 行放行只读与互不相交 `State` slice 的并发写，拦截同一 slice 的并发读写冲突；外部能力与输入中已捕获的不可变快照边界不变。事件执行（`<Emit>` 与监听器 DAG 调度）在编译器构建路径接通；证明与 FPGA 已接受独立纯计算 `Parallel` 的受支持数值类型，全部分支都必须满足契约，`void` 分支也不能跳过（证明不覆盖操作系统线程资源与调度，FPGA 生成纯函数电路，不保证分支与硬件单元一一对应）。`check-rx` 的结构和依赖检查成功不能替代实际构建与运行验证。不要为交付而将未支持的节点悄悄删除。

### 构建 HTTP 接口

```xml
<Gateway name="api" listen="127.0.0.1:8080">
  <Group prefix="/api">
    <Route method="POST" path="/orders" service="orders" />
  </Group>
</Gateway>
```

```sh
zxc build main.gateway.rx --out build/server

./build/server
```

当前版本支持 HTTP Gateway 应用。服务按自己的 `Input` 类型接收 JSON 正文，`Output` 转为 JSON 响应；`void` 输入要求空正文，`void` 输出为 `null`。`Group.prefix` 只影响 URL，`service` 始终相对 Gateway 文件解析。重复方法与路径在构建时拒绝；省略 `method` 表示任意方法，`GET` 不隐含 `HEAD`。路径必须是完整字面路径，不接受参数和通配符，query 不参与匹配。

默认监听 `127.0.0.1:8080`，`listen` 使用数字 IP 与端口；`max_header_bytes` 默认 8192，`max_body_bytes` 默认 1048576。路由共享同一应用 `State`；支持并发请求、Keep-Alive、请求超时与 `useRequest` / `useSignal` / `useDeadline`，配合按 slice 增量内存回收。TLS 服务端、其他协议、Gateway 库发布及 `--result discard` 不属于当前接口。交付时应真实请求每类业务输入，并检查错误响应与跨请求共享状态。

### State 共享状态

`State` 用来承担显式应用级共享状态的职责，定义在 `*.state.zx`（`createState`）中，并在模块内通过 `<State from="..." as="..." />` 声明可访问边界，配套 `useState` / `setState` / `useSelector` / `useDispatch` 与 direct Effect Modules（由编译器静态推断读写集合与 effect 行）。同一应用实例中的模块和请求共享同一状态，启动时初始化一次，应用结束后释放；重启使用初值。单个请求结束不应清空 `State`，`Module` 引用和别名也不创建副本。

读写集合由编译器静态推断。成功的更新经三纪元无锁快照机制发布到共享内存并按 slice 增量回收，后续调用读取新值；旧快照在仍被使用时保持有效。需要多项更新同时生效时使用 `<Transaction>` 原子提交（支持回滚与 `<Emit>` 监听器 DAG 调度），普通调用后续失败不回滚此前已提交的更新。

`State` 不自动写文件、恢复快照或要求状态目录（无 `--state-dir` 或磁盘保存）。跨重启保存是独立的应用需求，不由 `State` 隐式承担。

### 交付说明

简单改动用几句话交代即可；涉及模块重构时，可使用下面的 Markdown 模板：

```markdown
## 变更说明

- 新增或修改的业务文件及其职责。
- 模块如何协作；若修复了环，说明删除了哪条反向依赖。

## 验证结果

- 实际执行的命令与结果。
- 检查覆盖的应用文件和业务场景。
- 未执行的检查及原因。

## 待完成事项

- 尚未完成的业务要求。
- 目标环境缺少的能力或待确认的一致性与失败处理约定。
```

### 交付前检查

- [ ] 所有引用都对应实际业务模块，完整依赖图无环。
- [ ] 没有通过改名、复制模块、回调或事件隐藏反向调用。
- [ ] 输入输出和业务失败路径已有明确约定。
- [ ] 没有把单个样例或工具自身的测试通过，当作整个应用已验证。
- [ ] 未执行的检查、不可运行的方案和未完成需求已如实说明。

---

## 二、编译器内部实现与回归约定

本节用于修改 zray 编译器自身。旧设计文档可能保留历史语法，以用户最新要求及当前实现为准；legacy 中的 MVP 不代表正式版本已经实现的全部能力。

### 修改前阅读

- [RX 模块文档](../packages/compiler/src/rx/README.md)：当前语法、公开接口和边界。
- [标签与属性](../packages/compiler/src/rx/schema)和[文件根标签](../packages/compiler/src/rx/schema/file/root.zx)。
- [模块注册](../packages/compiler/src/rx/modules.zig)与[依赖图](../packages/compiler/src/rx/dependency_graph)：路径身份和无环约束。

### 文件职责

- 标签与属性规则按职责放在 `packages/compiler/src/rx/schema/`，由 `schema.zig` 对接，重构时保留现有公共契约。
- 按任务授权新增的测试全部在对应子包 `tests/`，与 `src/` 同级；生产实现不写内嵌 `test`。
- 遵循职责建立目录层级，不把全部实现堆在一个目录，也不为短 helper 机械拆文件。

### 内部校验接口

RX 保留带位置的 XML AST 校验入口，并通过 `parseXml` 与 `parseModules` 支持真实文本。文本入口持有源码副本，集合结果统一管理解析与校验结果生命周期。

- `rx.validate` 根据文件名检查单文件语法。
- `rx.validateModules` 检查完整普通模块集合，包括路径规范化、重复注册、引用存在性与循环依赖。
- Gateway、State 特殊文件：CLI 的 Gateway 入口按 `Route.service` 装载普通模块并校验模块图，模块 `<State from=... />` 按 `*.state.zx`（`createState`）与 `<Listener>`（`createListener`）解析状态切片、选择器、动作及效应边界；`useState`/`setState`/`useSelector`/`useDispatch` 与 direct Effect Module 的读写集合由编译器推断并经 `<Provider>` 单态化，支持三纪元无锁快照读、按 slice 独立增量疏散压缩与 `<Parallel>` / `<Transaction>` 静态冲突与原子提交；定义检查本身不创建持久化状态。

接口接入示意：

```zig
const sources = [_]rx.ModuleSource{
    .{ .path = "checkout.rx", .node = checkout_ast },
    .{ .path = "orders.rx", .node = orders_ast },
};

var result = try rx.validateModules(allocator, &sources);

defer result.deinit();
```

AST 必须对应实际输入文件，不能用手写的替代结构宣称完成端到端解析验证。诊断中的 `source_index` 对应输入文件，`issue.location` 与 `attribute` 指向错误位置。结果拥有 arena，借用字符串仍需遵守输入生命周期。

单文件通过不能代替完整项目检查。只有集合入口返回 `data`，才表示传入集合通过了该入口覆盖的检查；执行使用 `rx_analysis.project.infer` 返回的 `Program` 或 `zxc build`；集合结构校验本身不是执行门禁。

### 构建与回归

在仓库根目录或 `packages/compiler` 内运行：

```sh
zig build
zig build test
```

这些命令执行库回归，不会自动发现和验证业务项目新增的 `.rx` 文件。

修改相关行为时，关注路径归一化、目标缺失、自环、多层环、嵌套分支、合法共享依赖、错误位置和分配失败。已有依赖图测试在 `packages/compiler/tests/rx/dependency_graph_test.zig`，通过枚举三节点有向图的 512 种情况，将生产 DFS 与独立拓扑算法对照。有限穷举不是一般规模的机器证明，也不能证明业务结果正确。

无关的文档改动无需重复运行全套业务回归。报告实际检查过的范围，不把计划执行的检查写成已通过。

### 内部语义与实现边界

- **State 内存生命周期边界**以 [State 与 Hooks 重设计方案](../docs/zx_state_hooks_plan.md) 为准（历史 Store 文档已归档至 [Store 设计](../docs/archive/Store设计.md)）：不自动落盘或重启恢复，不把应用级共享状态改成每次调用的局部副本，不保存已释放请求内存的引用。
- **包与本地模块分类**：普通模块图按 `ModuleSource.packages` 中当前源码所属包的声明区分包引用与本地 RX；CLI 装载、编译库收集和项目推导必须使用同一 `module_reference` 分类。不能按文件存在与否切换解析方式，也不能跳过未声明的本地目标或环检查。`Route.service` 保留普通 RX 路径语义，不继承 `Call.module` 的包分类。
- **分支与循环实现契约**：`If.on` 必须是花括号布尔表达式；直属步骤为真分支，`Else` 可选、最多一次且位于末尾，不能独立出现，不增加 `Then`。布尔二分优先 `If`，多值及标签联合匹配使用 `Switch`（`<Switch on={subject}>` + `<Case value={Union.Variant}>` 进行穷尽分支校验，并在匹配分支内支持 `<subject>.<Variant>` 流敏感载荷收窄；`Union.Variant(value)` 进入 RX 值白名单）；两者共用静态 selection、作用域、收窄及所有权处理。`Loop.on` 使用花括号布尔表达式，在每轮调用前以当前状态作为 `$in` 求值；`Loop` 包裹一个静态 `Call`，要求相同的非 `void` 输入输出类型，沿用 `Call` 的结果名称和同层默认输入，复用 Iteration IR，依赖图继续扫描内层 `Call`，禁止在 `Call` 上声明 `while`。
- **静态字段选择图推导**：在 RX 图推导中等待来源字段集合确定；选择结果不能被消费者补字段，也不能提前 resolve 来源来冻结输入。完整来源可由 `Args`、函数接口或对象构造确定；最终仍开放时给出类型诊断。键不进入运行时 IR，纯数据引用直接投影，其他 receiver 绑定一次；空选择也须保留原求值与错误，非 `void` 值保持合法 Scope 绑定。
