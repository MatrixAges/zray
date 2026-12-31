# RX 配置驱动设计文档

> 统一模块与 lib（2026-10-05）：RX 是模块内部的编排层，ZX 是逻辑层，类似同一组件的模板与逻辑。lib 以模块公共接口及实现闭包为单位，不按 RX/ZX 分类，也不以扩展源码入口作为统一方案。完整边界、实现差距及验收见 [统一库设计](2026-10-05/统一库设计.md)。

> 模块语法更新（2026-09-22，路径前缀与作用域包扩展）：普通 RX 现以完整文件路径作为唯一模块标识，取消 `Module.name`、`Pipeline`、`out="ctx.x"` 和引号式 `in="{...}"`。流程直接放在 `<Module>` 下，支持 `<Prefix as="<name>" from="<base>" />` 声明文件级路径前缀，并使用 `<Type>`、`<Args>`、`<Call module="users" in={...} />` 或 `<Call fn="query_user" in={...} />` 编排（跨目录与跨包路径统一支持 `./`、`../`、`..N/`、`^<dir>/`、`@/`、`@<name>/`、`~scope/pkg/...` 与 `<pkg>/...`）。模块组合与直接调用必须无环。下文保留早期设计背景，当前已实现语法及准确边界以 [RX 包文档](../packages/compiler/src/rx/README.md) 为准。

> 目标：用一组有限、稳定、可静态验证的能力，让 AI 通过组合配置、实现领域函数和扩展数据内容，完成开放式需求，而不是不断发明新标签或绕过运行时边界。

## 1. 核心定位

RX 是配置驱动的应用描述语言。

它不负责承载任意业务代码，而是负责描述：

- 模块和 Pipeline；
- 程序级总体配置；
- Gateway 对外接口；
- Pipeline 中的数据流与控制流；
- `.zx` 函数的调用关系；
- 运行时持续对象的结构；
- 运行时允许执行的显式能力。

整个系统分为六层：

| 层                   | 职责                                                  | 是否持有状态                     |
| -------------------- | ----------------------------------------------------- | -------------------------------- |
| `app.rx`             | 定义程序总体配置，具体字段待定                        | 否                               |
| 特殊 `*.gateway.rx`  | 定义 API、RPC、Socket 等对外接口及其 Service 映射     | 否                               |
| 普通 `*.rx`          | Pipeline 编排、分支、并行、事件                       | 否                               |
| 特殊 `*.state.zx`    | 定义应用共享 State 切片、动作与选择器                 | 定义状态，实际状态由运行时持有   |
| 特殊 `*.listener.zx` | 定义 commit 后触发的事件监听器                        | 否（按订阅读写指定 State）       |
| `*.zx`               | 单次计算、数据转换、hooks/State 与 Effect Module 调用 | 否（通过 State/useRef 保持状态） |
| Runtime              | 调度、执行 Effect Module、原子发布 State 内存值       | 是                               |

最重要的边界是：

1. 普通函数无内部隐藏全局变量；每次调用结束后，其局部数据全部销毁。
2. 唯一允许跨调用常驻内存的应用状态是 State（`*.state.zx` / 位置局部 `useState` / `useReducer` / `useMemo`）与 `ref`/`useRef` 资源句柄。
3. State 由 `*.state.zx`（`createState`）定义，由生成的应用代码在应用生命周期内持有；更新只发布内存值，不自动落盘或重启恢复（历史 Store 设计已归档至 [Store 设计](archive/Store设计.md)，现行体系见 [State 与 Hooks 重设计方案](zx_state_hooks_plan.md)）。
4. State 不是业务数据模型、数据库 schema、实体、DTO 或表映射。
5. 所有 API、RPC、Socket、WebSocket 等对外接口统一由 `*.gateway.rx` 定义并自动合并。
6. `app.rx` 是程序唯一的总体配置入口。
7. 数据库能力在 `.zx` 中使用，不为数据库操作增加 `.rx` 标签。
8. 所有外部副作用都必须是编译器与 Runtime 可静态识别、推导 effect 行、可 `<Provider>` 替换、可限制与观测的显式能力（`export declare capability` Effect Module 或 `use*` hooks）。

因此，“函数无隐藏副作用”的准确含义是：函数不能自行持有隐式可变全局状态或暗中修改外部内存；所有 State 读写与环境能力均须导入并受 RX 模块 `<State from as>`、`<Provider>` 及编译器自动推导的 effect 行静态约束，真正的状态原子提交与 I/O 由生成的宿主驱动完成。

---

## 2. 配置驱动与有限能力

RX 的能力集合应当小而稳定。系统的扩展性不来自增加更多语法，而来自三个维度：

- **组合扩展**：用有限语法构造更多 Pipeline、Gateway 接口和并行拓扑；
- **内容扩展**：由 `.zx` 实现新的领域计算，并保持统一的输入输出约束；
- **运行时状态扩展**：通过多个 `*.state.zx`（`createState`）横向增加常驻内存的 State slice，而不改变运行时语义。

