# ZX 极简泛型设计与编译器实现方案（`LG-1..4` / `AR-14`）

> **定位**：在不引入 Trait 系统、`where` 约束、调用点 `<T>` 尖括号噪音、运算符重载或通用 `comptime`/反射（继续坚决拒绝 `M4-b`）的前提下，为 ZX 补齐**编译期去重单态化的极简容器与多态搬运泛型**（正式落地 `AR-14`），并同步打通 `index.zx` Barrel 对 `Seq` / `Cursor` 生成器函数的具名再导出。
> **核心价值**：让 `packages/kit`（双向链表 `LinkedList<T>`、有界缓存 `LruCache<K, V>`、索引优先队列 `MinHeap<T>`、前缀树 `TrieMap<V>`、空间树 `KdTree2d<T>` 等 24 类高级数据结构）对外提供**极简、自包含的单容器强类型接口**（彻底消除调用方手管平行载荷数组 `orders[]`、手写 `if (alloc.reused)` 覆写胶水以及 `emptyString`/`putString`/`putU64` 类型后缀分裂，净删 `60%+` 重复特化代码），对内依然保持 **100% SoA 热冷分列紧凑内存布局**，且单态化在进入 `genz` 前全部收敛为普通具体类型 IR，**`genz` 零泛型分支膨胀、Zero Runtime、零拷贝契约 100% 保持**。
> **关联文档**：[`packages/kit` 高级数据结构库与四方基准方案](zx_kit_data_structures_plan.md) · [架构整改方案 `AR-14`](zx_architecture_remediation_plan.md) · [终局自举任务清单](todos_self_hosted.md)

---

## 1. 背景与第一性原理取舍

### 1.1 实证痛点：完全无泛型时通用容器库的三大摩擦

在尝试完全不用泛型设计 `packages/kit` 的调用端代码时，暴露出三处直接损害可读性与工程维护的摩擦：

1. **双变量与覆写样板外泄给调用方**：原本应封装在双向链表或 LRU 内部的“空闲槽位回收判定（`if (alloc.reused) items[slot] = x else items = items.push(x).value`）”与载荷列 `items: T[]` 被迫暴露到每一处业务代码中，调用方跨函数传参或存入 `*.state.zx` 都得同时捆绑两份结构；
2. **标量快捷接口引发名字组合爆炸**：为缓解简单场景的平行数组负担，库作者不得不为每个容器复制 `emptyString`/`putString`、`emptyU64`/`putU64`、`emptyBytes`/`putBytes` 等同构重复代码；
3. **迭代器只能吐裸下标 `u32`**：`iterForward(list)` 无法直接产出业务元素 `Order`，破坏了流式管道 `.map(o => o.id)` 的直观性（同时实测还暴露出现行编译器 `index.zx` 尚不支持 `export { default as iterForward } from "./iter_forward"` 转发 `Seq<T>` 生成器函数）。

### 1.2 为什么全套重型泛型不可取，而“极简四铁律泛型”恰到好处？

Rust、C++ 与 Blood 的泛型之所以导致编译器前端与冷构建时间急剧膨胀，90% 的复杂度并不在“把 `T` 替换成具体类型 `Order`”，而在于：

- Trait / 接口层次、孤儿规则（Orphan Rules）、特化重叠判定与跨模块关联类型求解；
- 调用点 `f<A, B>(x)` 与小于号比较表达式 `(f < A), (B > (x))` 的词法/语法无限回溯歧义；
- 将未单态化的泛型类型一路穿透到后端布局与代码生成层。

在 zray 中，**通用容器多态根本不需要上述任何一项重机制**：

