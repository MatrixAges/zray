# State 与 Hooks 重设计方案（Store → State）

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **状态**：**已定案，待实现**（2026-12-13 修订方案 A：无状态环境能力改由 Effect Module 直调）。S0–S2 已按初版落地；自举源码在对应阶段的新 `stage0` 晋升前严禁使用未晋升语法。
> **性质**：语言与架构重设计。将替代 [Store 设计](2026-10-05/Store设计.md)，并修订 AGENTS.md 的几条红线（见 §14；红线已加注“待实现”，落地时再正式改写）。
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「语言能力补齐专项」与 [HANDOFF.md](自举执行计划/HANDOFF.md) §4，由 `/goal` 主控按 §15 分阶段排期。
> **用户定案（2026-12-10；2026-12-13 修订）**：API 命名为 `createState`（不用 `createSlice`）、`createAdapter`（不用 `createEntityAdapter`）、RX `<Provider>`（不用 `Provide`）；State 定义采用 `*.state.zx` + `createState`；`use*` hooks 收敛于 State（`useState`/`useReducer`/`useSelector`/`useDispatch`/`useMemo`）、生命周期（`useEffect`/`useEmit`）、上下文与资源实例（`useContext`/`useRef`）、每请求动态上下文（`useRequest`/`useSignal`/`useDeadline`）及自定义有状态 `use*` hooks；**无状态环境能力（`std:fs`、`std:http`、`std:process`、`std:child_process`、`std:time`、`std:random`、`std:log`、`std:crypto/blake3` `blake3UpdateFile` 及自定义 `export declare capability`）改由 Effect Module 直接导入调用**（`import fs from "std:fs"` / `import { readFile } from "std:fs"`），取消 `const fs = useFs()` 等无参能力 hooks，保留 `std:random` 与 `std:log`；**所有 hooks 与 State API 都通过 `import … from` 导入，不做内置全局名**（§7.0）；位置局部状态身份按 RX `<Call>` 位置；排期实现，接在已登记的语言能力方案之后。
> **决策来源（用户 2026-12-10 原话）**：Store 改名为 State；参考 React Redux 的单向数据流，设计和 API 都与 Redux 对齐；要属于业界前沿实践，同时追求最佳性能和最佳表达；能推算的部分交给编译器；用 `useState`/`setState` 使用 State，不再传递 getter；把尚未实现的特性补齐；zray 中没有指针，但提供 `ref`/`useRef` 对接外部指针；提供类似 React 的 use hooks，让 ZX 函数通过 hooks 调用 zray 提供的能力，并允许编写自定义 hooks。

---

## 0. 一页摘要

| 维度     | 旧 Store                                                                                                                                                                                                        | 新 State                                                                                                                                                                                                                                                                        |
| -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 定义     | `*.store.rx`：`<Store><Object><Field>`                                                                                                                                                                          | `*.state.zx`：`createState({ name, initialState, reducers })`，参数与 Redux Toolkit 的 `createSlice` 对齐                                                                                                                                                                       |
| 读取     | RX 把 `$store.a.b` 当作 `in` 传进 ZX                                                                                                                                                                            | ZX 内 `useState(slice)` / `useSelector(selector)`；RX 也可直接读 `$state.a.b`                                                                                                                                                                                                   |
| 写入     | RX `setter={[$store.a.b]}` 授权，ZX 赋值 `$store.a.b = …`                                                                                                                                                       | `setState(next \| draft => …)` 或 `dispatch(action)`；**读写集合由编译器推断**                                                                                                                                                                                                  |
| 授权     | 每个 Call 都要手写 setter                                                                                                                                                                                       | Module 上写一次 `<State from as>` 作为能力边界，函数内的读写由编译器推断并校验                                                                                                                                                                                                  |
| 原子性   | 一个 Call 最多写一个 Object（genz `lifecycle/const.zx` 的 `maximum_store_changes = 1`，超出报 `MultipleStoreObjects`）                                                                                          | 一个 Call 是一个事务，可以原子更新多个 slice；可选 `<Transaction>` 把多个 Call 合成一个事务                                                                                                                                                                                     |
| 回收     | **已实现**（Carbon 诊断 S3-A1）：请求 arena 每次结束即清零；提交时把请求内新分配的数据按类型增量晋升（`promote_T`）到 Store 双缓冲区域，废弃字节超过 2×live 时双缓冲疏散压缩（`evacuate_T`），内存上限约 3×live | **沿用**这套机制；新增：提交时求值的 reducer 直接在 State 区域分配（减少 promote 复制）、按 slice 独立记账、位置状态 LRU 上界                                                                                                                                                   |
| 并发     | **已实现**一半：三纪元无锁快照读（`ReaderSlot`，`MAX_READER_SLOTS = 128`），写者 `commit_mutex` 串行；`Parallel` 只允许只读 `$store`，禁止 setter                                                               | 保留无锁读；提交改为“在提交区对最新状态求值纯 reducer/updater”，不丢更新；`Parallel` 按 effect 行判定冲突，不相交或可交换的写入放行                                                                                                                                             |
| 外部指针 | `mutable_opaque` / 宿主自行保证存活                                                                                                                                                                             | `ref` 类型 + `useRef` / `createRef`，区分 owned/borrowed，由编译器插入 dispose                                                                                                                                                                                                  |
| 能力调用 | 直接 `import fs from "std:fs"`，隐式线程化 allocator/io                                                                                                                                                         | `import fs from "std:fs"` / `import { readFile } from "std:fs"` 直接调用 `export declare capability` 效应模块操作 + RX `<Provider capability=… with=…>` 静态替换；编译器自动推导 effect 行；纯函数由编译器保证纯；`use*` hooks 收敛至 State/生命周期/上下文/资源实例/请求上下文 |
| 复用     | 无                                                                                                                                                                                                              | 自定义 hooks（`use*` 函数），零成本内联                                                                                                                                                                                                                                         |

核心思想有三条：

1. **Redux 三原则 + 可多 Root 组合**：各 `*.state.zx` 通过 `configureState` 按需随意创建多个独立状态根 `Root`（未显式归属的 slice 自动归入默认隐式 Root），每个 Root 内部保持单一根指针、只读快照与纯函数变更。
2. **Hooks + 效应模块（Effects as Capabilities）**：State / 生命周期 / 上下文 / 资源实例走 `use*` hooks（二等操作句柄），无状态环境能力以 `export declare capability` 效应模块直调；两者统一由编译器做 effect 行推导与证据传递（evidence passing），降成普通 Zig 参数。没有运行时、没有注册表、没有动态分派。
3. **编译器推算一切可推算之物**：读集合、写集合、effect 行、依赖数组、原地或复制、分配区域、action 去函数化、提交批处理、并行安全，全部由编译器推断。

---

## 1. 设计原则

### 1.1 Redux 三原则在 zray 中的落地

| Redux 原则                           | zray 落地                                                                  | 编译器保证                                                                                            |
| ------------------------------------ | -------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Single source of truth（每 Root 内） | 应用可随意创建多个独立 Root；每个 Root 内可达 slice 组成该 Root 的根状态树 | 按可达 slice 与 `<Provider>` 作用域静态汇总多个独立 `RootCell`，不同 Root 彼此隔离、不可达 slice 消除 |
| State is read-only                   | `useState` / `useSelector` 返回的是**不可变快照**                          | 快照绑定上不允许赋值；只能通过 `setState` / `dispatch` 变更                                           |
| Changes are made with pure functions | reducer 和 updater 必须是纯函数                                            | reducer 内禁止调用任何 hook 和有副作用的能力，否则编译报错                                            |

### 1.2 与 zray 既有红线保持一致

- **Zero runtime**：所有 hook、slice、selector、事务都降为普通 Zig 结构体、函数和参数，不新增运行库、解释器或动态注册表。
- **Zero copy**：快照是借用；更新复用未改动的部分（结构共享），可证明独占时原地更新；复制必须有回收或所有权依据，而且在源码中可见（`retain`）。
- **RX 编排 / ZX 原子逻辑**：RX 仍负责阶段、顺序、分支和事务边界；ZX 负责计算。hook 不是隐藏状态，而是**编译器可见、类型化的 effect**。
- **不落盘**：State 仍然只是应用生命周期内的内存状态。需要持久化时，在 `useEffect` 里显式调用 `fs.writeFile(...)`（见 §12）。

### 1.3 为什么 State/上下文用 `use*` hooks，而无状态环境能力采用 Effect Module 直调

> **2026-12-13 修订说明（方案 A）**：初版曾把 `std:fs`、`std:time` 等无状态环境能力也设计为 `const fs = useFs()` 形式；在 S2 落地实践后发现，无参能力 hook 不绑定位置槽、也不绑定调用快照，纯属对顶层 `import` 的重复绑定，且被迫把普通辅助函数改名为 `use*` 或通过 `Input = { fs: Fs, ... }` 手工透传句柄。修订后按“**是否有状态/实例/动态上下文**”划清界线：State、生命周期、资源实例与请求动态上下文保留 `use*` hooks，无状态环境能力回归 **Effect Module 直调**（仍基于 `export declare capability`、effect 行推导与 `<Provider>` 静态单态化）。

先说明边界划分：

- **保留 `use*` hooks 的场景（有快照、位置槽、资源实例或每请求动态值）**：`useState` / `useReducer` / `useSelector` / `useDispatch` / `useMemo`（绑定快照、写集或位置槽）、`useEffect` / `useEmit`（事务后生命周期）、`useContext(ctx)`（按树读取注入值）、`useRef(db)`（选择或持有具体资源实例）以及 `useRequest` / `useSignal` / `useDeadline`（每请求动态运行时上下文）。多实例或带配置句柄（例如 `primaryDb` 与 `replicaDb`）同样因为携带实例参数，走 `useRef(primaryDb)` 或 `useContext(apiClient)` 表达“选哪个实例”，语义自然而不冗余。
- **采用 Effect Module 直调的场景（无状态环境能力）**：`std:fs`、`std:time`、`std:http`、`std:process`、`std:child_process`、`std:random`、`std:log`、`std:crypto/blake3` 的 `blake3UpdateFile` 及用户 `export declare capability`。它们没有位置槽、也没有局部状态，直接 `import fs from "std:fs"` 并调用 `fs.readText(...)` 即触发该能力、由编译器自动记录到 effect 行。

相比初版的“全面 `useFs()`”以及“裸函数直接 import 且无效应系统”，**Effect Module 直调 + `export declare capability`** 更好地达成了全部六项目标：