AI 可以在这些边界内生成大量业务内容，但不能自行创造新的权限、生命周期或副作用类型。

这使编译器和 Runtime 可以稳定地检查：

- 标签、属性和嵌套是否合法；
- 数据引用是否存在；
- Pipeline 的每条路径是否有有效输出；
- Gateway 自动合并后的监听与路由是否冲突；
- `.zx` 输入输出类型是否匹配；
- State 切片读写集合与 `<Parallel>` / `<Transaction>` 冲突；
- effect 行是否属于项目或 `<Provider>` 允许的能力；
- 数据库和 State 原子提交是否可追踪。

原则上，新增业务需求应优先通过“已有 RX 编排标签（含 `<State>`/`<Dispatch>`/`<Transaction>`/`<Provider>`）的组合 + 新的 `*.gateway.rx` + 新的 `.zx` 内容 + 新的 `*.state.zx`”完成。只有出现无法由现有语义表达的新执行模型时，才考虑扩展语言本身。

---

## 3. 普通 RX 的最小标签集

### 3.1 绝对核心标签

| 标签       | 作用                                                          | 必要性 |
| ---------- | ------------------------------------------------------------- | ------ |
| `<Module>` | 文件级边界（以文件路径为唯一标识，无 `name` 属性）            | 必需   |
| `<Prefix>` | 模块顶部编译期路径前缀声明（`as="<name>"` / `from="<base>"`） | 可选   |
| `<Type>`   | 声明 ZX 公开类型来源（`from` / `as`）                         | 可选   |
| `<Args>`   | 声明模块输入/输出契约（`in={...}` / `out={...}`）             | 推荐   |
| `<Call>`   | 调用 `.zx` 函数（`fn`）或子模块（`module`）                   | 必需   |

最小合法 Module：

```xml
<Module>
    <Type from="./get_user_types" as="User" />

    <Args in={User.Input} out={User.Output} />

    <Call fn="query_user" in={{ id: $in.id }} />
</Module>
```

这里没有显式返回节点。`$ctx.query_user` 是该执行路径最后一个产生值的节点，因此自动成为 Module 输出。

**模块顶部 `<Prefix>` 与统一路径形式**：

- `<Prefix as="<name>" from="<base>" />` 只能写在 `<Module>` 顶部（位于 `<Type>`、`<State>`、`<Args>` 与所有执行节点之前），将 `@<name>/<subpath>` 静态展开为 `<base>/<subpath>`（不产生运行时对象）；`<base>` 支持 `./`、`../`、`..N/`、`^<dir>/`、`@/`、包级 `prefixes`（`@<pkg_prefix>/...`）、`~scope/pkg/...` 与 `<pkg>/...`，禁止指向 `std:`/`zig:`/`c:` 或链式引用当前文件内另一个 `<Prefix>`，且禁止遮蔽 `pkg.yaml` `prefixes`（`prefix-shadow-conflict`）或声明后零引用（`unused-prefix`）。
- 统一路径形式（`./`、`../`、`..N/`、`^<dir>/`、`@/`、`@<name>/`、`~scope/pkg/...`、`<pkg>/...`）在 `Type.from`、`State.from`、`Import.from`、`Call.fn`（含 `mod.fn` 点号具名导出写法）、`Call.module` 与 `Module.fn` 中全位置通用。

```rx
<Module>
    <Prefix as="ops" from="@/domain/math/ops" />

    <Args in={u64} out={u64} />

    <Call fn="@ops/double" in={$in} />

    <Return value={$ctx.double} />
</Module>
```

### 3.2 按场景启用的标签

| 标签            | 作用                                                  | 使用条件                                                   |
| --------------- | ----------------------------------------------------- | ---------------------------------------------------------- |
| `<Return>`      | 显式选择返回值或提前终止                              | 自动返回无法准确表达意图时                                 |
| `<Task>`        | 给一组步骤命名，形成局部边界                          | 一个 Module 内存在多个可理解阶段时                         |
| `<Parallel>`    | 并发执行互不依赖的步骤                                | 确实存在可并行节点时                                       |
| `<If>`          | 按布尔表达式条件分支                                  | 需要二路/多路条件分流时                                    |
| `<Else>`        | `<If>` 的兜底分支                                     | 只能出现在 `<If>` 末尾                                     |
| `<Loop>`        | 按条件循环调用单一步骤                                | 需要显式状态迭代编排时                                     |
| `<Switch>`      | 按值选择分支                                          | 需要枚举/联合/标量条件分流时                               |
| `<Case>`        | 定义一个匹配分支                                      | 只能出现在 `<Switch>` 内                                   |
| `<Default>`     | 定义兜底分支                                          | 只能出现在 `<Switch>` 内                                   |
| `<State>`       | 声明模块可访问的共享状态边界                          | 需要读写 `*.state.zx` 时                                   |
| `<Provider>`    | 容器包裹或自闭合替换 State、Context、`ref` 或能力实现 | 需要隔离状态根、注入上下文、绑定作用域资源或叠加包装能力时 |
| `<Dispatch>`    | 向 State 分发动作更新共享状态                         | 在 RX 层直接派发 reducer 动作时                            |
| `<Transaction>` | 将多项 State 更新作为原子提交                         | 多步需要共享回滚/提交边界时                                |
| `<Emit>`        | 发出业务事件                                          | 外部订阅者需要接收事件时                                   |