- 键值容器（如 `LruCache<K, V>`、`MultiMap<K, V>`、`BiMap<A, B>`）内部直接把 `K` 放进语言已内置的列式 `Map<K, u32>` / `Set<K>`，单态化替换为具体类型时，直接复用编译器现成的**结构化键合法性判定 `hashableKey`**（标量、`string`、`u8[]`、`enum` 及可哈希元组/结构体自动放行），**零 `Hash` / `Eq` Trait 语法**；
- 有序与空间容器（如 `MinHeap<T>`、`TopK<T>`、`IntervalTree<T>`、`KdTree2d<T>`）采用**“显式标量优先级/坐标 + 泛型载荷 `value: T`”**签名（如 `push(mut heap, priority, job)`），既把 `values: T?[]` 干净封装在容器内部，又**彻底省去 `Ord` Trait 与运行时逃逸比较闭包**。

---

## 2. 表面语法与四条极简铁律（半页纸完整规格）

### 铁律一：仅类型声明与函数定义头允许声明类型参数（`1..4` 个 `PascalCase` 参数）

1. **泛型类型声明（结构体别名、组合类型别名与标签联合）**：

```zx
export type LinkNode = { prev: u32, next: u32, active: bool }

export type LinkedList<T> = {
    nodes: LinkNode[],
    values: T?[],
    free: u32[],
    head: u32,
    tail: u32,
    count: u32
}

export enum LookupResult<V> {
    Hit(V),
    Miss
}
```

- 无载荷的纯单元 `export enum` 保持非泛型；带载荷的标签联合 `export enum` 支持 `<T, ...>` 类型参数；
- 禁止无限大小自指值环（如 `export type Bad<T> = { next: Bad<T> }`），继续由 `hasValueCycle` 统一拦截；
- 类型参数必须为 `PascalCase`、同一声明头内不重名、不遮蔽同模块已导入或已声明的顶层类型名，且必须在声明体或函数签名中至少出现一次（否则 `zxc lint` 与前端报 `unused-type-param`）。

2. **泛型函数声明（具名默认导出与文件内私有纯函数，同步统一具名多参/零参导出签名）**：

```zx
import type { LinkedList, LinkNode } from "./model"

export default function empty<T>(): LinkedList<T> {
    return {
        nodes: [],
        values: [],
        free: [],
        head: u32.max,
        tail: u32.max,
        count: 0
    }
}
```

```zx
import type { LinkedList, LinkNode } from "./model"

export default function pushBack<T>(mut list: LinkedList<T>, item: T): u32 {
    const old_tail = list.tail
    const node: LinkNode = { prev: old_tail, next: u32.max, active: true }
    const slot = allocSlot(list, node, item)

    if (old_tail != u32.max) {
        mut prev_tail = list.nodes[old_tail]

        prev_tail.next = slot
    } else {
        list.head = slot
    }

    list.tail = slot
    list.count += 1

    return slot
}

function allocSlot<T>(mut list: LinkedList<T>, node: LinkNode, item: T): u32 {
    if (list.free.is_not_empty) {
        const [rest, reused] = list.free.pop()

        list.free = rest

        if (reused.is_not_null) {
            list.nodes[reused] = node
            list.values[reused] = item

            return reused
        }
    }

    const [next_nodes, slot] = list.nodes.append(node)

    list.nodes = next_nodes
    list.values = list.values.push(item).value

    return slot
}
```

- **具名默认导出函数签名统一**：此前编译器已允许带 `mut` 的具名默认导出函数直接写多参数列表 `export default function fnName(mut st: S, req: R): Out`，而普通非 `mut` 默认导出函数仍被硬卡在单参数 `(in: Input): Output`。本次统一放开**所有具名默认导出函数**支持 `0..N` 个直接参数（如 `export default function empty<T>(): LinkedList<T>`、`export default function get<K, V>(cache: LruCache<K, V>, key: K): V?`），无需为非 `mut` 函数专门绕写 `Input = [A, B]` 元组拆包，同时自动合成等价模块级输入契约（`0` 参对应 `void`、`1` 参对应 `P1`、`2..N` 参对应元组 `[P1, P2, ...]`），使既有匿名 `(in: Input): Output`、ZX 多实参/元组调用、管道 `->` 与 RX `<Call in={[...]} />` 100% 向后无缝兼容（后续存量代码分批瘦身见 [存量 zray 代码简化改造方案 `GS-1..4`](zx_codebase_generic_simplification_plan.md)）。
- **泛型生成器与 Barrel 再导出打通**：支持返回 `Seq<T>` / `Cursor<Y, R?, N?>` 的泛型生成器函数（如 `export default function iterForward<T>(list: LinkedList<T>): Seq<T>`），并同步在编译器模块链接层打通 **`index.zx` Barrel 对普通及泛型生成器函数的具名再导出**（`export { default as iterForward } from "./iter_forward"`），使 `kit/linked_list` 等目录完全遵守 6 条 Barrel 规则，无需拆出额外的子路径导入。