1. **可以静态替换实现**：真正让 `<Provider capability=… with=…>` 生效的是编译器推导出的 **effect 行 + 证据传递（evidence passing）**，而不是 `const fs = useFs()` 这一行语法。`std:fs` 等模块仍以 `export declare capability Fs { ... }` 声明操作，编译器在子树内遇到 `<Provider capability="fs" with=... />` 时按 effect 行精准单态化替换，运行时零成本。
2. **更强的最小权限（object-capability）**：没有手写 `useFs()` 的形式约束后，最小权限直接由 RX `<Module>` / 包边界根据**编译器全自动推导出的 effect 行**把关（分离编译库经 `.zxcir` 传递 effect 行，不在 `.zx` / `.d.zx` 手写 `uses { ... }`）。任何深层第三方工具函数暗中调用 `fs.readFile` 都会把 `fs` 写进 effect 行并在未授权边界被编译期拦下。
3. **事务正确性**：`useEffect` / `createListener`、`<Transaction>` 以及失败丢弃规则同样依据函数推导出的 effect 行判定外部副作用位置，不依赖 `useFs()` 绑定语法。
4. **副作用位置清晰、告别重复样板**：一个文件用到了哪些环境能力看 `import` 与编译器推导出的 effect 行即可，无需在每个处理函数开头复读一遍 `const fs = useFs()` / `const env = useEnv()` / `const log = useLogger()`。
5. **纯函数由编译器严格担保**：effect 行为空的函数一定是纯函数（`reducer`、`selector`、`updater` 与文件内私有纯函数内禁止出现任何 hook 或非空 capability effect）。编译器仍可放心做记忆化、公共子表达式消除、重排与 `Parallel` 冲突判定。
6. **消除辅助函数染色与伪能力**：普通导出辅助函数可以直接 `import fs from "std:fs"` 并把 effect 自动向上传播，既不需要强行改名成 `use*`，也不需要把 `Input` 改造成 `{ fs: Fs, path: string }` 来手动层层透传；同时消除“单函数模块被迫造 `useBlake3()`”以及“拿完 `useRef(db)` 还要再写一行 `const api = useDb()`”等伪抽象。

**考虑过但没有采用的方案**：(A) 对裸函数做普通推断但不支持 `<Provider capability>`：拿不到第 1、2 条的可替换与沙箱拦截；(B) 强迫所有能力写成 `const fs = useFs()`（初版 S2）或放进 `Input` 层层传：无状态能力多出大量复读样板；(C) 函数签名手写 `uses (fs: Fs)`：与取消源码级 `uses`、交由编译器推算的原则冲突。Effect Module 直调（Koka / Unison / Effect-TS Service Accessors 路线）+ `<Provider>` 兼得表达简洁与全部能力保障。

### 1.4 与代数效应、ZIO、Effect-TS 的关系

本方案属于**代数效应（algebraic effects）**家族。代数效应把副作用看作函数发起的“请求”，由外层 handler 决定如何处理，并且在类型中可见；代表有 OCaml 5、Koka、Effekt，以及 Scala 的 ZIO（`ZIO[R, E, A]` + `ZLayer`）和它在 TypeScript 中的移植 Effect-TS（`Effect<A, E, R>` + `Layer`）。

| Effect-TS / ZIO                 | 本方案                                                                                                                 |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `R`（需要的服务）               | 编译器全自动推断的内部 effect 行（如 `{ fs, clock, state.cart }`，无源码 `uses` 语法）                                 |
| `E`（类型化错误）               | ZX 已有的 `throws { … }`                                                                                               |
| `Context.Tag` + `yield*` 取服务 | `import fs from "std:fs"` 效应直调（对标 Koka / Unison / Effect-TS Service Accessors）、`useContext(ctx)` 取动态上下文 |
| `Layer` / `Effect.provide`      | RX `<Provider capability=… with=…>` 按子树注入                                                                         |
| `Scope` / `acquireRelease`      | `createRef` + `dispose`，按获取顺序的逆序释放                                                                          |
| `Ref` / STM                     | State（快照 + 事务提交）                                                                                               |
| 中断（interruption）            | `useSignal` / `useDeadline`                                                                                            |

**关键差别**：

1. **没有运行时**：Effect-TS/ZIO 的效应是惰性值，由 fiber 运行时解释执行；zray 在编译期做证据传递（evidence passing）并单态化，降成普通 Zig 参数，成本等于直接调用。
2. **直接风格**：不需要 `Effect.gen` / `yield*` / `flatMap`，处理函数照常写、返回普通值，函数不会被“染色”。
3. **Hook 句柄是二等值、环境能力走编译期证据传递**：`setState`、`dispatch` 与自定义有状态 hook 返回值不能存储或逃逸；无状态环境能力作为编译期效应操作按证据传递降级，不需要闭包、堆分配或悬垂引用。
4. **`R` 由编译器按 RX 树静态检查**：子树中每个用到的能力都必须有提供者，缺失即编译错误。
5. **只取“能力”这一半，不做可恢复的 handler**：可恢复执行需要捕获续延（continuation），要么需要运行时，要么需要复杂的状态机变换，与零运行时冲突，当前也没有明确收益。

**借鉴的设计**：

- 用户自定义服务（类似 `Context.Tag`）：纯 ZX 模块可以实现一个能力接口，经 `<Provider>` 注入，不限于原生 `.d.zx` 能力；
- 同一构建内同一能力的提供者只实例化一次（类似 Layer 记忆化）；
- 资源释放严格逆序，失败路径同样释放（类似 Scope）。

---

## 2. 术语与 API 对照

Redux 把顶层对象叫 `store`。按用户要求，zray 语言层统一使用 **State** 这个名字：定义一个状态单元用 `createState`（对应 Redux 的 `createSlice`，下文仍沿用 Redux 术语把每个状态单元称为 slice），规范化集合用 `createAdapter`，注入用 RX `<Provider>`。**action、reducer、selector、dispatch 等概念与 Redux 同名。**

| Redux / React                | zray                                       | 说明                                                                                                       |
| ---------------------------- | ------------------------------------------ | ---------------------------------------------------------------------------------------------------------- |
| `createSlice`                | `createState`                              | 参数与 `createSlice` 相同：`name`、`initialState`、`reducers`、`extraReducers`                             |
| `createAction`               | `createAction`                             | 跨 slice 共享的 action                                                                                     |
| `createSelector`（reselect） | `createSelector`                           | 依赖由编译器推断，也接受 Redux 的数组写法                                                                  |
| `createEntityAdapter`        | `createAdapter`                            | 规范化集合（`ids` + `entities`），底层是持久化哈希表                                                       |
| `configureStore`             | `configureState`（可选）                   | 显式组合一个独立 Root（可按需定义任意多个 Root，支持预载状态与中间件）；未归属 slice 自动归入默认隐式 Root |
| `combineReducers`            | 编译器自动完成                             | 按每个 Root 的可达 slice 静态汇总，彼此隔离                                                                |
| listener middleware          | `createListener`                           | 提交后响应 action，接通事件订阅调度                                                                        |
| `useSelector`                | `useSelector`                              | 记忆化，编译器推断依赖                                                                                     |
| `useDispatch`                | `useDispatch`                              | 返回带类型的 action 派发器（二等值）                                                                       |
| `useStore`                   | **不提供**                                 | 不暴露原始状态对象，避免绕过数据流                                                                         |
| `useState`                   | `useState(slice \| slice.path \| initial)` | 传 slice 或路径时绑定全局 State；传初值时是位置局部状态（§7.4）                                            |
| `useReducer`                 | `useReducer(reducer, initial)`             | 位置局部状态的 reducer 形式                                                                                |
| `useMemo`                    | `useMemo(() => …)`                         | 跨调用缓存，依赖自动推断                                                                                   |
| `useRef`                     | `useRef(init)`                             | 非事务可变单元；对接外部 `ref` 句柄（§8）                                                                  |
| `useEffect`                  | `useEffect(() => …)`                       | **提交成功后**执行的副作用（事务性 outbox）                                                                |
| `useContext` + Provider      | `useContext(ctx)` + RX `<Provider>`        | 按模块子树注入只读值或能力实现                                                                             |
| `useCallback`                | **不提供**                                 | zray 没有闭包值，不需要                                                                                    |

---

## 3. 定义 State：`*.state.zx`

State 定义从 RX XML 改为 ZX 文件，写法与 Redux Toolkit 的 `createSlice` 一致（API 名为 `createState`）。这些 API 从 `std:state` 导入，属于**编译期 API**（和 `loop` 一样静态展开），不是运行时函数调用。

```zx
// cart/cart.state.zx
import { createState } from "std:state"
import type { Item, ItemId } from "./model"

export type Cart = {
    items: Item[],
    coupon?: string,
    revision: u64
}

const initial: Cart = {
    items: [],
    revision: 0
}

export default createState({
    name: "cart",
    initialState: initial,
    reducers: {
        added: (state, item: Item) => {
            const [items, _] = state.items.push(item)
            state.items = items
            state.revision += 1
        },
        removed: (state, id: ItemId) => {
            const [kept, _] = state.items.filter(item => item.id != id)
            state.items = kept
            state.revision += 1
        },
        couponApplied: (state, code: string) => {
            state.coupon = code
        }
    },
    extraReducers: {
        "session/reset": state => {
            state.items = []
            state.coupon = null
        }
    }
})
```

- **reducer 采用 Immer 风格的草稿写法**：表面上在改 `state`，语义上产生新快照。这和现有 `loop` 的 `next: state => { state.index += 1 }` 写法一致。编译器决定落地方式：草稿可证明独占时原地写，否则只复制被改动的路径（§10）。
- **`initialState` 是编译期常量**，生成为 `.rodata` 静态数据：启动初始化为零成本，第一次写入时才分配。
- **类型**：`state` 的类型来自 `initialState`；payload 的类型写在参数上；action 类型 `cart/added` 等由编译器生成。
- **selector** 放在同一文件或相邻的 `selectors.zx`：

```zx
import { createSelector } from "std:state"
import cart from "./cart.state"

export const selectTotal = createSelector(cart, state => {
    const [_, total] = state.items.reduce((sum, item) => sum + item.price, 0)
    return total
})
```

编译器推断出它只读 `cart.items`，因此在 `cart.items` 的版本号没变时直接返回缓存值。

- **跨 slice 的 action**：

```zx
// session/actions.zx
import { createAction } from "std:state"

export const reset = createAction("session/reset")
```

- **显式定义并任意多份创建 `*.state.zx` Root**：

```zx
import { configureState } from "std:state"

export const appRoot = configureState({
    slices: [cart, session],
    middleware: [audit],      // 编译期静态组合的 action 拦截器
    preloadedState: null      // 测试时可预载状态
})

export const metricsRoot = configureState({
    slices: [telemetry]       // 可随意创建任意多个彼此独立的 Root
})
```

- 全局**不强制只有一个 Root**，可按业务域、并发隔离边界或测试用例随意创建多个 `configureState(...)` 命名或默认导出 Root；未显式归属到自定义 `configureState` 的 slice 自动归入默认隐式 Root，简单应用零额外样板。
- 每个 Root 在编译期生成独立的零运行时 `RootCell`（独立的 `PublishedRoot`、`commit_mutex`、`regions[2]` 与纪元回收状态）；在 RX 中可通过 `<Provider state={appRoot} />` 将指定 Root（或同一 Root 定义的独立实例）挂载到子模块树，未写 `<Provider>` 时绑定其所属 Root。

---

## 4. 使用 State：hooks + RX 能力边界

### 4.1 ZX 处理函数