### 3.3 Module 级 State 能力声明（`<State>` / `<Provider>` / `<Dispatch>` / `<Transaction>`）

需要访问共享 State 的 Module，在根节点内统一声明所需 `*.state.zx`（旧 `<Store>` 与 `.store.rx` 已彻底移除）：

```xml
<Module>
    <State from="./scheduler.state" as="scheduler" />

    <Call fn="next_batch" in={{ batch_size: $in.batch_size }} />

    <Return value={$ctx.next_batch} />
</Module>
```

这里的 `<State>` 是 Module 级能力边界声明，不是执行节点：

- `from` 相对当前 Module 引用 `.state.zx` 定义文件（省略后缀时补 `.state.zx`），导出默认/具名 `createState` slice 与 `createAction`/`createSelector`；
- 引入后的命名空间默认由 State 定义名决定，可用 `as` 显式重命名；
- 在 RX 表达式中可通过 `$state.<alias>.<field>`（单 slice）或 `$state.<alias>.<slice>.<field>`（多导出 slice）只读读取当前值；`$state.<alias>` 与 `$ctx.*` 中的 `Map`/`Set` 字段可直接访问零拷贝 `.size`、`.values`、`.keys`（仅 `Map`）、`.is_empty` 与 `.is_not_empty` 视图；
- 被调用的 `.zx` 通过 `useState`/`setState`/`useSelector`/`useDispatch` 访问状态，编译器自动推断函数级读写集合，若访问了当前 `<Module>` 未声明 `<State>` 授予的 slice，编译期直接拒绝；
- `<Provider state={...} context={...} ref={...} capability={...} with={...} value={...} args={...}> ... </Provider>` 用于切换多根 State（`configureState`）、覆盖 Context、绑定作用域 `ref` 资源或对 Effect Module 做静态单态化替换与洋葱包装（4 种模式均支持自闭合 `<Provider ... />`）；`<Dispatch action=... payload=... />` 用于在 RX 层直接派发状态动作；`<Transaction>` 用于包裹多个步骤实现单事务原子提交与失败回滚。

#### 容器式 `<Provider>`、洋葱叠加、`Context` 注入与作用域 `ref`

1. **容器包裹、自闭合顺序语义与透明数据流**：`<Provider>` 支持包裹任意子流程 `<Provider ...> ... </Provider>`，支持多层嵌套，离开 `</Provider>` 立即自动恢复外层绑定（作用域 `ref` 按 LIFO 释放）；作用域对 `$ctx.*` 完全透明（块内绑定在 `</Provider>` 之后仍可引用）。全部 4 种模式（`capability`、`context`、`state`、`ref`）也支持自闭合 `<Provider ... />`，按源码顺序仅作用于外围块中的**后续节点**（**不会**提升到更早的 `<Call>` 之前），并在外围块退出时及 `<If>` 真分支内紧邻 `<Else>` 之前按 LIFO 顺序清理。
2. **`capability="cap.method"` 单方法直绑**：`capability="cap"` 替换整组能力（漏实现可达方法仍报错以保护测试沙箱）；`capability="cap.method"` 仅单方法直绑，`with` 可指向默认导出单函数的 `.zx` 或含同名导出的模块，其余方法自动透传外层。
3. **统一 `with` 洋葱叠加与截断覆盖**：内层总是覆盖外层；若内层 `with` 实现内部调用了同能力，因实现自身处于外层 `<Provider>` 作用域中而自动串接到外层形成洋葱叠加；若未调用同能力（如静默替身或 `std:test/log`），外层自然不可达即截断覆盖。子 `.rx` 模块编译封口时只要保留对原能力的调用，父模块外层 `<Provider>` 仍可跨模块继续叠加。
4. **`args={{ ... }}` 绑定到 ZX `Context`**：`args` 仅与 `capability` + `with`（或参数化 `ref`）共用；对于 `capability`，静态常量 `args` 在克隆期直接作为结构化常量 IR 内联，动态 `$in`/`$ctx`/`$state` 表达式通过只读槽位沿纯 ZX 辅助函数链自动冒泡，注入到接收方 `.zx` 导出的对象类型 `export type Context = { ... }` 第二只读参数（禁止 `mut`、禁用于生成器/`extern "c"` 及普通 `<Call>`）。
5. **`<Provider ref="...">` 作用域资源与静态校验**：
    - 属性互斥：`ref` 只能搭配可选的 `value` 或 `args`，严禁与 `capability`/`context`/`state` 混用。
    - 所有权移交：`<Provider ref="./db.state.currentTx" value={$ctx.begin_tx}>` 接管 `$ctx.begin_tx` 所有权，Provider 或外围块结束后不可再复用；未返回的 `owned ref` `$ctx.*` 步骤也在块退出及早退路径按 LIFO 自动释放。
    - 生命周期与并发校验：对纯作用域或参数化 `createRef` 调用 `useRef` 时若无外围 `<Provider ref="...">`，编译期直接报错；在 `<Provider ref="...">` 内注册的 `useEffect` 不得捕获该短生命周期作用域 `ref`（防悬垂）；`<Parallel>` 外层 `<Provider ref="...">` 被多分支共享时要求 `sync: true`（分支内部各自声明允许 `sync: false`）。