### 铁律二：调用点严禁写 `<T>`，100% 双向自动类型推导

调用表达式保持与现有 `Map.empty()`、`Array.withCapacity(n)`、`json.decode(raw)` 完全一致的**零尖括号语法**：

- 在调用点手写 `empty<Order>()` 或 `pushBack<Order>(mut list, item)` 直接报语法诊断，提示移除调用点 `<...>`；从根源上杜绝 `<` 比较运算符与泛型调用实参之间的语法歧义。
- **双向合一（Bidirectional Type Unification）推导顺序**：
    1. **实参正向匹配**：将每个实参类型与对应形参类型模式递归合一（例如 `pushBack(mut list, order)` 从首参 `list: LinkedList<Order>` 直接绑定 `T = Order`，随后以此校验第二实参 `order` 是否兼容 `Order`，支持既有的标量无损隐式拓宽与 `string -> u8[]` 视图）；
    2. **目标类型反向推导**：对仅出现在返回值中的类型参数（如 `empty<T>(): LinkedList<T>`），从调用表达式所处的上下文期望类型反向合一（包括 `const list: LinkedList<Order> = empty()`、函数 `return empty()` 的声明返回类型、对象字面量字段目标类型、外层函数调用的形参期望类型）；
    3. **未决诊断**：若正反向合一完成后仍有未绑定的类型参数 `T`，精准报编译期诊断：`cannot infer type parameter 'T' in call to 'empty'; annotate the target binding type`。

### 铁律三：零 Trait / 零约束语法（刚性模板预检 + 实例化结构化复检）

1. **定义处刚性预检（Template Rigid Check）**：
    - 在分析泛型函数定义本身时，每个类型参数 `T` 被视为彼此不相容的**不透明刚性类型（Opaque Rigid TypeParam）**；
    - 允许的操作仅限与 `T` 内部结构无关的纯多态搬运与容器组合：绑定、传参、返回、构造/投影含 `T` 的已知泛型结构体或标签联合、可空 `T?`（`.is_null`/`.is_not_null`）、列表 `T[]` / `FixedArray<T, N>`（下标读写、`.push`/`.append`/`.pop`/`.slice`/`.with`/`.length`/`.is_empty` 等）、`Seq<T>` / `Cursor` `yield`、`copy(x)`，以及将 `T` 嵌入 `Map<T, V>` / `Set<T>` 或传给其他泛型函数；
    - 对裸 `T` 访问属性 `x.foo`、执行算术/位运算/大小比较（`x + 1`、`x < y`）或直接判等（`x == y`）在**泛型函数定义处**立即报错，不留到下游消费者踩坑。
2. **调用点单态化结构化复检（免 Trait 的编译期安全闭环）**：
    - **`Map`/`Set` 键合法性**：当模板内部将 `K` 用作 `Map<K, V>` 或 `Set<K>` 的键时，在单态化绑定具体 `K` 时直接调用现有 `hashableKey` 校验；若调用方传入不可哈希类型（如含嵌套 `Map` 的对象），在调用点精确指出哪个类型参数不满足 `Map` 键要求；
    - **单次所有权（Affine Ownership）与 `mut` 独占律**：当调用方把含 `Task`、`Cursor` 或 `owned ref` 的类型装入 `LinkedList<FileStream>` 时，单态化产出的具体函数实例照常流经现有 `ownership/check.rx` 与 `mut_check` `E1..E5`——若某泛型辅助函数内部调用了 `copy(item)`（如 `peekClone`），单态化器会在该调用点精确拦截仿射资源被复制，而在不调用 `copy` 的 `pushBack` / `popFront` / `moveToFront` 上正常放行并由 `SR-1` 自动生成确定性 `zx.drop` 销毁！