```zx
// cart/add_item.zx
import { useState, useSelector, useDispatch } from "std:state"
import cart from "./cart.state"
import { selectTotal } from "./selectors"
import type { Item } from "./model"

export type Input = Item

export type Output = u64

export default function (in: Input): Output {
    const [snapshot, setCart] = useState(cart)
    const { added } = useDispatch(cart)
    const total = useSelector(selectTotal)

    added(in)                                  // 派发 cart/added
    setCart(draft => {                         // 或者用草稿 updater
        draft.revision += 1
    })

    return total + in.price                    // snapshot 和 total 都是调用开始时的快照
}
```

**用 `useState` 读写一部分路径（lens）**：

```zx
const [coupon, setCoupon] = useState(cart.coupon)
setCoupon(in.code)
```

**Redux 原生写法同样支持**：

```zx
const dispatch = useDispatch()
dispatch(cart.actions.added(in))
```

### 4.2 RX：在 Module 上写一次能力边界，不再逐个写 setter

```xml
<Module>
    <Type from="add_item" as="AddItem" />

    <Args in={AddItem.Input} out={AddItem.Output} />

    <State from="cart" as="cart" />

    <Call fn="add_item" in={$in} />

    <If on={$state.cart.revision > 100}>
        <Dispatch action="cart.couponApplied" payload={"LOYAL"} />
    </If>

    <Return value={$ctx.add_item} />
</Module>
```

- `<State from as>` 替代 `<Store from as>`，声明这个模块**子树**可以触达的 slice。它是粗粒度的能力授权，类似 Redux 的 Provider 作用域。子树内函数实际读写哪些路径由编译器推断，一旦超出声明范围就报编译错误。
- `$state.<as>.<path>` 是 RX 属性中的纯数据读取，读的是**当前请求已提交的最新值**。
- `<Dispatch>` 允许在编排层直接派发 action，payload 只能是数据表达式，遵守 RX 属性边界。
- **`setter={[…]}` 和 ZX 的 `{ $store }` 第二参数全部废弃。**

### 4.3 `<Transaction>`：可选的多 Call 原子组

```xml
<Transaction>
    <Call fn="reserve_stock" in={$in} />
    <Call fn="charge" in={$ctx.reserve_stock} />
</Transaction>
```

组内后续的 Call 能读到组内前面 Call 暂存的写入（read-your-writes）。整组成功才发布，任一失败整组丢弃。不写 `<Transaction>` 时保持原语义：每个 Call 是一个独立事务。

---

## 5. 单向数据流与事务语义

```mermaid
flowchart LR
    Handler["ZX 处理函数 / RX 步骤"] -->|"setState / dispatch"| Txn["Call 事务暂存（写集）"]
    Txn -->|"成功"| Commit["提交：串行应用纯 reducer"]
    Txn -->|"失败"| Drop["丢弃写集"]
    Commit --> Root["新的根快照（RCU 发布）"]
    Root -->|"useState / useSelector / $state"| Handler
    Commit --> Effects["useEffect / Listener（提交后）"]
```

| 规则             | 语义                                                                                             |
| ---------------- | ------------------------------------------------------------------------------------------------ |
| 快照语义         | 在一次调用中，`useState` 得到的值是调用开始时钉住的快照，`setState` 之后也不会变，与 React 相同  |
| 自动批处理       | 一次 Call 内的所有 `setState` / `dispatch` 会合并成一个事务，与 React 18 automatic batching 相同 |
| 多 slice 原子    | 一次事务可以写多个 slice，一次性发布（取消旧的“单 Object”限制）                                  |
| 失败             | 当前 Call 失败时丢弃写集和排队的 effect；已经提交的 Call 不回滚（需要回滚时用 `<Transaction>`）  |
| 提交顺序         | 同一事务内按派发顺序应用 reducer；不同事务按提交顺序串行，即 Redux 的串行 dispatch               |
| updater 求值时机 | `setState(draft => …)` 和 reducer 都在**提交时**对最新状态求值，所以并发下也不会丢失更新         |
| 绝对值写入       | `setState(value)` 是“最后写入者获胜”；编译器会尝试自动改写为 updater（§6）                       |

---

## 6. 交给编译器推算的部分

| 推算项               | 做法                                                                                                                                 | 收益                                                                                           |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------- |
| 读集合 / 写集合      | 对 hook 返回值做数据流分析，精确到字段路径                                                                                           | 能力校验、选择性失效、冲突检测                                                                 |
| effect 行            | Koka 式全自动内部 effect 推断（如 `{ state.cart: rw, fs, clock }`，不设源码 `uses { ... }` 语法）                                    | 纯函数得到编译器担保，可以记忆化、并行、重排、消除死调用                                       |
| 能力线程化           | evidence passing：每个处理函数生成一个只包含所需指针的隐藏能力参数                                                                   | 零动态分派，单态化                                                                             |
| 依赖数组             | `useMemo` / `useEffect` / `createSelector` 的依赖自动推断（React Compiler 的做法）                                                   | 不会出现手写依赖过期的 bug                                                                     |
| action 去函数化      | updater lambda 和捕获的值经 Reynolds 去函数化，变成“action 类型 + payload + reducer 分支”                                            | 可序列化 action，dev 下可追踪和时间旅行；release 下派发点直接静态调用 reducer，不生成 `switch` |
| 绝对写入改写         | `setX(x + 1)` 中 `x` 来自同一个 `useState` 时，改写成 `setX(v => v + 1)`                                                             | 消除并发丢失更新                                                                               |
| 无法改写时的冲突检测 | 记录所读字段的版本号；提交时版本变了就抛 `StateConflict`，不自动重试用户代码                                                         | 正确性可见                                                                                     |
| 原地或复制           | 唯一性分析 + Perceus / FBIP 复用（仓库已有 `analysis/uniqueness`）                                                                   | 独占更新零分配                                                                                 |
| 分配区域             | 提交时求值的 reducer 直接在 State 区域分配；其余流入 State 的值沿用现有提交时增量晋升（`promote_T`），逃逸分析可证明时整块收编暂存区 | 请求 arena 每次清零（现有机制），减少 promote 复制                                             |
| 集合物理表示         | 按访问模式选择连续切片、分块持久向量（RRB）或 HAMT，对语义透明；有消费者要求连续 `T[]` 视图时强制连续                                | 大集合追加和更新为 O(log n)                                                                    |
| 并行安全             | `Parallel` 分支的 effect 行两两比较，写写或读写冲突在编译期报错                                                                      | 数据竞争在编译期排除                                                                           |
| 静态初值             | `initialState` 生成到 `.rodata`                                                                                                      | 零启动成本                                                                                     |
| 不可达消除           | 没有被任何可达 hook 引用的 slice、selector 不生成代码                                                                                | 体积更小                                                                                       |

### 6.1 降级示意（生成 Zig 的形态，仅示意）

```zig
// add_item.zx 的生成形态
const Caps_add_item = struct {
    root: *const Root,            // 本次 Call 钉住的快照（RCU）
    txn: *Txn_add_item,           // 本次 Call 的写集
};

fn add_item(caps: Caps_add_item, in: Input) !Output {
    const total = selectTotal_memo(caps.root);      // 版本号未变时直接取缓存
    caps.txn.cart_added = in;                        // 派发 added：写集里的静态槽位
    caps.txn.cart_revision_bump = true;              // 去函数化后的 updater
    return total + in.price;
}

fn commit_add_item(next: *RootDraft, txn: *const Txn_add_item) !void {
    try cart_added(&next.cart, txn.cart_added);     // 直接静态调用 reducer，没有 action switch
    if (txn.cart_revision_bump) next.cart.revision += 1;
}
```

---

## 7. Hooks 体系

### 7.0 导入规则：一律 `import … from`，不设内置全局名

所有 hooks 和 State API 都和 React / Redux 一样**显式导入**，不做内置全局函数。这样不需要记一张内置名单，IDE 可以补全和跳转，一个文件用了哪些能力看 import 就知道，审计和 lint 也能直接检查。只有 `loop`、`walk`、`copy` 等语言原语保持内置。

| 来源模块                     | 导出                                                                                                                                                                                                                                                           |
| ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `std:state`                  | `createState`、`createSelector`、`createAction`、`createAdapter`、`createListener`、`createRef`、`createContext`、`configureState`；`useState`、`useReducer`、`useSelector`、`useDispatch`、`useMemo`、`useRef`、`useEffect`、`useContext`、`useEmit`          |
| `std:fs`                     | `export declare capability Fs` 操作直接以模块成员/具名导出调用（`import fs from "std:fs"` 或 `import { readFile } from "std:fs"`）；纯函数照旧直接导入；不再导出 `useFs`                                                                                       |
| `std:http`                   | `export declare capability Http` 操作（`request`）直接导入调用；`useRequest`（Gateway 请求上下文）保留为 hook                                                                                                                                                  |
| `std:process`                | `export declare capability Process`（`argv`、`cwd`、标准输入输出）与 `Env`（`getEnv` 等环境变量读取）操作直接导入调用（effect 行分别归属 `process` / `env`，可由 `<Provider>` 独立替换）；`useSignal`（取消：CLI 为中断信号，Gateway 为客户端断开）保留为 hook |
| `std:child_process`          | `export declare capability ChildProcess` 操作（`spawnSync*`）直接导入调用；不再导出 `useChildProcess`                                                                                                                                                          |
| `std:time`                   | `export declare capability Clock` 操作（`monotonicNs`、`nowUnixNs`、`sleepMs`）直接导入调用；`useDeadline`（超时上下文）保留为 hook                                                                                                                            |
| `std:random`（**新增模块**） | `export declare capability Random` 操作（`randomBytes`、`randomUuidV4`，从 `std:crypto` 迁入）直接导入调用；`std:crypto` 从此只保留哈希、HMAC、AEAD 等纯函数                                                                                                   |
| `std:log`（**新增模块**）    | `export declare capability Logger` 操作（分级日志 `debug`/`info`/`warn`/`error`，底层写标准错误输出，可由 `<Provider capability="logger" …>` 替换为收集型或静默实现）直接导入调用                                                                              |
| `std:crypto/blake3`          | `blake3UpdateFile` 属于 `export declare capability Blake3`（直接导入调用，不再导出 `useBlake3`）；其余 blake3 函数照旧直接导入为纯函数                                                                                                                         |
| 用户模块 / 包                | 自定义有状态 `use*` hook（按普通命名导出和导入）；`.d.zx` 中用 `export declare capability` 声明直调原生能力，仅对真正带位置状态或动态请求值的原生 hook 使用 `export declare hook`                                                                              |

- **新增两个 std 模块**：`std:random`（随机数能力从 `std:crypto` 迁入，使 `std:crypto` 成为纯模块）与 `std:log`（日志能力）。其余能力放在对应函数原本所在的模块里；`std:os`（`arch`/`platform`/`endianness`）没有 `io` 参数，保持纯模块。
- **识别方式**：编译器按声明类别识别 hook（std 和 `.d.zx` 中的 `export declare hook`，以及函数体内调用了 hook 的用户函数）与效应模块操作（`export declare capability` 内部方法），**不靠名字**；仅真实使用 hook 的函数适用 `use*` 前缀约定（别名导入也需以 `use` 开头），调用无状态 `capability` 操作的普通函数无需 `use*` 前缀。
- **一次性替换落在导出面**：有副作用的 std 模块将需要 `io`/`process` 的操作归入 `export declare capability` 并作为效应模块操作直接导出，取消 S2 初版的无参能力 `use*` hooks（`useFs` / `useHttp` / `useProcess` / `useEnv` / `useChildProcess` / `useClock` / `useRandom` / `useLogger` / `useBlake3`）。
- **零开销**：import 只用于名字解析和 effect 推断；效应操作调用由编译器静态绑定到默认原生实现或 `<Provider capability=…>` 替换实现，不产生运行时查找或多余句柄绑定。