作用域 `ref` 包裹与自闭合示例（片段）：

```rx
<Module>
    <Args in={{ use_tx: bool }} out={void} />

    <If on={$in.use_tx}>
        <Call fn="./begin_tx" />

        <Provider ref="./db.state.currentTx" value={$ctx.begin_tx} />

        <Call fn="./run_queries" />
    <Else>
        <Call fn="./run_readonly" />
    </Else>
    </If>
</Module>
```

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

编译器为这些引用生成有类型的静态访问位置与三纪元无锁快照读（按 slice 独立增量回收）。同一根下的相同 State slice 共用一份内存状态，不创建动态权限表，也不解析字符串路径。

```xml
<Module>
    <State from="./scheduler.state" as="scheduler" />
    <State from="./backup.state" as="backup_state" />
</Module>
```

### 3.4 对外入口不属于普通 RX

普通 RX 不声明端口、协议、路由或 Socket 事件，也不包含入口根标签。所有对外接口统一放入特殊定义文件 `*.gateway.rx`，由 Gateway 专用语法映射到 Service。

---

## 4. Return 是可选标签

### 4.1 默认返回规则

当一条正常完成的执行路径没有 `<Return>` 时，编译器自动返回该路径最后一个产生值的节点。

产生值的节点包括：

- 产生值的 `<Call>`（输出自动绑定为 `$ctx.<名称>`，不再使用 `out` 属性）；
- 有有效结果的 `<Task>`；
- 已完成聚合的 `<Parallel>`；
- 各分支输出类型一致的 `<If>` / `<Switch>`。

`<Emit>` 只产生事件，不替换隐式返回候选值。

如果 Pipeline 声明了非空 `out`，但某条路径没有产生值，则编译失败。编译器不能用 `null`、空对象或其他猜测补齐结果。

只返回固定值的模块可以直接写：

```rx
<Module>
    <Return value={true} />
</Module>
```

反例：`$ctx` 只能引用已经产生的结果。

```rx
<Module>
    <Return value={$ctx.missing} />
</Module>
```

### 4.2 必须显式使用 Return 的场景

以下情况应使用 `<Return>`：

1. 返回的不是最后一个计算结果；
2. 需要提前结束当前 Task 或 Pipeline；
3. 需要把多个并行结果显式组装为一个输出；
4. 需要返回输入透传值、常量或错误对象；
5. 多个候选值会导致返回含义不明确。

```xml
<Switch on={$in.event}>
  <Case value={Model.Event.Banned}>
    <Return value={Model.Decision.Reject({ reason: $in.event.Banned.reason })} />
  </Case>
  <Default>
    <Call fn="build_profile" in={$in.user} />
  </Default>
</Switch>
```

`<Switch>` 支持标量、枚举、错误集与标签联合分派（要求分支穷尽或提供 `<Default>`）：在 `<Case value={Union.Variant}>` 分支体内可通过 `<主体>.<变体名>` 流敏感访问当前变体载荷；RX 值表达式同时允许 `Union.Variant(value)` 构造标签联合变体值。
`Banned` 分支显式提前返回并构造联合结果；默认分支自动返回 `$ctx.build_profile`。

---

## 5. 数据引用规则

普通 RX 只使用少量固定引用域：

| 引用       | 含义                                                                                |
| ---------- | ----------------------------------------------------------------------------------- |
| `$in`      | 当前 Module、Task 或 Loop 的输入                                                    |
| `$ctx.*`   | 当前执行上下文中已经产生的数据                                                      |
| `$state.*` | 当前 Module 已声明 `<State>` 的只读快照；只能在值表达式/参数中读取（禁止 `setter`） |
| `$item`    | 并行映射或集合处理中的当前元素                                                      |
| `$error`   | 当前错误处理边界捕获到的错误                                                        |

State 只在 Module 根节点经 `<State from="..." as="..." />` 声明，不在 `<Call>` 上写旧式 `setter`。编译器自动从 `.zx` 的 `useState` / `setState` / `useDispatch` / `useSelector` 调用推断读写集合：

```xml
<Module>
    <State from="./scheduler.state" as="scheduler" />

    <Call
        fn="advance_dispatch_cursor"
        in={{ batch_size: $in.batch_size }}
    />

    <Return value={$ctx.advance_dispatch_cursor} />
</Module>
```

State 访问遵循统一规则：