### 铁律四：边界具体化（守住 RX 纯单向 DAG、State 与 C-ABI 边界）

- **RX 编排层、State 切片与 `extern "c"` 边界不引入未绑定类型参数**：
    - `.rx` 文件的 `<Args in={...} out={...} />`、`*.state.zx` 中的状态字段以及 `export extern "c"` 签名只能引用**已填满具体类型实参**的实例化类型（例如 `<Args in={Order[]} out={Order[]} />` 或 State 字段 `sessions: LruCache<string, Session>`）；
    - RX `<Call fn="..." />` 可以直接调用无 `mut` 形参的公开泛型 ZX 函数（如 `<Call fn="kit/trie_map.longestPrefix" in={[$state.routes, $in.path]} />`），因输入与输出端类型均已在 RX 流推导中具体化，链接前直接一步单态化为具体函数 ID；
    - 禁止泛型函数直接或间接形成跨实例无限类型膨胀递归（如 `fn bad<T>(x: T) { bad([x]) }`，单态化器设置静态嵌套深度硬上限 `MAX_MONO_TYPE_DEPTH = 16` 编译期阻断）。

---

## 3. 编译器与 `genz` 第一性原理实现架构

整个实现遵循**“前端模板化、中端按需去重克隆、`genz` 100% 零感知具体类型直通”**三段式设计，最大化复用仓库现有基础设施：

```mermaid
flowchart TD
    P["1. 前端解析 + Format/Lint (TypeParamDecl / TypeArgs / 具名多参导出)"] --> S["2. 语义类型表与刚性模板预检 (Kind.TypeParam + 模板写入 .zxcir)"]
    S --> U["3. 调用点双向类型合一 (unify 实参 + 目标期望类型 -> 具体 subst[])"]
    U --> M["4. 按 (template_id, subst[]) 全局去重克隆 (复用 remap_cap_types 重映射)"]
    M --> V["5. 具体实例标准校验 (hashableKey + affine ownership + mut_check E1..E5)"]
    V --> G["6. genz 后端零改动直通 (100% 具体类型 IR -> 内联 / bounds / LayoutAbiTable)"]
```

### 3.1 前端语法、格式化与 Lint 单一事实源（`packages/{compiler,lint}`）

1. **AST / 类型树扩展（`packages/compiler/src/zx/frontend/parser/`）**：
    - `types/` 与顶层声明解析器支持 `export type Name<T1, T2> = ...` 的类型形参区间，并在 `resolving/node.zx` 支持用户自定义参数化类型引用 `Name<A, B>`（校验实参个数与模板形参个数严格一致）；
    - 函数头解析器支持 `export default function name<T1, T2>(p1: P1, ...): R` 与文件内 `function helper<T>(...): R`（含 `Seq<...>` / `Cursor<...>` 返回类型）；
2. **`zxc format` 与 `zxc lint` 同步（`packages/lint/src/`）**：
    - `zxc format` 规范化输出紧贴标识符的 `<T, U>`（无前导空格、逗号后单空格，遵守 90 列换行规则）；
    - `zxc lint` 校验类型参数 `PascalCase` 命名、拦截未使用的类型参数（`unused-type-param`）以及拦截调用点误写的 `<...>`。

### 3.2 `TypeTable` 模板驻留与 `.zxcir` 跨包序列化（`packages/{core,compiler}`）