### 7.1 分类

| 类别                               | Hooks / 效应模块                                                                                                                        | 是否有位置状态 | 说明                                                                                  |
| ---------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | -------------- | ------------------------------------------------------------------------------------- |
| 全局 State                         | `useState(slice)`、`useSelector`、`useDispatch`                                                                                         | 否             | 绑定所属 Root 状态树（多 Root 彼此隔离，`<Provider>` 可覆写作用域）                   |
| 局部 State                         | `useState(initial)`、`useReducer`、`useMemo`、`useRef(init)`                                                                            | **是**         | 位置身份，见 §7.4                                                                     |
| 生命周期                           | `useEffect`、`useEmit`                                                                                                                  | 否             | 提交成功后执行                                                                        |
| 上下文                             | `useContext(ctx)`                                                                                                                       | 否             | 由 RX `<Provider>` 注入                                                               |
| 请求上下文                         | `useRequest`、`useSignal`（取消）、`useDeadline`（超时）                                                                                | 否             | 每请求动态上下文、取消与超时，保留为 `use*` hook                                      |
| 外部资源                           | `useRef(createdRef)`                                                                                                                    | 依声明而定     | 共享外部句柄实例，见 §8                                                               |
| 环境能力（Effect Module，非 hook） | `std:fs`、`std:http`、`std:process`、`std:child_process`、`std:time`、`std:random`、`std:log`、`std:crypto/blake3` (`blake3UpdateFile`) | 否             | `export declare capability` 操作直接 `import` 调用，不走 `use*`，由 `<Provider>` 替换 |

纯 std 模块（`std:integer`、`std:bytes`、`std:string`、`std:json`、`std:path`、`std:url`、`std:crypto` 的哈希与编解码等）的纯函数**继续直接 import**，保持零开销。带外部效果的 std 模块（`fs`、`http`、`process`/环境变量、`child_process`、`time`、随机数、日志、`crypto/blake3` 的文件哈希）同样直接 `import` 并调用其 `export declare capability` 暴露的操作，无需再写 `const fs = useFs()`。编译器根据 `.d.zx` 中的 `capability` 声明与 `io`/`process` 列自动追踪 effect 行；调用方不再看到 `io`。

**判定规则（编译器可机械检查）**：`.d.zx` 声明中需要 `io` 或 `process` 隐式参数的函数（即 `external_table` 的 `io` / `process` 列为真）必须归入 `export declare capability`（2026-12-10 盘点共 45 个），可直接在模块命名空间或具名导出上调用并进入 effect 行；只需要 `allocator` 或不需要隐式参数的函数视为纯函数（分配不算可观察效果）。`<Provider capability=… with=…>` 根据推导出的 effect 行对直接与传递调用做静态单态化替换。

```zx
import { useEffect } from "std:state"
import fs from "std:fs"
import clock from "std:time"
import log from "std:log"

export default function (in: Input): Output {
    const text = try fs.readText({ path: in.path, max_bytes: in.max_bytes })

    useEffect(() => {
        log.info("loaded", clock.nowUnixNs())    // 只在提交成功后执行
    })

    return text.length
}
```

### 7.2 Hooks 与 Effect 规则（编译期硬错误，不靠 lint）

1. **`use*` hooks 调用位置**：`use*` hooks（State、生命周期、`useRef`、`useContext`、`useRequest`/`useSignal`/`useDeadline` 以及调用了 hook 的自定义 `use*` 函数）只能在三处调用：**处理函数**（被 RX `Call.fn` 调用的 ZX 默认函数）、**自定义 `use*` hook**（必须以 `use` 开头命名）、`createListener` 的处理体。编译器按**声明类别**识别 hook，不靠名字；`use` 前缀是强制命名约定，缺少时报错。
2. **Hooks 顶层顺序固定**：`use*` hooks 只能写在函数体顶层，不能放进条件、`loop`、集合回调或嵌套 lambda，位置槽调用顺序在编译期固定。
3. **无状态环境能力（Effect Module）无位置限制**：`fs.readText`、`clock.nowUnixNs`、`log.info` 等 `export declare capability` 操作没有位置槽，可在处理函数、`useEffect`/Listener、普通导出 ZX 辅助函数及条件/`loop` 内部直接调用；其 effect 自动向上并入调用方的推断 effect 行（并随 `.zxcir` 跨包传播），普通辅助函数**无需**改名为 `use*`。
4. **纯上下文禁令**：`reducer`、`selector`、`updater` 与文件内私有纯函数内**既禁止调用任何 hook，也禁止出现任何非空 capability effect**。既不调用 hook、effect 行又为空的函数由编译器担保为纯函数。

### 7.3 二等操作句柄

`setState`、`dispatch` 与自定义有状态 `use*` hook 返回的操作句柄仍是**二等值**（参考 Effekt 的 _Effects as Capabilities_）：

- 可以作为自定义 `use*` hook 的返回值；
- 可以按需要作为调用实参字段向下传递（含二等句柄字段的 Input 类型只能当场作为实参使用）；
- **不能**存进数据结构、State 或 Ref，不能作为普通返回值，也不能逃逸出当前处理函数的这次激活；
- **无状态环境能力无需经 `Input` 手工传递**：辅助函数直接 `import fs from "std:fs"` 调用即可，不再需要写成 `Input = { fs: Fs, path: string }`。

### 7.4 位置局部状态的身份

| 项         | 规则                                                                                                                             |
| ---------- | -------------------------------------------------------------------------------------------------------------------------------- |
| 身份       | **RX 静态 `<Call>` 位置 + hook 在函数体中的序号**，对应 React 中“组件在树中的位置”；自定义 hook 内联后，它的槽位归属宿主处理函数 |
| 生命周期   | 第一次调用时惰性初始化，跨调用和跨请求保留，应用结束时释放                                                                       |
| 动态多实例 | `useState(init, { key, capacity })` 生成一个按键索引的有界表，超出 `capacity` 时按 LRU 淘汰，用来做有界缓存和限流表              |
| 可见性     | 槽位挂在根状态树的 `hooks/<module>#<site>` 下，devtools 可见，同样受快照、事务和回收约束                                         |

`useMemo(() => heavy(in.key))` 在 zray 中就是**跨调用的单条目缓存**：推断出的依赖不变时直接返回上次结果；加上 `{ key, capacity }` 就是有界多条目缓存。

### 7.5 自定义 hooks

```zx
// cart/use_cart.zx
import { useState, useSelector, useDispatch } from "std:state"
import cart from "./cart.state"
import { selectTotal } from "./selectors"

export function useCart() {
    const [snapshot, _] = useState(cart)
    const { added, removed } = useDispatch(cart)
    const total = useSelector(selectTotal)

    return {
        items: snapshot.items,
        total,
        add: added,           // 二等句柄可以作为 hook 的返回值
        remove: removed
    }
}
```

```zx
// cart/checkout.zx
import { useCart } from "./use_cart"

export default function (in: Input): Output {
    const shop = useCart()

    if (shop.total > in.limit) {
        shop.remove(in.overflow_id)
    }

    return shop.total
}
```

- 自定义 hook 一律**内联或单态化**，零调用开销；它的 effect 行会并入调用方。
- 不设源码级 `uses { ... }` 语法（`.zx` 主函数、私有函数与 `.d.zx` 均不手写 `uses`）；effect 行完全由编译器自动推导并写入签名表、语义缓存与分离编译库的 `.zxcir` 元数据。

### 7.6 上下文与能力注入（含 `PW-1..3` 容器包装层与 `Context` 参数注入）

```xml
<Module>
    <Provider context="pricing.rules" value={$in.rules} />

    <Provider capability="logger" with="std:test/log">
        <Provider capability="logger.error" with="./tag_error" args={{ name: "api" }}>
            <Provider capability="logger.error" with="./tag_error" args={{ name: "db" }}>
                <Call module="checkout" in={$in} />
            </Provider>
        </Provider>
    </Provider>
</Module>
```

- **`useContext(rules)` 与第二只读参数 `Context` 并存**：跨层级共享配置继续可用 `useContext(rules)` 读取最近一层 `<Provider context="..." value={...}>`；面向能力包装模块实例参数，`.zx` 默认导出函数可声明对象类型 `export type Context = { ... }` 并在第二只读参数接收 `(in: Input, ctx: Context): Output` / `(in: Input, { ... }: Context): Output`（禁止 `mut`、生成器与 `export extern "c"`，且禁止被普通 `<Call>` 直接调用），由 `<Provider capability="..." with="..." args={{ ... }}>` 在编译期常量内联或动态只读槽位冒泡注入，绝不污染第一业务参数 `in: Input`（旧 `{ $store }` 已彻底移除）。
- **容器式 `<Provider>...</Provider>` 与洋葱叠加（`PW-1..3` 已落地）**：`context`/`state`/`capability` 三种形态的 `<Provider>` 均支持包裹式容器（离开 `</Provider>` 自动恢复外层绑定，`$ctx.*` 跨块透明；保留无子节点自闭合 `<Provider ... />` 兼容）。`capability="cap.method"` 支持单方法直绑（未覆盖方法自动透传外层），`capability="cap"` 保持整组能力替换与缺失方法报错保护。统一 `with` 语义下，内层实现调用同能力时自动在编译期词法前缀环境单态化串接外层（洋葱叠加，跨 `.rx` 子模块同样生效），未调用同能力则直接覆盖截断；`useEffect` 自动继承所在 `<Call>` 的词法 `<Provider>` 栈，`TestTier` 摘要按层级保序并纳入 `.method` 与 `args`。

---

## 8. `ref` 与 `useRef`：对接外部指针

zray 语言中**不存在指针**。外部世界的指针和句柄统一表示为 `ref` 类型。zray 代码不能对 `ref` 解引用、做算术或读写它指向的内存，只能把它传回声明过的原生函数。`ref` 取代现有的 `opaque` / `mutable_opaque`。

### 8.1 声明

```zx
// db.d.zx
export declare ref Connection {
    ownership: owned,         // owned：zray 负责释放；borrowed：宿主保证存活时间不短于应用
    dispose: close,           // owned 时必填，编译器在生命周期结束时插入调用
    sync: false               // false：编译器生成互斥访问，或者禁止在 Parallel 分支中使用
}

export declare function close(conn: Connection): void

export declare capability Db {
    connect(io, url: string): Connection throws { ConnectionRefused },
    query(io, conn: Connection, sql: string): Row[] throws { QueryFailed }
}
```