- **RX 只读视图**：在 `<Call in={...}>` 等表达式中通过 `$state.<alias>...` 读取不可变快照；
- **ZX 读写授权**：在 `.zx` 中通过 `useState(slice)` / `setState` / `useSelector` / `useDispatch` 读写状态，编译器结合调用图与 Module `<State>` 校验权限（旧 `<Call setter={...}>`、`$store` 与 `{ $store }` 已移除）。

编译期与调用期的职责是：

1. 编译期把 State 读写集合与 effect 行静态推断并解析为具体访问槽位；
2. 无锁读取当前 epoch 快照，Call 内 `setState`/`useDispatch` 更新形成待提交切片；
3. `<Parallel>` 按编译期 State effect 行允许只读或互不相交 slice 并发写，拦截同 slice 并发读写冲突；
4. `<Transaction>` 与单次顶层 Call 成功返回时原子提交，失败时自动丢弃未提交更新；
5. 提交后按序调度匹配的 `useEffect` 与 `<Emit>` / `*.listener.zx` 监听 DAG。

---

## 6. `app.rx`：程序总体配置

`app.rx` 是项目唯一的程序级总体配置入口。目前只确定它的文件职责，不定义任何元素、字段、属性或默认值。

在 App schema 正式确定前，本文不假设以下内容：

- 程序身份或版本字段；
- 源码目录和文件发现字段；
- Runtime 参数；
- capability 或权限结构；
- 环境、构建、部署和插件配置；
- 与 `app.gateway.rx`、`*.state.zx` 的显式引用方式。

已确定的边界只有：`app.rx` 不承载 Pipeline、Gateway Route、State 运行值或业务逻辑，Runtime 也不得把运行数据写回 `app.rx`。其余语法等待后续设计决定。

---

## 7. `*.gateway.rx`：统一对外接口定义

### 7.1 文件定位

`*.gateway.rx` 是 RX 家族中的特殊 XML 定义文件，专门描述进程如何对外提供或接收接口；对外接口统一使用 Gateway 这一概念。

它负责：

- 声明监听地址和协议；
- 定义 HTTP API、RPC、WebSocket、TCP Socket、MQTT 等接口；
- 把请求、消息或连接事件映射到 Service；
- 通过多个文件的自动合并组织大规模接口。

它不负责：

- 编写业务逻辑；
- 直接调用 `.zx`；
- 读取或提交 State；
- 编写 SQL 或数据库事务；
- 保存 Socket 连接等进程资源。

Gateway 只能把外部输入映射为目标模块的输入，再把模块输出编码为协议响应。`service` 属性指向对应普通 RX 模块的文件路径标识（如 `order/create_order`），不再使用旧式 `<Module>.<Pipeline>` 命名。

### 7.2 文件与自动合并约定

- 默认基础文件名为 `app.gateway.rx`，所在目录的发现规则等待 `app.rx` schema 确定；
- 其他文件名必须匹配 `*.gateway.rx`，例如 `users.gateway.rx`、`orders.gateway.rx`；
- 每个文件定义一个 Gateway fragment；
- `zxc` 自动发现并合并所有 fragment，不需要显式挂载或中央路由表；
- 具有相同 `name` 的 `<Gateway>` 合并为同一个逻辑 Gateway；
- `protocol`、`listen` 等单值属性可以只声明一次；多文件重复声明时必须完全一致；
- 一个逻辑 Gateway 对应一个协议监听接口；
- Gateway 名、监听地址和合并后的最终 Route 在编译期必须无冲突。

推荐目录：

```text
src/
  app.gateway.rx
  app.state.zx
  gateways/
    order_socket.gateway.rx
  users/
    users.gateway.rx
  orders/
    orders.gateway.rx
```

### 7.3 HTTP API 示例

默认基础定义 `app.gateway.rx`：

```xml
<Gateway
  name="public_api"
  protocol="http"
  listen="0.0.0.0:8080"
>
  <Group prefix="/api/v1">
    <Route
      method="POST"
      path="/orders"
      service="orders/create_order"
    />
  </Group>
</Gateway>
```

用户领域 fragment `src/users/users.gateway.rx`：

```xml
<Gateway name="public_api">
  <Group prefix="/api/v1/users">
    <Route method="POST" path="/login" service="users/login" />
    <Route method="GET" path="/:id" service="users/get_user" />
  </Group>
</Gateway>
```

`zxc` 按 Gateway `name="public_api"` 自动合并这两个文件。编译后的最终路径包括 `/api/v1/orders`、`/api/v1/users/login` 和 `/api/v1/users/:id`。

### 7.4 Socket 与流式接口示例

`src/gateways/order_socket.gateway.rx`：

```xml
<Gateway
  name="order_socket"
  protocol="websocket"
  listen="0.0.0.0:8081"
>
  <Route path="/orders/connect" service="realtime/connect" />
  <Route path="/orders/message" service="realtime/handle_message" />
  <Route path="/orders/close" service="realtime/disconnect" />
</Gateway>
```

Gateway 的所有请求、连接和消息入口都统一使用 `<Route>`，并通过 `path` 表达协议内的逻辑路径：