1. **`Kind.TypeParam`（`packages/core/src/type_table/`）**：
    - 在 `TypeTable` 增加局部占位种类 `Kind.TypeParam`（`first = param_ordinal`），**严禁泄漏进最终落入 `genz` 的具体函数表**；
    - 泛型类型别名/结构体（如 `LinkedList<T>`）记录为 `TypeTemplate { param_count, body_type_id }`；当外部写 `LinkedList<Order>` 时，在 `semantic/resolving/` 即时将 `Kind.TypeParam(0)` 替换为 `Order` 的具体 `type_id` 并通过 `intern` 驻留为普通 `Kind.Object`（多次书写 `LinkedList<Order>` 命中同一具体 `type_id`，与手写非泛型 `OrderLinkedList` 在类型表层面逐比特等价）。
2. **跨模块与预编译包 `.zxcir` 持久化**：
    - 含类型参数的公开泛型函数与泛型类型模板随模块接口写入语义缓存与 `.zxcir` 库产物（支撑 `packages/kit` 作为独立工作区包或预编译库被任意应用包导入单态化）；
    - 顺带在模块导出解析（`zx/modules/` 与 `rx/analysis/project/`）放开 `index.zx` Barrel 对 `is_generator_module`（`Seq` / `Cursor`）的具名再导出转发，直接关联至原生成器模块元数据。

### 3.3 双向类型合一与全局去重单态化引擎（复用 `remap_cap_types` 底座）

1. **轻量合一器 `unify_type_params.zx`**：
    - 输入：`param_count`、形参模板类型列表、实参具体类型列表、可选返回期望类型 `expected_out_type?`；
    - 沿 `Object` / `Tuple` / `List` / `Optional` / `Map` / `Set` / `TaggedUnion` / `Seq` / `Cursor` 递归匹配 `Kind.TypeParam(idx)`：首次绑定写入 `subst[idx]`，重复出现时校验类型一致（或满足既有无损标量拓宽规则并收敛至宽类型）；
    - 检查 `subst[0..param_count]` 全部非空且满足 `MAX_MONO_TYPE_DEPTH = 16` 深度守卫。
2. **全局去重单态化克隆（泛化 `packages/compiler/src/rx/analysis/context/{plan_cap_clones,remap_cap_types}.zx`）**：
    - 编译器现已拥有成熟的跨调用图函数体克隆与 `Expressions`/`Symbols` 类型表批量重映射管线（原用于 `<Provider>` 能力与错误集单态化）；
    - 将 `remap_cap_types.zx` 扩展为支持 `TypeParam -> ConcreteTypeId` 映射：以 `(origin_module_id, template_fn_id, subst_type_ids[])` 计算唯一实例键，命中已有实例直接复用 `cloned_fn_id`；未命中时克隆模板 `Expressions`/`Symbols`（递归单态化其内部调用的子泛型函数，如 `pushBack<Order>` 自动单态化同文件私有的 `allocSlot<Order>`），再对克隆出的具体 IR 运行标准 `hashableKey`、`ownership` 与 `mut_check` 校验，最后登记为普通具体函数。

### 3.4 `genz` 零侵入与性能保证

- 所有未被任何调用点实例化的泛型模板函数在进入 `genz` 前直接裁剪（零死代码体积）；
- 进入 `genz` 的每一个单态化实例均只含 100% 具体类型，因此：
    - `MVS-3`/`MVS-5` 单一所有者 `24B` 切片 ABI、`mut` `*T` 单寄存器指针直降与覆写确定性 `zx.drop` 原样生效；
    - `BT-12` 区间边界证明器、`BT-22` 纯叶子小函数自动内联以及未来 `BT-26` `LayoutAbiTable` 无需任何修改即可穿透单态化后的 `kit` 函数！

---

## 4. 分阶段实施与量化验收计划（`LG-1..4`，收口 `AR-14`）

> **实施纪律**：等待当前在途 `SR-1..4` 提交干净后独立推进（先于 `packages/kit` `KIT-1..5`，与删 Zig 自举迁移严格分离；`LG-3` 晋升新 `stage0` 前自举编译器自身源码不使用新泛型语法；不含官网 `packages/website/`）。