需要 `io` 的原生函数声明在 `capability` 里，直接通过模块导出调用（例如 `import dbApi from "./db"` → `dbApi.query(...)`），调用方看不到 `io`，且能被 `<Provider capability="db" ...>` 替换；`close` 这类不需要 `io` 的函数可以是普通声明。

### 8.2 使用

```zx
// db.state.zx：应用级共享资源，和 slice 并列
import { createRef } from "std:state"
import dbApi, { close } from "./db"

export const db = createRef({
    init: () => dbApi.connect("postgres://…"),  // 第一次使用时惰性创建，并发安全的 once 初始化
    dispose: close                              // 应用结束时按获取顺序的逆序调用
})
```

```zx
import { useRef } from "std:state"
import dbApi from "./db"
import { db } from "./db.state"

export default function (in: Input): Output {
    const conn = useRef(db)

    return try dbApi.query(conn.current, in.sql)
}
```

- **宿主注入的 `borrowed` ref**：Zig 宿主在 `State.init(.{ .host_db = ptr })` 时提供；zray 从不释放它。宿主契约写进类型，初始化时检查。
- **局部可变单元**：`useRef<u64>(0)` 用于不参与快照和事务的计数等场景，与 React 相同。`T` **仅限标量、枚举和 `ref`**，写入立即生效、不随失败回滚，降为原子存取。复合数据必须放进 State。
- **ref 不能放进 slice**：Redux 要求 store 中的值可序列化，zray 同样把 ref 与可序列化的 State 分开。
- **外部字节缓冲**：宿主传入的 `u8[]` 带有生命周期类别（`request` 或 `app`）。把 `request` 类别的数据写入 State 时，编译器优先把分配重定向到 slice 区域；无法重定向时（数据来自宿主）要求源码显式写 `retain(x)`，不会隐藏复制。

### 8.3 `owned ref` 确定性自动释放与作用域 `createRef` / `<Provider ref="...">`（`SR-1..3` / `SR-2b` 已落地）

- **零新关键字自动析构（`SR-1..3`）**：不引入 `using` 或 `defer` 关键字。`.d.zx` 中的 `export declare ref Name { ownership: owned, dispose: closeFn, sync?: bool }` 静态绑定唯一的非抛错析构函数 `dispose: (x: Name) -> void`（`sync` 默认为 `false`）。
    - 普通局部 `const` 绑定与未返回的 RX `$ctx.*` 步骤只要包含 `owned ref`（直接持有、`T?` 包装，或嵌套在结构体/元组/数组中），均自动降为普通 Zig `defer`/`errdefer`，在块/循环迭代退出及 `throw`/`try` 早退时按严格 LIFO 顺序释放（零运行时、零引用计数、零动态表）。
    - 非 `dispose` 调用只读借用 `owned ref`；返回/移动转移所有权（保留 `errdefer` 或零堆开销栈上 bool 守卫 `var __zx_ref_live_* = true`）；显式调用已注册的 `dispose(x)` 提前消费且块退出不再重复关闭；覆写持有 `owned ref` 的 `mut` 或 `loop` 状态槽位时先释放旧句柄。
    - 静态拒绝：禁止 `copy(owned_ref)`、释放后使用（use-after-dispose）、重复释放（double-dispose），以及在 `parallelMap` 或 RX `<Parallel>` 分支间共享 `sync: false`（默认）句柄。
    - `zxc lint --semantic` 新增警告 `redundant-manual-ref-dispose-try`：当 `const [err, v] = try ...` 紧跟只对已注册 `owned ref` 调用 `dispose(...)` 并重抛 `err` 的 `if (err != null)` 分支时提示改用 `try!` 或交给编译器自动释放。
- **`createRef` 作用域与参数化形态（`SR-2`）**：
    - 纯作用域槽位（0 字节全局状态，无全局 `init`）：`export const currentTx = createRef<TxConn>({ dispose: closeTx })`
    - 参数化作用域工厂：`export const workDir = createRef({ init: (prefix: string) => fsNative.mkWorkDir(prefix), dispose: removeWorkDir })`
    - 现有全局单例 `createRef({ init: () => ..., dispose })` 保持支持，并可在 `<Provider ref="...">` 内被局部遮蔽。
- **RX `<Provider ref="...">` 包裹与自闭合形态（`SR-2` + `SR-2b`）**：
    - 包裹式 `<Provider ref="./db.state.currentTx" value={$ctx.begin_tx}> ... </Provider>` 或 `args={...}` 在 `</Provider>` 处按 LIFO 释放。
    - 自闭合 `<Provider ... />`（覆盖全部 4 种模式：`capability`、`context`、`state`、`ref`）按源码顺序仅作用于外围块后续节点（不提升到更早 `<Call>` 之前），并在外围块退出及 `<If>` 真分支内紧邻 `<Else>` 之前按 LIFO 清理。
    - 属性互斥：`ref` 仅可搭配可选的 `value` 或 `args`，严禁与 `capability`/`context`/`state` 混用。
    - 所有权与静态校验：`<Provider ref="..." value={$ctx.begin_tx}>` 接管 `$ctx.begin_tx` 所有权（Provider/块结束后不可复用）；对纯作用域或参数化 `createRef` 调用 `useRef` 时若无外围 `<Provider ref="...">` 编译报错；在 `<Provider ref="...">` 内注册的 `useEffect` 禁止捕获该短生命周期作用域 `ref`（防悬垂）；`<Parallel>` 外层 `<Provider ref="...">` 被多分支共享时要求 `sync: true`（分支内部各自声明允许 `sync: false`）。

---

## 9. 生命周期（完整版）

现有 Store 已经有一套生产级的生命周期与回收机制（Carbon 诊断 Stage 3A / S3-A1，代码在 `packages/genz/src/analysis/store/{epoch,regions,request,lifecycle,storage}`）。State **在这套机制上演进**，不另起炉灶。

```mermaid
sequenceDiagram
    participant Host as 宿主 / main
    participant Root as 根状态树
    participant Req as 请求
    participant Txn as Call 事务
    Host->>Root: init：各 slice 指向 .rodata 初值，注入 borrowed ref
    Req->>Root: 登记 ReaderSlot epoch，原子读取根指针，钉住跨 slice 一致快照
    Req->>Txn: 处理函数执行 hooks，写集暂存在请求 scratch
    Txn->>Root: 成功：获取提交锁，对最新状态求值 reducer/updater，promote 增量，原子发布新根
    Txn-->>Req: 失败：丢弃写集和排队的 effect
    Root->>Req: 提交后执行 useEffect 和 Listener
    Req->>Root: 请求 scratch 整块清零，ReaderSlot 置为 UNPINNED
    Root->>Root: 旧读者排空后重置退役池；dead > 2×live 时双缓冲疏散压缩
    Host->>Root: 应用结束：逆序 dispose owned ref，释放全部区域
```

| 步骤     | 现状（已实现）                                                                          | State 的变化                                                                                                    |
| -------- | --------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| 启动     | 按 Field 生成初值，`.rodata` 数据在 promote 时跳过                                      | 各 slice 初值整体生成到 `.rodata`；`createRef` 惰性创建；宿主注入 borrowed ref                                  |
| 请求开始 | 工作线程登记 `ReaderSlot.epoch`，`published.load(.acquire)` 读取单个 StoreCell          | 改为按所涉 Root 读取各自**一个根指针**，一次即可得到该 Root 下跨所有 slice 一致的快照                           |
| 执行     | RX 把 `$store.*` 作为 `in` 传入，ZX 通过 `{ $store }` 赋值                              | hooks 读取快照，写入进入 Call 写集（去函数化的 updater / action）                                               |
| 提交     | `commit_mutex` 内 promote 增量到 `regions[active]`，原子发布；一个 Call 最多一个 Object | 同一把锁内**对最新状态**求值纯 reducer/updater，结果直接分配在 State 区域；一个事务可写多个 slice，新根一次发布 |
| 提交后   | 无                                                                                      | 执行 `useEffect` 与 `createListener`；新派发的 action 进入新事务                                                |
| 请求结束 | `request_scratch.reset`，`ReaderSlot` 置 `UNPINNED`                                     | 不变                                                                                                            |
| 回收     | 旧读者排空后重置退役池；`dead > 2×live` 时 `evacuate_T` 双缓冲疏散                      | 不变；账本改为按 slice 独立，位置状态加 LRU 上界                                                                |
| 应用结束 | 释放区域                                                                                | 先按逆序 dispose owned ref，再释放区域；重启使用声明的初值，不恢复上次的值                                      |

---

## 10. 内存与回收

| 机制                                       | 状态                     | 说明                                                                                                                                                                         |
| ------------------------------------------ | ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 请求 scratch 每次清零                      | 已实现，沿用             | State 绝不接管请求 arena                                                                                                                                                     |
| 提交时增量晋升 `promote_T`                 | 已实现，沿用             | 来自 `.rodata` 和旧快照的指针零拷贝保留；只复制本次请求新分配的部分；`PtrForwardMap` 保持菱形共享                                                                            |
| 三纪元退役池 + 双缓冲疏散 `evacuate_T`     | 已实现，沿用             | 内存上限约 3×live                                                                                                                                                            |
| 提交时求值的 reducer 直接在 State 区域分配 | **新增（S1）**           | reducer/updater 在提交锁内运行，目标分配器就是 `regions[active]`，结果无需再 promote；reducer 抛错时已分配字节记入 `dead_bytes`                                              |
| 暂存区整块收编                             | **新增（S4，可选优化）** | 逃逸分析证明某块内存只承载流向 `setState` 的数据时，在独立的暂存 arena 中分配，提交时整块收编，避免逐字段 promote；证明失败则回落到 promote                                  |
| FBIP 原地写                                | **新增（S1）**           | 只对本事务内新分配、尚未发布的节点原地写；已发布节点对并发读者可见，**永远不原地改**。顺序模式下，旧快照在提交点之后若无任何存活借用（依赖 P0 所有权分析证明），也可原地更新 |
| 按 slice 记账                              | **新增（S4）**           | `live_bytes` / `dead_bytes` 按 slice 统计，某个 slice 的大量写入只触发它自己的疏散                                                                                           |
| 位置状态 LRU                               | **新增（S4）**           | `{ key, capacity }` 给位置状态设定上界                                                                                                                                       |

压缩会复制数据，但这种复制是为了**回收**，属于有所有权依据的必要复制，符合 Zero copy 契约。

---

## 11. 并发