- `/orders/connect`：连接元数据和认证信息；
- `/orders/message`：连接标识、消息元数据和 payload；
- `/orders/close`：连接标识和关闭原因。

`path` 是统一寻址字段，由协议 adapter 解释。HTTP 中它是 URL path；WebSocket/TCP 中它是生命周期或消息分发路径；gRPC 中它可以规范化为 `/package.Service/Method`；MQTT 中它是 topic path。

连接、监听器、缓冲区和文件描述符都是 Runtime 拥有的临时资源，不是 State slice，也不会在停机后恢复。需要在应用运行期间跨请求共享的普通值可以进入 State（`*.state.zx`）；跨重启保存由独立外部能力负责。

### 7.5 最小 Gateway 语法

| 概念        | 作用                                     |
| ----------- | ---------------------------------------- |
| `<Gateway>` | 声明一个可自动合并的接口 fragment        |
| `<Route>`   | 用统一 `path` 把外部接口映射到 `service` |
| `<Group>`   | 为一组接口增加公共路径或协议前缀         |

协议由有限的 Runtime adapter 集合提供，例如 `http`、`grpc`、`websocket`、`tcp`、`mqtt`。AI 可以生成任意数量的接口配置，但不能通过填写一个未知协议名获得新的网络能力。

所有协议都使用 `path + service` 作为基础映射。HTTP 可以额外使用 `method`；其他协议的额外约束由对应 adapter 固定定义。未知属性和不完整 Route 在编译期报错。

### 7.6 编译约束

编译器必须完成以下检查：

1. 每个 `<Route>` 的 `service` 指向一个存在的普通 RX 模块文件路径；
2. 协议解码结果与目标 Service 的 `in` 类型兼容；
3. Service 的 `out` 可被协议 adapter 编码；
4. 同名 Gateway fragment 的 `protocol`、`listen` 等单值属性一致；
5. 自动合并和 Group 展开后的最终 `path` 不冲突；
6. 同一 HTTP `path` 可以通过不同 `method` 区分，其他协议遵循对应 adapter 的唯一性规则；
7. Gateway 不能直接引用 `.zx` 函数；
8. Socket 生命周期结束后，Runtime 必须释放全部连接级资源。

---

## 8. `*.state.zx`：显式共享内存状态（Redux 单向数据流）

### 8.1 设计目的

State 用来解决 zxc 不允许普通可变全局变量的共享状态需求。它是应用显式声明、受控访问的全局内存状态，供多个模块、函数调用和请求持续使用。历史旧 Store 规范已归档至 [Store 设计](archive/Store设计.md)，完整现代设计见 [State 与 Hooks 重设计方案](zx_state_hooks_plan.md)。

“持续”表示值跨调用、跨请求保留到应用结束，不表示跨进程或跨重启保存。State 不自动写文件、同步配置快照、恢复旧值或提供数据库事务。

### 8.2 身份与共享范围

- `*.state.zx` 通过 `createState`（及 `createAction` / `createSelector` / `createAdapter`）声明类型、动作与编译期初值，Module 通过 `<State from="..." as="..." />` 声明可访问范围，或通过 `configureState` + `<Provider state={...} />` 隔离多根实例。
- Slice 身份为规范化 `.state.zx` 路径、导出 slice 名与根实例。同一根实例中，不同模块引用同一 slice 时共享同一份三纪元无锁内存状态。
- State `name` 是显示与命名信息，不按同名跨文件自动合并状态；不同文件中的同名 slice 独立。
- 编译器沿实际依赖静态推断所有读写集合，不要求中央可变全局表或运行时字符串查找。
- 不同应用实例相互隔离，不自动进行跨进程同步。

### 8.3 定义与初始化

```zx
import { createState } from "std:state"

export type Dispatcher = {
    cursor: u64,
    in_flight: u32
}

const initial: Dispatcher = {
    cursor: 0,
    in_flight: 0
}

export default createState({
    name: "dispatcher",
    initialState: initial
})
```

`initialState` 声明编译期静态初值（生成只读常量段初值，应用启动按需初始化一次，不因每次 Module、Call 或请求而重新初始化）。位置局部状态（`useState(initial)` / `useReducer` / `useMemo`）按 RX `<Call>` 调用点 + hook 序号隔离与回收。

### 8.4 生命周期与数据归属

| 数据                         | 归属                  |
| ---------------------------- | --------------------- |
| 单次计算中的中间值           | ZX 局部绑定           |
| 单次流程的输入和结果         | in / ctx              |
| 应用运行期间共享且可更新的值 | State（`*.state.zx`） |
| 跨调用局部缓存/计数器        | 位置局部 State hooks  |
| 程序级不可变参数             | 显式配置或常量        |
| 必须跨重启保存的数据         | 独立外部持久化能力    |

State 在应用结束时释放，重启后恢复声明初值。外部连接、文件句柄等资源通过 `owned ref`（无新 `using`/`defer` 关键字，局部与未返回 `$ctx.*` 按 LIFO 自动 `defer`/`errdefer` 释放）及 `createRef` / `useRef`（含纯作用域槽位、参数化作用域工厂与可被 `<Provider ref="...">` 遮蔽的全局单例）管理，不再引入 `mutable_opaque`。