### `LG-1`：前端语法解析、具名多参默认导出统一、Barrel 生成器再导出与 `format`/`lint` 支持

- **并发轨道（2 轨严格互斥）**：
    - **轨 A**（`--owns`: `packages/core/src/type_table/`, `packages/compiler/src/zx/{frontend/parser,analysis/semantic/resolving,modules}/`）：支持 `export type Name<T, ...>`、`Name<Arg, ...>` 类型实例化驻留、`export default function name<T, ...>(...): R`（同步放开非 `mut` 具名默认导出函数的 `0..N` 直接参数签名）与私有 `function helper<T>(...): R` 解析，并打通 `index.zx` Barrel 对 `Seq` / `Cursor` 生成器函数的具名再导出；
    - **轨 B**（`--owns`: `packages/lint/src/`, `packages/test/tests/{formatting,lint,generators}/`）：`zxc format` `<T, U>` 幂等排版、`zxc lint` `PascalCase` 与 `unused-type-param` / 调用点禁写 `<T>` 检查，以及 Barrel 再导出 `Seq<T>` 端到端单测。

### `LG-2`：刚性模板预检、`.zxcir` 跨包模板持久化、双向合一推导与全局去重单态化

- **前置**：`LG-1` `[x]`。
- **并发轨道（2 轨严格互斥）**：
    - **轨 A**（`--owns`: `packages/compiler/src/zx/analysis/analyzer/`, `packages/compiler/src/zx/{ownership,analysis/mut_check}/`）：落地定义处 `Kind.TypeParam` 刚性模板预检、调用点实参与目标期望类型的双向合一器 `unify`、递归无限膨胀深度守卫（`MAX_MONO_TYPE_DEPTH = 16`）以及单态化具体实例上的 `hashableKey` / `ownership` / `mut_check` 复检；
    - **轨 B**（`--owns`: `packages/compiler/src/{zx/modules/artifact,zx/modules/compiled,library/interface,rx/analysis/context,rx/analysis/project}/`）：打通泛型类型与函数模板在语义缓存及 `.zxcir` 中的编解码，复用类型重映射管线实现跨文件/跨 `pkg.yaml` 包全局按具体类型元组去重单态化（含泛型 `Seq<T>` / `Cursor` 生成器与 RX `<Call>` 具体边界调用）。

### `LG-3`：三阶段自编译不动点、新 `stage0` 晋升与零退化/全边界验收

- **前置**：`LG-1` + `LG-2` `[x]`。
- **执行与验收标准**：
    1. 清缓存完成单分区 `ReleaseSmall` `stage0 -> stage1 -> stage2 -> stage3` 逐字节一致，3× 空载 `smoke_stage1.py` 墙钟 `<= 12.0s`、峰值 RSS 与 `zxc-bootstrap` 二进制体积相对动工前无退化，晋升新 `stage0`；
    2. 补齐完整正反例测试套件：多类型参数 `<K, V>`、仅返回值靠左侧标注推导（`const xs: Box<Order> = empty()`）、跨 `pkg.yaml` 包多模块同类型实例全局只生成 1 份函数符号断言、将 `owned ref` / `Task` 装入泛型容器在无 `copy` 路径自动 `defer` 回收而在含 `copy` 泛型函数上编译期精准拒收、非法 `Map` 键调用点报错、无法推导 `T` 报错、无限类型膨胀递归报错。

### `LG-4`：仓内语言规范（`<=` 半页极简说明）同步与 `AR-14` 收口

- **前置**：`LG-3` `[x]`。
- **执行内容**：在根 `SKILL.md`、`rules/代码规范.md` 与 `docs/zx_design_doc.md` 增补不超过半页的极简泛型四铁律与具名导出函数规则，接入 `doc_examples_drift_test.ts` 防漂移校验（不含官网 `packages/website/`），正式勾选 `[x] AR-14` 并直接进入 `packages/kit`（`KIT-1..5`）实施。