| 方面             | 现状（已实现）                                                    | State 的变化                                                                                                                                                                     |
| ---------------- | ----------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 读               | 三纪元无锁快照，`ReaderSlot` 独占缓存行，`MAX_READER_SLOTS = 128` | 不变；工作线程数超过 128 时必须在编译期或启动期报错，不能静默共享槽位                                                                                                            |
| 写               | `commit_mutex` 串行提交                                           | reducer/updater 是纯函数，提交时对最新状态求值，**不丢更新，也不需要重试用户代码**。先保持互斥锁；flat combining（一个线程批量应用排队事务）作为 S5 的可选优化，有基准收益才启用 |
| 绝对值写入       | 无此概念                                                          | 编译器改写不了时，按所读 slice 的版本号检测冲突，抛 `StateConflict`；默认不自动重试                                                                                              |
| `Parallel`       | 只允许只读 `$store`，分支内禁止 setter                            | 按 effect 行判定：写入**不同 Root**、`Parallel` 写不同 slice 或可交换的 reducer（例如计数累加）直接并发放行，同 Root 写冲突编译报错                                              |
| 跨 Root 事务     | —                                                                 | 不同 Root 写提交各自独立、零锁竞争；`<Transaction>` 同时涉及多个 Root 时，编译器按固定规范 Root ID 顺序依次加锁并原子提交，绝不死锁                                              |
| 非 `sync` 的 ref | 无                                                                | 生成互斥访问，或禁止在并发上下文中使用                                                                                                                                           |
| 顺序模式         | —                                                                 | 应用没有任何并发入口时，编译器去掉原子操作和 epoch，退化为最简单的顺序代码                                                                                                       |

---

## 12. 事件与副作用（补齐事件订阅调度）

```zx
// notify.listener.zx
import { createListener } from "std:state"
import http from "std:http"
import cart from "./cart.state"

export default createListener({
    on: cart.actions.added,
    run: (action, api) => {
        try http.request({ ... })
    }
})
```

- `useEffect` 和 Listener 在**提交成功后**才执行，形成事务性 outbox：业务状态和外部通知不会出现“状态回滚了、通知却已经发出”的情况。
- `Emit` 标签接通 Listener，事件订阅从此可以运行。
- 持久化（比如快照写盘）由用户在 Listener 中通过 `std:fs` 显式实现，State 自身不落盘。

---

## 13. 性能设计与目标

| 场景         | 旧实现                                   | 新设计（预期）                                                              |
| ------------ | ---------------------------------------- | --------------------------------------------------------------------------- |
| 启动初始化   | 按 Field 生成初始化代码                  | 指向 `.rodata`，零成本                                                      |
| 读取         | 经 `in` 传入整个 Object                  | 借用快照字段，精确到路径                                                    |
| 标量更新     | 整个 Object 暂存后提交                   | 写集槽位 + 原地写                                                           |
| 集合追加     | 新数组 O(n)                              | 独占时原地 O(1) 摊销；共享时 RRB O(log n)                                   |
| selector     | 每次重算                                 | 版本号命中时 O(1)                                                           |
| 长期运行内存 | 约 3×live（三纪元 + 双缓冲疏散，已实现） | 保持约 3×live，另加位置状态容量上界；提交时求值的 reducer 减少 promote 复制 |
| 并发读       | 无锁快照（已实现）                       | 不变，并获得跨 slice 一致快照                                               |
| 派发         | —                                        | release 下直接静态调用 reducer，没有 action switch                          |
| 能力调用     | 隐式参数                                 | 单态化后与直接调用相同                                                      |

**验收方式**：严格先做小范围试点，再按 [WAY.md](../WAY.md) 扩面。每个阶段都必须过 `smoke_stage1.py` 的默认红线（RSS ≤ 1200 MB、墙钟 ≤ 12s、体积 ≤ 13 MB）。用户程序的 State 基准新增三项：单 slice 连续更新 10⁶ 次的 RSS 平台值、selector 命中率、多线程读吞吐。

---

## 14. 需要修订的 AGENTS.md 红线（已加注“待实现”，对应阶段落地后正式改写）

实现前现行红线继续有效。下表每一行在对应阶段新 `stage0` 晋升并验收后，由执行会话同步改写 AGENTS.md 与门禁脚本。

| 现有条款                                                                                          | 修订方向                                                                                                                                                                                         |
| ------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| “Store 边界”“ZX 无副作用原子化 + Store 承载运行时状态”：只能在 RX `setter={[$store…]}` 授权下更新 | 改为：只能通过 State hooks 更新；Module `<State>` 是能力边界；读写集合和 effect 行由编译器推断并强制检查；没有 hook 的 ZX 函数由编译器担保为纯函数                                               |
| 严禁 `mutable_opaque`；std 严禁导出 `mutable_opaque`                                              | 改为：真实外部句柄用 `ref` 声明（owned/borrowed、dispose、sync），`opaque` / `mutable_opaque` 关键字退役；genz 内部的 `AstSink` / `Lowering` 仍按 SH0-A 迁为纯 ZX，**不得**改换成 `ref` 继续保留 |
| “不得为只读选项添加 `.d.zx` getter 回调”                                                          | 保留，并补充：读取 State 一律用 `useState` / `useSelector`，禁止 getter                                                                                                                          |
| 门禁“`packages/{compiler,genz}/` `.store.rx` 净变 ≤ 0”                                            | 同步扩展为把 `.state.zx`、`createState`、位置 hook 也计入（`audit_wave.py`、`check_repo_rules.py`），防止把 compiler/genz 内部状态堆进 State                                                     |
| 四类越界写法                                                                                      | 新增一类：二等句柄逃逸、在条件中调用 hook、在纯上下文（`reducer`/`selector`/`updater`/文件内私有纯函数）或未授权边界中调用含 capability effect 的函数，这些已经是编译错误，lint 侧补齐提示       |
| “RX 编排与 ZX 原子逻辑”                                                                           | 保留，并补充：处理函数和自定义 hook 不得成为隐藏跨阶段调度的巨型总控；hook 只提供能力，不替代 RX 的阶段编排                                                                                      |

---

## 15. 实施方案（全部待实现）

这是一次跨 `compiler`、`genz`、`core`、`std`、`cli`、测试与门禁的大改动。本节先给出现状代码地图，再逐阶段写清改动点、生成形态、验收方式和注意事项，最后列出贯穿全程的注意事项。

### 15.1 排期位置与前置

- **前置**：P0 生命周期模型收口。S1 的 FBIP 原地写和 S4 的暂存区收编依赖其唯一性与逃逸分析。
- **顺延位置**：接在 [HANDOFF.md](自举执行计划/HANDOFF.md) §4 已登记的语言能力方案（ergonomics、整数拓宽、联合分派/字面量/查找、私有函数与 `walk`）**之后**。S0–S2 的编译器支持可以并入这些方案之后的下一次合并 Tier 2 晋升新 `stage0`。
- **与自举阶段的关系**：S6 存量迁移应**早于 SH-5.2**（`cli/{rx,watch,compilation}` 含 29 个 `.store.rx`），这样自举新写的 RX/ZX 直接使用 State 语法，避免迁移两次。
- **每阶段都是独立功能波**：和 P0 / ABI / 性能修复波分开，也不和其它语言能力方案混入同一未提交工作树。
- **回退红线**：任一阶段引发 RSS > 1.5x 或墙钟 > +3s，立即回退重设计，严禁带病扩面。

### 15.2 现状代码地图（2026-12-10 盘点）

| 层                   | 位置                                                                                                                                                                                                                                                                  | 规模                  | 作用                                                                                                                                              |
| -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| RX 结构校验          | `compiler/src/rx/features/store/schema`                                                                                                                                                                                                                               | 10 zx / 1 rx          | `<Store>/<Object>/<Field>` 结构规则：至少一个 Object、Type 在 Object 前、字段路径不重复                                                           |
| Store 定义与引用分析 | `compiler/src/rx/analysis/store/{access,bindings,initializer,layout,prepare,references,selection,type}`，以及 `registry.zig`（70 行）、`initializer.zig`（155 行）                                                                                                    | 55 zx / 12 rx / 2 zig | 装载定义、身份、初值求值、字段类型、Module `<Store from as>` 注册、`$store` 读取与 setter 授权                                                    |
| RX 程序与项目        | `compiler/src/rx/analysis/program/store`、`project/mixed/history/store`                                                                                                                                                                                               | 11 zx                 | 程序级 Store 槽、跨模块历史                                                                                                                       |
| ZX 前端              | `compiler/src/zx/frontend/parser/header/signature.zx`（`HeaderPhase.StoreOpen/StoreName/StoreClose` 解析 `{ $store }` 第二参数）；`lexer/contextual_words.json`（`store`、`allocator`、`io`、`process`、`concurrent`、`declare`、`transaction` 等）                   | —                     | 函数头与上下文关键字                                                                                                                              |
| ZX 分析与 IR         | `compiler/src/zx/analysis/analyzer/stores/{authorize,binding,read,resolve,slot,write_slot}.zx`；`zx/ir/canonical/stores/*`；`core/src/store_table`                                                                                                                    | 12 zx + core 表       | 授权（诊断 “Store setters require an authorized call context”）、槽解析、规范 IR                                                                  |
| 原生声明             | `compiler/src/zx/frontend/parser/native/**`（`parameters/injected.zx` 依次识别隐式 `allocator`/`io`/`process`，`modifiers.zx` 识别 `concurrent`）；`core/src/external_table`（`allocators`、`io`、`process`、`concurrent` 列）                                        | —                     | **S2 判定副作用的现成依据**                                                                                                                       |
| Zig 后端             | `compiler/src/backends/zig/{state,store_initializers}`                                                                                                                                                                                                                | 36 zx / 11 rx         | 状态绑定、初值选择与发布                                                                                                                          |
| genz 状态生成        | `genz/src/analysis/store/{adapter,begin,claim,epoch,lifecycle,objects,regions,request,state,storage,transaction}`                                                                                                                                                     | 171 zx / 22 rx        | StoreCell、`ReaderSlot`、`promote`/`evacuate`、提交（`maximum_store_changes = 1`、`MultipleStoreObjects`、`StoreNotWritable`）、Request、退役区域 |
| Gateway 宿主         | `genz/src/analysis/gateway/**`                                                                                                                                                                                                                                        | 184 zx / 19 rx        | 请求边界、epoch 进出                                                                                                                              |
| io 透传              | `genz/src/analysis/{allocator,binding}/**`（`uses_io`、`io_name`）                                                                                                                                                                                                    | —                     | 现有隐式 `io` 线程化                                                                                                                              |
| 门禁                 | `skills/codex-executor/scripts/audit_wave.py`                                                                                                                                                                                                                         | —                     | `compiler`/`genz` 下 `.store.rx` 净增阻断；unref 检查把 `*.store.rx` 视为自动根；std 中 `mutable_opaque`/原子操作正则                             |
| 测试                 | `packages/test/tests/rx/runtime/store`（78 个文件）、`rx/inference/store`（12）、`stores/loop`、`library/runtime/store`、`library_publish/fixtures/store`；构建步骤 `test-rx-state-app`、`test-rx-store-paths`；`packages/cli` 的 `test-stores`                       | —                     | 回归基线                                                                                                                                          |
| 存量使用             | 47 个 `.store.rx`（cli 29 / pkgs 1 / test 17）；含 `<Store from=` 的 RX 文件 cli 78 / test 56 / pkgs 1；`setter={[` 共 121 处；含 `$store` 的 ZX 文件 cli 53 / test 25 / pkgs 1                                                                                       | —                     | S6 迁移量                                                                                                                                         |
| 有副作用的 std       | 45 个需要 `io`/`process` 的函数：`fs` 23、`process` 9（其中 `getEnv` 归 `useEnv`）、`child_process` 3、`time` 3、`crypto` 2（迁入新模块 `std:random`）、`crypto/blake3` 1、`http` 1；另新增 `std:log`；导入方文件 `fs` 87、`process` 47、`child_process` 19、`http` 8 | —                     | S2 迁移量                                                                                                                                         |