长期状态不能借用已经释放的请求内存。编译器通过三纪元无锁快照读（`promote_T`）与按 slice 独立增量疏散压缩保证存储归属、所有权和读取视图的有效期；不默认深拷贝。

### 8.5 读取与发布

Module 通过 `<State>` 显式声明可访问边界，ZX 通过 `useState`/`setState`/`useSelector`/`useDispatch` 读写（`createListener` / `useEffect` 在提交后执行，`<Emit>` 触发静态监听 DAG）。编译器按读写集合校验权限、`<Parallel>` 冲突与 `<Transaction>` 原子回滚。

这里的“快照”是三纪元无锁读取视图，“提交”是共享内存值向新 epoch 的原子发布，均不表示磁盘操作。

### 8.6 zero runtime 实现边界

类型、初值、读写位置、effect 行与 `<Provider>` 替换由编译器静态确定并单态化，生成普通 Zig 状态槽位及提交/回收代码。应用入口直接持有状态，不引入专用动态解释器。

---

## 9. `.zx` 函数模型

### 9.1 普通函数与状态函数

每个 `.zx` 函数遵循统一约束：

- 业务输入通过第一参数 `in: Input` 传入，可选通过第二只读对象参数 `(in: Input, ctx: Context)` / `(in: Input, { ... }: Context)` 接收 RX `<Provider args={{ ... }}>` 注入（旧 `{ $store }` 第二参数已彻底移除）；
- 不允许模块级可变全局变量或隐式单例；
- 不保存裸可变指针或跨调用逃逸局部切片；
- 不直接修改传入不可变数据；
- 通过 `useState`/`setState`/`useSelector`/`useDispatch`、`useContext`、`useRef`、`useEffect`/`useEmit`、`useRequest`/`useSignal`/`useDeadline` 等导入式 hooks 或 `import fs from "std:fs"` 直调 Effect Module 获取受控状态与能力，由编译器自动推导 effect 行；
- 无状态和效应时为纯函数，相同输入必得相同输出。

需要更新 State 的 `.zx` 通过 `import { useState } from "std:state"` 读写：

```ts
import { useState } from "std:state"

import dispatcher from "./scheduler.state"

export type Input = {
  batch_size: u64
}

export type Output = {
  start: u64
  end: u64
}

export default function (in: Input): Output {
  const [state, set_state] = useState(dispatcher)
  const start = state.cursor
  const end = start + in.batch_size

  set_state({
    ...state,
    cursor: end,
  })

  return {
    start: start,
    end: end,
  }
}
```

`.zx` 对 `.rx` 保持零导入依赖，State 访问权限与读写集合由编译器结合 Module `<State>` 与函数调用图静态证明。生成代码按单调事务/原子发布新内存值；State 不包含快照文件或自动持久化。

### 9.2 数据库操作（未开放的保留设计）

本节为未开放的保留设计，当前不实现数据库能力。数据库相关语义属于 `.zx`，普通 RX 不感知表、SQL、连接或事务。

数据库连接池和事务由 Runtime 持有。Call 通过 `in` 只传入当前函数需要的 `$ctx.db` capability，不使用 `zx:` import：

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

这里的函数返回一份有类型的数据库命令描述，本身不持有连接，也不直接执行 I/O。Runtime 校验 capability 后执行命令，并把结果作为该 `<Call>` 的输出。

数据库能力的基础集合应保持有限，例如：

- `queryOne`；
- `queryMany`；
- `insert`；
- `update`；
- `delete`；
- `transaction`。

更复杂的查询通过这些能力的参数和 `.zx` 组合表达，不为每种数据库需求增加 RX 标签。

数据库是真实的外部持久化系统，不属于 State。领域实体、交易记录、关系、索引和需要查询的业务数据都由数据库保存，并由 `.zx` 数据库 effect 操作。State（`*.state.zx`）保存应用运行期间跨调用、跨请求共享的内存值，不承担重启恢复。

---

## 10. 完整示例

```xml
<Module>
    <Type from="./create_order_types" as="Order" />

    <Args in={Order.Input} out={Order.Output} />

    <Task name="validate">
        <Call fn="validate_order" in={$in} />
    </Task>

    <Parallel>
        <Call fn="query_user" in={{ id: $in.user_id }} />
        <Call fn="query_inventory" in={$in.items} />
    </Parallel>

    <Call
        fn="create_order_record"
        in={{
            order: $ctx.validate,
            user: $ctx.query_user,
            inventory: $ctx.query_inventory
        }}
    />

    <Emit event="order.created" value={$ctx.create_order_record} />
</Module>
```

这个 Module 的行为是：

1. 纯函数校验输入；
2. 并行执行两个由 `.zx` 描述的查询步骤；
3. 由 `.zx` 返回记录创建结果；
4. 发出事件；
5. `<Emit>` 不覆盖返回候选，因此 Module 自动返回 `$ctx.create_order_record`。