### 15.3 各阶段实施细节

#### S0：语法接入，复用现有后端

**目标**：新写法能编译、能运行，生成物与旧写法等价；不改 genz 后端。

**改动点**

1. **`std:state` 虚拟模块**：在 `packages/std/modules.json` 中登记为编译器提供的虚拟模块（没有原生实现），接口写在 `packages/std/interfaces/state.d.zx`。`createState` 等用新的声明类别 `export declare intrinsic` 标注，编译器按“模块身份 + 名字”识别，不按名字猜。
2. **`*.state.zx` 文件类别**：模块装载器识别 `.state.zx` 后缀，作为 State 定义文件，与 `.store.rx` 一样参与模块图与 unref 自动根。`export default createState({...})` 在编译期求值，降为现有 `core/src/store_table` 中的一个 Store 定义：slice 对应一个 Object，`initialState` 的字段对应 Field。一个文件导出多个 `createState` 时，每个具名导出对应一个 Object。
3. **RX**：新增 `<State from as>` 标签（复用 `rx/analysis/store/references` 的注册逻辑）；`$state.<as>.<path>` 作为 `$store` 的新拼写进入同一读取分析；`<Dispatch action payload>` 降为一个合成的 Call。
4. **读写集合推断**：对每个 RX `Call.fn` 目标，沿 ZX 调用图收集 `useState` 读取与 `setState`/派发写入，**自动合成**等价的 `setter` 列表，交给现有授权检查（`zx/analysis/analyzer/stores/authorize.zx`）。推断结果超出 Module `<State>` 声明的范围即报错。
5. **派发在 S0 的语义**：reducer 降为普通纯 ZX 函数；`dispatch(a)` 降为“对调用开始时的快照求值 reducer，再走现有 setter”。在顺序执行下这与提交时求值等价；S0 期间禁止在 `Parallel` 中写入（现状本来就禁止）。
6. **单 Object 限制暂留**：推断出的写集合跨越多个 slice 时报错“多 slice 原子写入将在 S1 支持”，不在 S0 偷偷拆成多次提交。

**验收**

- `packages/test` 新增 `tests/state/**`，覆盖：计数器连续调用、不同别名共享同一身份、只读授权、失败丢弃、重启回到初值、写入超出 `<State>` 授权（反例）、跨 slice 写入（反例）。
- **生成物对照**：把 `cli/watch/driver` 复制为测试 fixture 并改写成新语法，与旧语法 fixture 的生成 Zig 做结构对照，除命名外应一致。
- 现有 Store 测试套件全部保持通过。

**注意**

- 自举源码在本阶段晋升前一律不改。
- 语义缓存、生成器指纹、Store 缓存版本号必须升级，否则增量构建会复用旧产物。
- `audit_wave.py` 的 unref 自动根要加上 `*.state.zx`，否则新文件会被误报为未引用。

#### S1：事务

**目标**：多 slice 原子提交、`<Transaction>`、提交时求值、去函数化、原地写、`createAdapter`。

**改动点**

1. **根指针**：在 genz `store/storage` 与 `store/epoch` 中，把“每个 Object 一个 `StoreCell.published`”改为“一个 `RootCell.published` 指向各 slice 指针组成的根结构”。提交时只路径复制根结构（O(slice 数) 个指针），读者读一次根指针即得一致快照。
2. **解除单 Object 限制**：`lifecycle/const.zx` 的 `maximum_store_changes` 与 `multiple.zx` 的拒绝逻辑改为“一次事务可写多个 slice”；`claim/invalidate.zx` 中“一次提交只发布一个 Object”的假设要一并修改。
3. **去函数化**：每个处理函数生成一个写集结构 `Txn_<fn>`（静态槽位）和一个 `apply_<fn>(next_root, txn)`；updater lambda 及其只读捕获降为“静态函数 + 捕获值结构”。`apply` 在提交锁内对**最新**状态运行，分配器直接用 `regions[active]`。
4. **绝对值写入改写**：数据流分析发现 `setX(f(x))` 中 `x` 来自同一 `useState` 时，改写为 updater；改写不了的，在根结构中为每个 slice 维护版本号，提交时比对，不一致则抛 `StateConflict`。
5. **`<Transaction>`**：组内维护一个私有的根草稿（写时复制），组内 Call 读草稿；组结束时把组内记录的 action/updater 日志在提交锁内**对最新状态重放**并一次发布。reducer 是纯函数，重放安全。
6. **FBIP**：只对本事务新分配、尚未发布的节点原地写；顺序模式下的额外原地写必须由 P0 所有权分析证明旧快照无存活借用。
7. **`createAdapter`**：基于已有的内建不可变 `Map`/`Set`（提交 d8d9e7ec7），表示为 `{ ids: K[], entities: Map<K, V> }`，提供 `addOne`/`upsertMany`/`removeOne` 等 reducer 与 `selectById`/`selectAll` selector。
8. **静态初值**：先核实现有初值是否已整体落在 `.rodata`（promote 已跳过 `.rodata`）；未整体落位的补齐。

**验收**：计数器应用 + watch/driver 试点；多 slice 原子性（读者不会看到半个事务）；`<Transaction>` 内失败整体丢弃；`StateConflict` 反例；`smoke_stage1.py` 默认红线。

**注意**

- 根指针多一次间接寻址，热路径要实测；如果回退，改用“每个 slice 独立 cell + 全局提交序号”方案。
- reducer 在锁内运行，**必须短小**；重计算放在处理函数中提前完成，再以 payload 派发。编译器对 reducer 内的 `loop` 规模给出提示。
- reducer 中途抛错时，已在 `regions[active]` 分配的字节计入 `dead_bytes`，且本事务不发布任何 slice。

#### S2：effect 推断与能力基础设施（已落地；无状态能力语法由下方 `S2-rev` 演进为 Effect Module 直调）

> **历史落地与 2026-12-13 演进说明**：S2（含多 Root 与 S2 收口）已建成 effect 行全自动推导、`.zxcir` 跨库传播、`export declare capability`、`<Provider capability=… with=…>` 静态单态化替换、`std:random` 与 `std:log` 模块及全仓裸函数清理。初版暂将无状态能力暴露为 `useFs`/`useClock` 等无参 hook；2026-12-13 修订为方案 A（**Effect Module 直调**），保留全部 S2 底层基础设施，并由下方 **`S2-rev`** 在 S3 收口后完成表层直调化与无参能力 hook 清理。

#### S2-rev：无状态能力改为 Effect Module 直调（2026-12-13 修订，紧接 S3 收口后、早于 S4/S5/S6）

**目标**：保留 S2 建成的 effect 行推导、`.zxcir` 传播、`<Provider capability=… with=…>` 单态化、`std:random`/`std:log` 与纯函数担保，撤销 `useFs`/`useClock`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useRandom`/`useLogger`/`useBlake3` 等无参能力 hooks，支持通过 `import fs from "std:fs"` / `import { readFile } from "std:fs"` 直接调用 `export declare capability` 操作。

**引导窗口两波执行顺序**：

1. **第一波（编译器直调支持 + 引导窗口双形态 + Tier 2 晋升 `stage0`）**：
    - 允许以模块命名空间或具名导出直接导入并调用 `export declare capability <Cap> { ... }` 内声明的操作（例如 `fs.readFile(...)` / `readFile(...)`），解析与代码生成直接复用现有 capability 分发（`io`/`process` 由编译器注入）并把 `<cap>` 自动写入推导的 effect 行；
    - `<Provider capability=… with=…>` 按推导的 effect 行对直接调用与跨模块传递调用做精准静态单态化替换（纯兄弟节点不克隆）；
    - 放开普通导出 ZX 辅助模块及 `if`/`loop` 体内直接调用 `capability` 操作（其 effect 自动向上传播），同时保持 `reducer` / `selector` / `updater` / 文件内私有纯函数对任何 hook 与非空 capability effect 的硬报错；
    - 在本波引导窗口内暂保留 `packages/std` 中的现有 `useFs` 等 hook 声明（自举源码本波暂不改用直调），在 `packages/test/tests/state/` 新增直调正反例、`Provider` 替换（含跨辅助函数与 `blake3UpdateFile`）、纯函数拦截与 E2E 测试，完成后执行 Tier 2 晋升新 `stage0`。
2. **第二波（全仓迁移 + 删除无参能力 `use*` hooks + Tier 2 晋升 `stage0`）**：
    - 基于新 `stage0` 结构化迁移 `cli` / `compiler` / `genz` / `test` 中所有 `const fs = useFs()` / `useClock()` / `useChildProcess()` / `useProcess()` / `useEnv()` / `useHttp()` / `useRandom()` / `useLogger()` / `useBlake3()` 调用为直接模块调用（如 `import fs from "std:fs"`），并清理因此成为冗余的 `{ fs: Fs }` 输入字段透传与 `cli/standard/fs/` 等纯转发封装；
    - 从 `packages/std/interfaces/**` 删除 `export declare hook useFs` / `useHttp` / `useProcess` / `useEnv` / `useChildProcess` / `useClock` / `useRandom` / `useLogger` / `useBlake3`（保留 `export declare capability`、`std:random`、`std:log`，以及 `useRequest`/`useSignal`/`useDeadline`）；
    - Tier 1 / State 测试全绿且 `smoke_stage1.py` 达标后再次晋升干净 `stage0`。

**验收**：单链路试点（直调 `std:fs` + 跨辅助函数 + `<Provider capability="fs">` + 分离编译 `.zxcir`）先行验证；全仓迁移后移除无参能力 hooks，Tier 2 三阶段不动点晋升新 `stage0` 且 RSS / 墙钟 / 体积满足红线。

#### S3：`ref` 与外部句柄

**改动点**

- `parser/native` 支持 `export declare ref X { ownership, dispose, sync }`；`compiler/src/zx/analysis/semantic/resolving/open_declaration.zx` 中 `opaque` / `mutable_opaque` 的处理改为 `ref`。
- genz 把 `ref` 降为类型化的外部指针；`createRef` 全局单例槽位挂在根结构上并做 once 初始化，应用 deinit 时按获取顺序逆序调用 `dispose`；纯作用域/参数化 `createRef` 与局部 `owned ref` 绑定（`SR-1..3` / `SR-2b`）通过 Zig `defer`/`errdefer` 与 `<Provider ref="...">` 按严格 LIFO 确定性释放（见 §8.3）；`sync: false` 默认禁止跨 `parallelMap` / `<Parallel>` 分支共享。
- `useRef<T>(标量)` 降为位置槽位中的原子单元。这些原子操作只出现在生成代码中，不放宽“RX/ZX/std 源码禁止原子原语”的红线。

**试点**：`packages/test/tests/native/references` 中的宿主句柄 fixture，以及 `cli/watch` 的子进程句柄。genz 内部的 `AstSink`/`Lowering` 由 SH0-A 迁为纯 ZX，**不得**改成 `ref` 保留。

**注意**：std 是否允许导出 `ref`（例如子进程句柄）在本阶段定案，并同步更新 `audit_wave.py` 的 std 正则。

#### S4：回收增强与位置状态

**改动点**：按 slice 独立记账与独立疏散；位置状态槽位（`useState(initial)`、`useReducer`、`useMemo`）挂在根结构的 `hooks` 分区，身份为 RX `<Call>` 位置 + hook 序号；`{ key, capacity }` 生成基于内建 `Map` 的有界 LRU 表；可选的暂存区整块收编（§10）。

**验收**：单 slice 连续更新 10⁶ 次的 RSS 平台值不高于现有 promote 路径；LRU 上界生效；疏散只影响被写入的 slice。

#### S5：并发写、事件与取消

**改动点**

- `Parallel` 分支按 effect 行判定冲突，替换现在的“一律禁止 setter”；
- flat combining 作为可选优化，必须有基准收益才启用；
- `useEffect` 与 `createListener` 在提交后由同一线程执行，新派发的 action 进入新事务；编译期检测监听图（action → listener → action）中的环，有环直接报错；
- `Emit` 接到 Listener；
- Gateway 宿主接入 `useRequest`、`useSignal`、`useDeadline`（http 请求选项已有 `timeout_ms`）；
- 工作线程数超过 `MAX_READER_SLOTS = 128` 时报错。

**验收**：HTTP Gateway 多线程读写基准；监听环反例；取消与超时用例。

#### S6：一次性迁移与收尾

**迁移规则**（结构化迁移工具 `zxc migrate state`，基于语义信息，严禁正则）

| 旧写法                                       | 新写法                                                                                                                                                       |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 一个 `.store.rx` 含 N 个 Object              | 同名 `.state.zx`，每个 Object 一个具名导出的 `createState`（只有一个 Object 时用默认导出）。**不把多个 Object 合并成一个 slice**，以保持各自独立提交的原语义 |
| Module 中的 `<Store from as>`                | `<State from as>`                                                                                                                                            |
| RX 中的 `$store.a.o`                         | `$state.a.o`                                                                                                                                                 |
| `setter={[…]}`                               | 删除，由推断合成                                                                                                                                             |
| ZX 函数头的 `{ $store }` 与 `$store.a.o = v` | 删除第二参数，函数体顶部插入 `const [_, setO] = useState(o)`，赋值改为 `setO(v)`                                                                             |

**收尾**

- 删除旧 Store 语法：`rx/features/store/schema`、函数头 `$store` 解析、`setter` 授权分析。内部的 `store_table` 等按 §15.4 的命名规则处理。
- 迁移测试 fixture 时**断言值保持不变**，不得放宽或删除断言。
- 同步修订：AGENTS.md 红线、`audit_wave.py`（`.state.zx` 计入原 `.store.rx` 防退化项）、`check_repo_rules.py`、`rx_design_doc.md`、`zx_design_doc.md`、`rules/RX开发约定.md`、`packages/skills/rx/编码约定.md`；归档 `2026-10-05/Store设计.md`。
- Tier 2 全量验收一次。

### 15.4 贯穿全程的注意事项

1. **内部命名冲突**：编译器内部已大量使用 “state” 指别的东西，例如 `genz/src/analysis/state`（244 个文件，ZX 值状态降级）、`loop` 的状态回调、`tests/language/statements/state_updates`。语言层叫 State，但编译器内部新代码统一使用 `app_state` 前缀；**禁止**把现有 `store` 目录机械改名为 `state`。`store_table` 等内部名要么保留，要么统一改为 `app_state_*`，二选一后全仓一致。
2. **引导窗口**：凡是自举源码要用的新语法，都需要“先支持、晋升 `stage0`，再迁移、再晋升”两步；窗口期内自举源码禁止使用新语法。
3. **缓存与指纹**：每个改变 IR 或生成物的阶段，都要升级语义缓存、生成器指纹和 Store 缓存版本号。
4. **性能红线**：State 改动主要落在用户程序生成路径，但 `cli` 自身大量使用 Store，编译 `cli` 的 RSS、墙钟和体积同样受影响，必须过 `smoke_stage1.py` 默认红线，不得放宽阈值。
5. **分离编译与库发布**：`library_publish/fixtures/store` 表明库可以携带 Store。新设计中库导出 slice 和 hook，由 `.zxcir` 自动携带 slice 声明与编译器推导的 effect 行（不在 `.zx` / `.d.zx` 中手写 `uses`）；跨库 slice 身份为“包名 + 规范路径 + slice 名”。
6. **零运行时审计**：生成物中不得出现动态注册表、字符串查找或通用解释循环；flat combining、LRU、去函数化的 `apply` 全部按类型静态生成；派发点直接静态调用 reducer，不生成 action `switch`。
7. **越界红线不放松**：生成代码中的原子与 arena 操作不受“用户层禁止”约束，但 RX/ZX/std 源码不得新增这类写法。
8. **诊断质量**：Hooks 规则、缺少 Provider、写集合超出 `<State>` 授权、二等句柄逃逸、监听环、`StateConflict`，每类都有独立错误码和修复提示，并进入 `zxc lint`。
9. **RX/ZX 分工**：处理函数与自定义 hook 不得演变成隐藏跨阶段调度的巨型总控，hook 只提供能力，不替代 RX 的阶段编排。
10. **测试基线**：S6 之前新旧语法并存，现有 Store 测试必须持续全绿；每阶段新增的正反例套件放在 `packages/test/tests/state/**`。
11. **文档节奏**：`packages/skills` 只在 S6 发布时更新；每阶段完成后勾选 [todos_self_hosted.md](todos_self_hosted.md) 并更新 HANDOFF。
12. **可回退**：每阶段独立提交、独立可回退；任一阶段触发回退红线，先回退再重设计，不带病进入下一阶段。

---

## 16. 非目标

- 不落盘、不做跨进程共享、不做重启恢复（与旧设计一致）。
- 不引入 GC 运行库或通用引用计数运行库；回收逻辑全部是按类型生成的普通 Zig。
- 不提供 `useStore`、`useCallback`、`useLayoutEffect` 等在 zray 中没有意义的 API。
- release 构建不包含 devtools 和时间旅行；它们只在 `zxc dev --trace-state` 下生成。
- 不引入 Go 式 `go f()` + channel；理由与替代方案见 [生成器方案](zx_generators_plan.md) §12。

---

## 17. 已定决策（用户 2026-12-10；2026-12-13 增补多 Root 与方案 A）

1. **命名**：`createState`（不用 `createSlice`）、`createAdapter`（不用 `createEntityAdapter`）、RX `<Provider>`（不用 `Provide`）。
2. **定义载体**：`*.state.zx` + `createState`，不保留 RX XML 的 `<Store><Object><Field>` 定义。
3. **不强制全局唯一 State Root（2026-12-13 增补）**：不强制整个应用只有一个状态根，可通过多个 `configureState` 与 RX `<Provider state={...} />` 按需随意创建和挂载多个独立 `RootCell`（各自拥有独立 `commit_mutex`、`regions[2]` 与纪元回收池，`<Parallel>` 写不同 Root 零锁竞争，跨 Root `<Transaction>` 按规范 Root ID 序加锁提交；未显式指定的 slice 继续归入默认隐式 Root）。
4. **有副作用的 std 模块（2026-12-13 修订为方案 A）**：无状态环境能力（`std:fs`、`std:http`、`std:process`、`std:child_process`、`std:time`、`std:random`、`std:log`、`std:crypto/blake3` `blake3UpdateFile` 等）不再使用 `useFs` 等无参能力 hooks，改为直接通过 `import fs from "std:fs"` 等 Effect Module 形式调用 `export declare capability` 操作；保留 `std:random`、`std:log` 与 `<Provider capability=…>` 静态替换，以及请求上下文 hooks（`useRequest` / `useSignal` / `useDeadline`）。
5. **导入方式（2026-12-13 同步修订）**：所有 hooks、State API 与效应模块操作均通过 `import … from` 显式导入（State/生命周期/`useRef`/`useContext` 来自 `std:state`，请求上下文 hooks 与无状态能力操作来自各自 std 模块），不做内置全局名，避免需要记忆大量内置名（§7.0）。
6. **位置局部状态的身份**：按 RX `<Call>` 位置 + hook 序号，等价于 React 的组件实例。
7. **排期**：登记进 [todos_self_hosted.md](todos_self_hosted.md)，接在已登记的语言能力方案之后，由 `/goal` 主控按 §15 执行。
8. **容器式 `<Provider>`、洋葱包装与第二只读参数 `Context`（`PW-1..3` 已落地）**：在保留 `useContext` 与自闭合 `<Provider ... />` 兼容的前提下，`<Provider>` 升级为可嵌套恢复的容器标签（`$ctx.*` 跨块透明），支持 `capability="cap.method"` 单方法直绑、统一 `with` 洋葱叠加与截断覆盖，以及通过 `<Provider ... args={{ ... }}>` 向 ZX 默认函数第二只读对象参数 `(in: Input, ctx: Context)` / `(in: Input, { ... }: Context)` 零成本静态/动态注入（`PW-3` 已晋升新 `stage0`）。
9. **零新关键字 `owned ref` 确定性释放与作用域 `createRef` / `<Provider ref="...">`（`SR-1..3` / `SR-2b` 已落地）**：不设 `using`/`defer` 关键字；局部 `const` 与未返回 `$ctx.*` 持有 `owned ref` 时按 LIFO 自动 `defer`/`errdefer` 释放，并支持纯作用域槽位与参数化作用域工厂 `createRef` 及 `<Provider ref="...">`（包裹与全部 4 种模式的自闭合顺序语义、块尾及 `<If>` `<Else>` 前 LIFO 清理，见 §8.3）。

---

## 18. 参考

- Redux Toolkit 2.x（`createSlice` → zray `createState`、`createSelector`、listener middleware、entity adapter）；React 19 与 React Compiler（自动记忆化、Hooks 规则）。
- Brachthäuser, Schuster, Ostermann. _Effects as Capabilities_. OOPSLA 2020（Effekt 的二等能力）。
- Xie, Leijen. _Generalized Evidence Passing for Effect Handlers_. ICFP 2021（Koka）。
- Reinking, Xie, de Moura, Leijen. _Perceus: Garbage Free Reference Counting with Reuse_. PLDI 2021；Lorenzen, Leijen, Swierstra. _FP²: Fully in-Place Functional Programming_. ICFP 2023。
- Tofte, Talpin. _Region-Based Memory Management_. 1997。
- Fraser. _Practical Lock-Freedom_（EBR）. 2004；McKenney, RCU。
- Hendler et al. _Flat Combining and the Synchronization-Parallelism Tradeoff_. SPAA 2010。
- Reynolds. _Definitional Interpreters for Higher-Order Programming Languages_（去函数化）. 1972。
- Stucki et al. _RRB Vector_. ICFP 2015；Bagwell. _Ideal Hash Trees_（HAMT）. 2001。
- TC39 Signals 提案（版本号驱动的细粒度失效）。