订单是需要查询、关联和事务处理的领域实体，因此由数据库保存，而不是定义为 State slice（`*.state.zx`）。

---

## 11. 嵌套约束

| 父级                   | 允许的直接子级                                                                                                                                                                                       |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `<Module>`             | `<Prefix>`（仅限顶部）、`<Type>`、`<Args>`、`<Import>`、`<State>`、`<Provider>`、`<Dispatch>`、`<Transaction>`、`<Call>`、`<If>`、`<Switch>`、`<Parallel>`、`<Loop>`、`<Task>`、`<Emit>`、`<Return>` |
| `<Task>`               | `<Call>`、`<Parallel>`、`<If>`、`<Switch>`、`<Loop>`、`<Emit>`、`<Return>`                                                                                                                           |
| `<Parallel>`           | `<Task>`、`<Call>`                                                                                                                                                                                   |
| `<If>`                 | `<Provider>`、`<Task>`、`<Call>`、`<Parallel>`、`<If>`、`<Switch>`、`<Loop>`、`<Emit>`、`<Return>`、末尾 `<Else>`                                                                                    |
| `<Else>`               | `<Provider>`、`<Task>`、`<Call>`、`<Parallel>`、`<If>`、`<Switch>`、`<Loop>`、`<Emit>`、`<Return>`                                                                                                   |
| `<Loop>`               | 单个 `<Call>`                                                                                                                                                                                        |
| `<Switch>`             | `<Case>`、`<Default>`                                                                                                                                                                                |
| `<Case>` / `<Default>` | `<Provider>`、`<Dispatch>`、`<Transaction>`、`<Task>`、`<Call>`、`<Parallel>`、`<If>`、`<Switch>`、`<Loop>`、`<Emit>`、`<Return>`                                                                    |
| `<Provider>`           | `<Provider>`、`<Dispatch>`、`<Transaction>`、`<Task>`、`<Call>`、`<Parallel>`、`<If>`、`<Switch>`、`<Loop>`、`<Emit>`、`<Return>`                                                                    |

Module 内的 `<State from="..." as="..." />` 是能力声明；已彻底移除旧版 `.store.rx`、`<Store>`、`$store` 与 `setter`。

`*.gateway.rx` 使用 Gateway 专用 XML 定义语法，不参与其他普通 RX 嵌套规则。

---

## 12. 明确排除的设计

基础版本不引入以下能力：

- 手动底层内存指针与原子并发原语逃逸；
- 在 RX 中直接编写 SQL 或数据库事务；
- 在普通 RX 中声明监听端口、API 路由或 Socket 事件；
- 函数级未受控可变全局变量、单例和隐式会话；
- 在 `<Call>` 上写旧式 `setter={...}` 或函数参数 `{ $store }`；
- 未经 `<Module>` `<State>` 边界声明访问外部根 State；
- `.zx` 导入普通 `*.rx`、`*.gateway.rx` 或 `app.rx`；
- State 自动落盘或读取恢复文件；
- 使用 State 定义领域实体、数据库 schema、DTO 或通用数据模型；
- Runtime 无法识别的任意文件或网络副作用；
- 为每个业务动作创造新的专用 RX 标签；
- 通过隐式规则猜测缺失的 Pipeline 输出。

历史设计中的业务语义应统一收束到：

- 可计算内容与 Effect Module / State hooks 调用 → `.zx` 函数；
- 领域实体、持久记录和数据库操作 → 数据库 + `.zx` 数据库 effect；
- 程序总体配置 → `app.rx`；
- 应用级共享内存状态 → `*.state.zx`（`createState`）+ 编译器生成的状态代码；
- 执行关系、事务与事件派发 → 普通 RX（含 `<State>`/`<Dispatch>`/`<Transaction>`/`<Provider>`）；
- API、RPC、Socket 等对外接口 → `app.gateway.rx` + `*.gateway.rx` + Runtime adapter。

---

## 13. 最终核心集合

核心编排与状态控制标签为：

```text
Module / Call / Return / Task / Parallel / If / Else / Switch / Case / Default / Loop / State / Dispatch / Transaction / Provider / Emit
```

其中 `<Prefix>`（与 `<Type>`、`<Import>`）作为 `<Module>` 顶部的纯编译期声明标签，用于声明文件级路径前缀别名、类型命名空间与模块依赖，不参与运行时执行。

状态声明与模块访问边界遵循：

```text
*.state.zx (createState / createAction / createSelector) + *.listener.zx (createListener)
<State from="..." as="..." /> + $state.<alias>... (read-only snapshot)
useState / setState / useSelector / useDispatch + compiler effect-row inference
```

对外接口不增加普通 RX 标签，而由另一种特殊定义文件承载：

```text
app.gateway.rx + *.gateway.rx → Gateway / Group / Route
```

这套设计把语言表面积限制在正交、可静态推导的范围内，同时支持模块化 State/hooks、Effect Module 能力替换（`<Provider>`）、RX 编排组合与自动合并 Gateway 接口。
