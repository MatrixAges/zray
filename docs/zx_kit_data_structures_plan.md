# `packages/kit` 全景高级数据结构库、持久化时间旅行（Undo/Redo）与四方基准反哺编译器方案（`KIT-1..7`）

> **定位**：基于 [ZX 极简泛型方案（`LG-1..4` / `AR-14`）](zx_lightweight_generics_plan.md)，在 `packages/kit` 构建一等纯 ZX 高级内存数据结构、图论算法与持久化时间旅行（Undo/Redo）标准工具包（`name: kit`）。全面对齐并取长补短整合五大标杆体系：
>
> 1. **[mnemonist](https://github.com/yomguithereal/mnemonist)**（经典容器、低层紧凑/稀疏结构、全文/模糊检索、空间/度量树、概率/简洁结构）；
> 2. **[data-structure-typed](https://github.com/zrwusa/data-structure-typed)**（保序链表字典 `LinkedHashMap`、跳表 `SkipList`、树状数组 `FenwickTree`、懒标记线段树 `SegmentTree`、稠密矩阵 `Matrix`）；
> 3. **[js-sdsl](https://github.com/js-sdsl/js-sdsl)**（C++ STL 级有序关联容器 `OrderedMap` / `OrderedSet`，带 `lowerBound` / `upperBound` 范围迭代与第 `k` 名次统计）；
> 4. **[graphology](https://graphology.github.io/)**（有向/无向/混合/重边通用图容器 `Graph<K, N, E>` + CSR 快照 + 遍历/DAG 拓扑/Tarjan 强连通/$k$-Core/Dijkstra/A\*/PageRank/Louvain 社区发现）；
> 5. **[Immutable.js](https://immutable-js.com/)** 核心持久化思想（结构共享 32 路位图压缩 **HAMT `PersistentMap`/`PersistentSet`**、32 路位分区 + 尾块缓冲 **Vector Trie `PersistentVec`**、持久化共享链栈 **`PersistentStack`**、世代号 `owner_tx` 原地批量事务 **`withMutations` 等价批处理**，以及开箱即用的有界时间旅行撤销/重做控制器 **`History`**）。
>
> **去重原则**：凡语言核心或 `packages/std` 已原生提供、或已被 `kit` 内硬件更优的超集结构完全覆盖的能力，一律明确列入 §2 豁免对照表，绝不重复造同质轮子；扣除豁免项后，全包共收敛为 **6 大领域、37 个高内聚导出子模块**。
> **核心使命（四方基准探针反哺编译器与 `genz`）**：针对全部 37 类结构同步构建**同算法、同内存布局、同确定性输入**的 **`zray` / `Blood` / `Zig` / `Rust` 四方同构隔离基准**，严格执行 [Blood as Teacher](blood_as_teacher.md) 达标标准（空闲独立隔离测量、四方黄金校验和 `0` 偏差、`zray fast` 中位耗时相对 `Blood` / `Zig` / `Rust` 全面 **`<= 1.06x`**、峰值 RSS **`<= 1.50x`** Blood），以主动暴露并从第一性原理修复 `zxc` 编译器与 `genz` 代码生成短板（严禁在 `kit` 源码写扭曲规避写法）。

---

## 1. 核心架构：极简泛型单容器表面 + 内部 SoA + 零 GC 扁平池化结构共享

### 1.1 可变容器：表面极简 `Container<T>`，内部 100% SoA 热冷分列

依托 [zx_lightweight_generics_plan.md](zx_lightweight_generics_plan.md) 四条极简铁律（仅声明头带 `<T>`、调用点零 `<T>` 自动推导、零 Trait 约束语法、编译期去重单态化）：

- **纯拓扑/序列/前缀结构**：内部将 **8 字节紧凑拓扑热列**（如 `LinkNode = { prev: u32, next: u32, active: bool }`，空哨兵 `u32.max`）与 **载荷冷列 `values: T?[]`** 及 **空槽回收栈 `free: u32[]`** 封装在单一泛型容器内部；调用方彻底告别双数组与覆写胶水，而 CPU 摘链、挪头、跳转依然只扫 8 字节紧凑热列。
- **哈希与有序键值结构**：哈希键在单态化时直接复用编译器内置 `Map` 的结构化 `hashableKey` 校验（零 `Hash`/`Eq` Trait）；有序结构（`OrderedMap<K, V>`、`OrderedSet<K>`、`SkipList<K, V>`）在单态化时静态支持全部内置可比较键（`i64`/`u64`/`u32`/`f64`/`string`/`u8[]` 及可比较标量元组，零 `Ord` Trait）；优先队列与空间树采用“显式标量优先级/坐标 + 泛型载荷 `T`”，彻底省去运行时逃逸比较闭包。

### 1.2 时间旅行与 Undo/Redo：无 GC、无原子 `Arc` 的扁平池化持久化结构共享设计

`Immutable.js` 在 JS 中依赖 V8 垃圾回收器管理跨历史版本共享的树节点指针，Rust `im` 库则依赖每个节点独立堆分配加 `Arc` 原子引用计数（每次克隆路径承受多层原子指令与缓存未命中）。在**无 GC、无裸指针、无隐藏运行库**的 zray 中，`packages/kit` 采用硬件效率更高的 **“扁平节点池结构共享 + 世代号 `owner_tx` 局部原地批处理（`withMutations`）+ DAG 非原子差量即时回收”** 三合一架构：

1. **零指针扁平池化结构共享（HAMT & 32 路 Vector Trie）**：
    - **`PersistentMap<K, V>` / `PersistentSet<K>`（32 路位图压缩 HAMT）**：所有历史版本共享同一个连续节点池：内部节点仅存 `bitmap: u32`（标记 32 个分支槽位哪些存在）、`base_offset: u32` 与 `owner_tx: u32`；定位分支通过单条硬件指令 `(node.bitmap & ((1 << bit) - 1)).ones_count`（`POPCNT`）一步算出紧凑偏移。在 10 万条记录上执行单次 `set` / `delete`，只需沿 `5` 比特一组复制 **3–4 层** 极小内部节点（< 200 字节），其余 **99.9%+** 未改动子树直接通过 `u32` 节点下标零拷贝共享；每个历史快照本身只是一个 **12 字节** 的纯值句柄（`{ root: u32, size: u32, tx: u32 }`），压入历史栈几乎零内存成本。
    - **`PersistentVec<T>`（32 路位分区 Vector Trie + 32 元素尾缓冲，对标 `Immutable.List`）**：按 5 比特分层（深度 4 即可容纳 3,355 万元素），同时保留 Clojure 式 32 元素直达尾块（Tail Optimization），使 31/32 的尾部 `push` / `pop` 直接命中尾块达到摊还 `O(1)`，随机按下标读取/单点不可变更新仅需 `O(log₃₂ N)` 路径复制。
    - **`PersistentStack<T>`（对标 `Immutable.Stack`）**：扁平池化单向共享链节点，`push` / `pop` / `peek` 严格 `O(1)`，分叉历史天然共享公共栈底。
2. **批量修改事务（对标 `Immutable.js` `withMutations` / `asMutable` → `asImmutable`）**：
    - 连续高频修改（如一次鼠标拖拽连续更新画布上 500 个节点的坐标，或一次批量导入 1,000 条记录）若每步都生成路径快照，会产生大量无人读取的中间节点。
    - `PersistentMap`、`PersistentSet` 与 `PersistentVec` 统一内置**世代号事务批处理（`beginBatch` → 连续 `*Mut` 原地修改 → `commitBatch`）**：
        - `beginBatch` 分配新的递增事务世代号 `tx_id` 并返回可变草稿游标；
        - 在同一事务内，**首次**触碰旧历史共享节点（`node.owner_tx != tx_id`）时执行一次路径复制并将新节点标记为 `owner_tx = tx_id`（确保所有旧历史快照 `100%` 不被篡改）；
        - 同一事务内后续第 `2..N` 次触碰任何已带 `owner_tx == tx_id` 的节点时，**直接原地修改节点与叶子槽位，零二次路径拷贝、零多余分配**；
        - `commitBatch` 仅将池的 `next_tx` 加 `1`，即在 **`O(1)` 时间（单次整数自增）**将整批修改冻结为一个不可变终态快照，在历史栈里只留下一条干净的撤销点！
3. **无 GC 下的确定性 `O(log₃₂ N)` 历史差量回收（彻底杜绝长期编辑内存泄漏）**：
    - 持久化树每次路径复制只能从新父节点指向更老的子节点，在数学上构成严格无环的 **DAG（绝不可能产生引用环）**；
    - 节点池内部维护一条紧凑的**普通非原子整数计数列 `rc: u32[]`**（无多线程原子总线锁开销）与 `free_nodes: u32[]`；当 `History` 因新编辑清空 `future` 重做分支、或因超出 `max_history`（如保留最近 200 步）淘汰最老的 `past` 快照时，调用 `releaseSnap` 沿被淘汰根递减 `rc`——一旦遇到 `rc > 0`（仍被其他存活快照共享的子树）立即剪枝停止，**只精确回收该步独有的那几个差量节点归还 `free_nodes`**，全程零 GC 停顿、稳态内存严格有界。
4. **开箱即用的时间旅行控制器 `kit/history`（补齐 `Immutable.js` 未内置的顶层 Undo/Redo 状态机）**：
    - 对标 `Immutable.js` 社区标准 `{ past, present, future }` Record 模式，提供与上述持久化容器原生联动的 `History` 管理器：支持 `commit`（自动清理并回收被覆盖的 `future` 分支，超 `max_history` 自动回收最老 `past` 快照）、`undo`（`O(1)`）、`redo`（`O(1)`）、`jumpTo(step_index)`（`O(1)` 任意历史时间点穿梭）、`canUndo` / `canRedo` / ` timelineLength`，可直接放入 zray `*.state.zx` 驱动编辑器、画布、表格或状态回放调试器。

```mermaid
flowchart TD
    G["LG-1..4: 极简泛型 + Barrel 生成器再导出 + stage0 晋升"] --> M["packages/kit: 6 大领域 37 类纯 ZX 高级数据结构 + 图论 + 持久化时间旅行"]
    M --> B["四方同算法同布局隔离基准 (zray vs Blood vs Zig vs Rust)"]
    B --> C{"全项耗时 <= 1.06x 且 RSS <= 1.50x 且四方校验和一致?"}
    C -->|"存在 > 1.06x 或多余分配"| D["导出生成 .zig 与汇编定位编译器/genz 根因"]
    D --> E["KIT-6: 第一性原理修复 compiler / genz (严禁扭曲 kit 业务代码)"]
    E --> B
    C -->|"37 类全部过线"| R["KIT-7: 固化 benchmarks/receipts 回执与 Tape 随机时间旅行/图论对拍"]
```

---

## 2. 五大参考源去重与豁免对照表（“已存在或有更优替代则不重复实现”）

| 上游仓库中的结构                                                                       | 来源仓库                                       | 处置结论与替代依据                                                                                                                                                                                                                      |
| :------------------------------------------------------------------------------------- | :--------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Map` / `HashMap` / `Set` / `HashSet`                                                  | `js-sdsl`、`data-structure-typed`、`mnemonist` | **跳过**：语言核心已内置 64B 对齐列式 `Map<K, V>`（Wyhash + 16B `UmbraStr`）与 `Set<T>`；抗 HashDoS 已有 `std:secure_map`                                                                                                               |
| `Vector` / 普通 `Stack` / `FixedStack` / 普通 `Queue` / `LinkedListQueue`              | `mnemonist`、`js-sdsl`、`data-structure-typed` | **跳过**：动态数组与栈已由内置 `T[]` 与栈定长 `FixedArray<T, N>` 零开销提供；先进先出与双端队列统一由环形掩码 `kit/deque`（`O(1)`，缓存远优于链表队列）覆盖                                                                             |
| `SinglyLinkedList`                                                                     | `data-structure-typed`、`mnemonist`            | **跳过**：顺序遍历劣于 `T[]`/`Deque<T>`，按句柄 `O(1)` 摘插被内部 8B 紧凑 SoA `kit/linked_list`（双向链表）完全包含                                                                                                                     |
| `DefaultMap` / `DefaultWeakMap`                                                        | `mnemonist`                                    | **跳过**：ZX 已内置零闭包单次哈希探测投影 `mut v = m.get(k) ?? init`；zray 无 GC 故不设 `WeakMap`                                                                                                                                       |
| `HashedArrayTree` / 稀疏压缩位集                                                       | `mnemonist`                                    | **跳过**：压缩稀疏位图已由 `std:bitset`（RoaringBitmap）实现；稠密位集 + `rank`/`select` 由 `kit/bit_vector` 覆盖                                                                                                                       |
| `BST` / `AVLTree` / `RedBlackTree` / `TreeMap` / `TreeSet` / `TreeMultiMap` 多套同质树 | `data-structure-typed`、`js-sdsl`              | **收敛合一**：不重复维护 BST/AVL/RB 三套指针二叉树，统一收敛为缓存友好的 **`kit/ordered_map`** 与 **`kit/ordered_set`**（扁平节点池 B-Tree / 平衡名次树，同时覆盖有序范围迭代与第 `k` 小秩统计），辅以随机结构 **`kit/skip_list`** 对照 |
| `PriorityQueue` / `FibonacciHeap`                                                      | `js-sdsl`、`data-structure-typed`、`mnemonist` | **超集替代**：指针斐波那契堆常数大、缓存差，统一由 **`kit/heap`**（4 叉索引堆 `MinHeap<T>`/`MaxHeap<T>`，支持 `O(log₄ N)` `updatePriority`/`decreaseKey`/`remove`）替代                                                                 |
| `graphology-layout-*` / `sigma.js` 渲染绑定                                            | `graphology`                                   | **跳过 UI 渲染层**：`kit/graph` 专注内存图容器与全部核心图论分析算法，不包含前端画布坐标渲染插件                                                                                                                                        |

---

## 3. 调用端极简体验标杆示例（含持久化时间旅行与 `withMutations` 批量拖拽）

### 3.1 持久化 HAMT + `beginBatch`/`commitBatch`（`withMutations`）+ `History` 时间旅行 Undo/Redo

模拟一次画布编辑：先单步添加节点（留下历史点 1），再在一次拖拽手势中用事务批量连续修改 500 次节点坐标（全程原地覆写，只在历史栈留下干净的历史点 2），随后一键 `undo` 回到拖拽前、再 `redo` 恢复：

```zx
import { commit, createHistory, redo, undo } from "kit/history"
import {
    beginBatch,
    commitBatch,
    createPool,
    get,
    set,
    setMut
} from "kit/persistent_map"

import type { NodePos } from "./canvas_model"

export default function dragAndUndoDemo(drag_steps: NodePos[]): {
    after_drag_x: f64,
    after_undo_x: f64,
    after_redo_x: f64
} {
    const pool = createPool()
    const init_snap = pool.empty_snap
    const history = createHistory(init_snap, 100)

    const step1 = set(mut pool, history.present, "hero", { x: 10.0, y: 20.0 })

    commit(mut history, mut pool, step1)

    const batch = beginBatch(mut pool, history.present)

    const finished_batch = loop({ i: 0, batch, pool }, {
        while: s => s.i < drag_steps.length,
        next: s => {
            setMut(mut s.pool, mut s.batch, "hero", drag_steps[s.i])
            s.i += 1
        },
        return: s => ({ batch: s.batch, pool: s.pool })
    })

    mut active_pool = finished_batch.pool
    const step2 = commitBatch(active_pool, finished_batch.batch)

    commit(mut history, active_pool, step2)

    const pos_drag = get(active_pool, history.present, "hero")
    const undone = undo(mut history)
    const pos_undo = undone ? get(active_pool, history.present, "hero") : null
    const redone = redo(mut history)
    const pos_redo = redone ? get(active_pool, history.present, "hero") : null

    return {
        after_drag_x: pos_drag.is_not_null ? pos_drag.x : 0.0,
        after_undo_x: pos_undo.is_not_null ? pos_undo.x : 0.0,
        after_redo_x: pos_redo.is_not_null ? pos_redo.x : 0.0
    }
}
```

### 3.2 双向链表 `kit/linked_list`、`js-sdsl` 有序映射 `kit/ordered_map` 与 `graphology` 图最短路 `kit/graph`

```zx
import { addEdge, addNode, createDirected, dijkstra } from "kit/graph"
import { empty, iterForward, moveToFront, pushBack } from "kit/linked_list"
import { emptyOrdered, lowerBound, putOrdered } from "kit/ordered_map"

import type { LinkedList } from "kit/linked_list"
import type { OrderedMap } from "kit/ordered_map"

export type Order = { id: u64, cents: u64 }

export default function overviewDemo(incoming: Order): {
    head_order_id: u64,
    next_price_tier?: string,
    route_cost: f64
} {
    const list: LinkedList<Order> = empty()
    const first = pushBack(mut list, { id: 1, cents: 100 })
    const second = pushBack(mut list, incoming)

    if (first != second) {
        moveToFront(mut list, second)
    }

    const head_order = iterForward(list).first

    const tiers: OrderedMap<u64, string> = emptyOrdered()

    putOrdered(mut tiers, 100, "standard")
    putOrdered(mut tiers, 500, "pro")
    putOrdered(mut tiers, 2000, "enterprise")

    const matched_tier = lowerBound(tiers, incoming.cents)

    const net = createDirected()

    addNode(mut net, "gw", 1)
    addNode(mut net, "auth", 2)
    addNode(mut net, "db", 3)
    addEdge(mut net, "gw", "auth", 1.5)
    addEdge(mut net, "auth", "db", 2.25)

    const shortest = dijkstra(net, "gw", "db")

    return {
        head_order_id: head_order.is_not_null ? head_order.id : 0,
        next_price_tier: matched_tier.is_not_null ? matched_tier.part : null,
        route_cost: shortest.is_not_null ? shortest.cost : -1.0
    }
}
```

---

## 4. `packages/kit` 全量 6 大领域、37 类高级数据结构全景矩阵

### 4.1 域 I：经典线性拓扑、缓存与关联容器（10 类 — 对齐 `mnemonist` & `data-structure-typed`）

| 子模块导出路径        | 公开类型签名                | 内部紧凑 SoA 布局与硬件友好设计                                                                           | 核心能力与时间复杂度                               |
| :-------------------- | :-------------------------- | :-------------------------------------------------------------------------------------------------------- | :------------------------------------------------- |
| `kit/linked_list`     | `LinkedList<T>`             | `nodes: LinkNode[]`（8B 热列，`u32.max` 空哨兵）+ `values: T?[]` + `free: u32[]` 回收栈                   | 头尾/任意句柄摘插、移头/移尾 `O(1)`，`Seq<T>`      |
| `kit/deque`           | `Deque<T>`                  | 2 的幂次容量环形数组 `(head + i) & mask`，免模运算双端动态扩缩（兼覆 `js-sdsl` `Deque`）                  | 双端 `push`/`pop`/随机按下标访问 `O(1)`            |
| `kit/circular_buffer` | `CircularBuffer<T>`         | 定容零扩容环形覆写缓冲，满容写入原地覆写并返回被挤出旧值 `T?`，稳态 `0` 堆分配                            | 覆写追加与按序窗口 `Seq<T>` 遍历 `O(1)`/`O(N)`     |
| `kit/lru`             | `LruCache<K, V>`            | 列式 `Map<K, u32>` + 数组双向链表 + `values: V?[]`，支持条数上限与字节预算（`max_bytes`）连续淘汰         | `get` / `put` / `peek` / 淘汰摊还 `O(1)`           |
| `kit/linked_hash_map` | `LinkedHashMap<K, V>`       | 列式 `Map<K, u32>` + 8B 双向链表 + `values: V?[]`（无淘汰，任意删改后仍严格保插入序/访问序与首尾弹出）    | 增删查、保序遍历、`popOldest`/`popNewest` `O(1)`   |
| `kit/heap`            | `MinHeap<T>` / `MaxHeap<T>` | 4 叉缓存友好索引堆：`entries: { priority: f64, slot: u32 }[]`（16B 热列）+ `values: T?[]` + `pos_by_slot` | `push`/`pop`/`updatePriority`/`remove` `O(log₄ N)` |
| `kit/top_k`           | `TopK<T>`                   | 定容 `K` 元素反向堆（`FixedReverseHeap`），满容后仅优于堆顶才原地替换下沉，流式扫描全程 `0` 扩容          | 单元素筛选 `O(1)` 或 `O(log K)`                    |
| `kit/multi_map`       | `MultiMap<K, V>`            | `Map<K, HeadTail>` + 单张扁平链节点与 `values: V?[]`（消除 `Map<K, V[]>` 二级小切片堆碎片）               | 单键追加 `O(1)`，单键流式遍历 `Seq<V>` `O(m)`      |
| `kit/multi_set`       | `MultiSet<K>`               | 基于列式 `Map<K, u64>` 的频次多重集，支持 `addCount`、`removeCount`、多重交并差与 `topK`                  | 增减频次与基数查询 `O(1)`                          |
| `kit/bi_map`          | `BiMap<A, B>`               | `forward: Map<A, B>` + `inverse: Map<B, A>` 双表原子一致性覆写（自动解除冲突旧配对）                      | 正查 `getByLeft`、反查 `getByRight` 严格 `O(1)`    |

### 4.2 域 II：有序树、跳表、区间聚合与稠密矩阵（6 类 — 对齐 `js-sdsl` & `data-structure-typed`）

| 子模块导出路径     | 公开类型签名       | 内部紧凑布局与硬件友好设计                                                                                          | 核心能力与时间复杂度                                                                                    |
| :----------------- | :----------------- | :------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------ |
| `kit/ordered_map`  | `OrderedMap<K, V>` | 扁平节点池 B-Tree（`B = 8` 缓存行友好分支）+ 子树 `subtree_size` 秩统计（一统 `js-sdsl` `OrderedMap` 与 `TreeMap`） | `get`/`put`/`delete`/`lowerBound`/`upperBound`/`selectByRank`/`rankOf` `O(log N)`，`range: Seq<[K, V]>` |
| `kit/ordered_set`  | `OrderedSet<K>`    | 与 `OrderedMap` 同核的有序唯一键集 + 秩统计（一统 `js-sdsl` `OrderedSet` 与 `TreeSet`）                             | `add`/`delete`/`lowerBound`/`upperBound`/`selectByRank`/`rankOf` `O(log N)`，有序流式并交差             |
| `kit/skip_list`    | `SkipList<K, V>`   | 扁平多层前进索引池 + 跨度计数 `span` + 确定性伪随机层高（免系统随机 I/O）                                           | 期望 `O(log N)` 增删查、前驱后继、按秩定位与有序区间遍历                                                |
| `kit/fenwick_tree` | `FenwickTree`      | 单连续数组 `tree: i64[]`（及 `f64[]` 版），基于 `idx & (0 -% idx)` 位运算，`O(N)` 线性建树                          | 单点加 `add`、前缀和 `prefixSum`、区间和 `rangeSum`、倍增二分前缀下界 `O(log N)`                        |
| `kit/segment_tree` | `SegmentTree`      | 扁平连续数组非递归线段树 + 懒标记（Lazy Propagation），支持区间求和 / 区间最值 + 区间批量加/区间覆盖                | 单点/区间修改 `rangeAdd`/`rangeSet` 与区间聚合查询 `rangeQuery` `O(log N)`，`0` 递归                    |
| `kit/matrix`       | `Matrix`           | 一维连续行主序 `data: f64[]`（及 `i64[]`）+ `{ rows, cols }`，分块缓存友好转置与 `i-k-j` 向量化乘法                 | 矩阵加减、分块转置、SIMD 友好矩阵乘法、行列切片与迹/行列式基础运算                                      |

### 4.3 域 III：并查集、稀疏集与简洁/概率结构（5 类 — 对齐 `mnemonist`）

| 子模块导出路径     | 公开类型签名   | 内部紧凑布局与硬件友好设计                                                                                | 核心能力与时间复杂度                                                     |
| :----------------- | :------------- | :-------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------- |
| `kit/disjoint_set` | `DisjointSet`  | `parent: u32[]` + `size: u32[]`，路径减半（Path Halving）+ 按集合大小合并，支持连通分量分组导出           | `find` / `union` / `connected` 近似 `O(α(N))`                            |
| `kit/sparse_set`   | `SparseSet`    | Briggs-Torczon `dense: u32[]` + `sparse: u32[]` + 队列读游标（兼覆 `SparseQueueSet`），`clear()` 仅置 `0` | `add`/`remove`/`has`/`clear` 严格 `O(1)`，紧凑遍历 `O(                   | S   | )`  |
| `kit/sparse_map`   | `SparseMap<V>` | 复用 `SparseSet` 骨架附加平行紧凑值列 `vals: V[]`，稠密 `u32` 整数键零哈希冲突                            | 稠密整数域 `u32 -> V` 增删改查与 `O(1)` 免清零重置                       |
| `kit/bit_vector`   | `BitVector`    | `words: u64[]` + 硬件 `.ones_count`/`.trailing_zeros` + 512-bit 预计算累加块索引                          | 单比特读写 `O(1)`、预索引后 `rank1`/`rank0` `O(1)`、`select1` `O(log W)` |
| `kit/bloom_filter` | `BloomFilter`  | 64B（512-bit，`8 × u64`）缓存行对齐分块布隆过滤器（Blocked Bloom Filter）+ Kirsch-Mitzenmacher 双哈希     | `add`/`has`（支持 `string`/`u8[]`/`u64`）单次仅触碰 **1 条 64B 缓存行**  |

### 4.4 域 IV：前缀、后缀、全文检索与模糊纠错（6 类 — 对齐 `mnemonist`）

| 子模块导出路径       | 公开类型签名       | 内部紧凑布局与硬件友好设计                                                                            | 核心能力与时间复杂度                                                       |
| :------------------- | :----------------- | :---------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------- |
| `kit/trie`           | `Trie`             | 扁平数组压缩基数树（Radix Trie：共享边字节池 + 紧凑子节点区间，零指针节点对象），支持 `longestPrefix` | 精确查找 `O(                                                               | k   | )`，前缀流式枚举 `Seq<string>` |
| `kit/trie_map`       | `TrieMap<V>`       | 在紧凑 Radix Trie 终端节点关联内部 `values: V?[]` 槽位                                                | `put`/`get`/`delete`/`longestPrefix`/`entriesWithPrefix: Seq<[string, V]>` |
| `kit/suffix_array`   | `SuffixArray`      | 倍增基数桶排 / SA-IS 构建 `sa: u32[]` + Kasai `O(N)` `lcp: u32[]`（含广义多文档 `doc_id` 边界映射）   | 子串存在性/频次/全部偏移定位 `O(M log N)`，最长公共/重复子串 `O(N)`        |
| `kit/inverted_index` | `InvertedIndex<T>` | 词项字典 `Map<string, PostingSpan>` + 扁平有序去重 `u32[]` 倒排链 + `docs: T[]` + 稀有词优先跳跃求交  | 多词 `queryAnd` / `queryOr` / `queryAndNot` 直接返回匹配文档记录           |
| `kit/symspell`       | `SymSpell`         | 预生成编辑距离 `<= max_edit`（默认 2）对称删字哈希表 + Damerau-Levenshtein 精确距离复核与词频排序     | 微秒级拼写纠错 Top-K 召回                                                  |
| `kit/fuzzy_map`      | `FuzzyMap<V>`      | 精确哈希快路径 + 字符 3-gram 倒排候选召回 + `64` 字符内 Myers 位并行编辑距离精排 + 内部 `values: V[]` | 支持近似字符串键查询任意业务对象 `V?` 或 Top-K 候选 `FuzzyHit<V>[]`        |

### 4.5 域 V：区间、多维空间与度量空间索引（4 类 — 对齐 `mnemonist`）

| 子模块导出路径      | 公开类型签名                | 内部紧凑布局与硬件友好设计                                                                               | 核心能力与时间复杂度                                                     |
| :------------------ | :-------------------------- | :------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------- |
| `kit/interval_tree` | `IntervalTree<T>`           | 按 `low` 排序的紧凑区间热列 + 子树 `max_high` + 平行 `values: T[]`，零指针构建、显式小栈零递归剪枝       | 构建 `O(N log N)`，点刺（`stab`）与区间重叠（`overlap`）`O(log N + K)`   |
| `kit/kd_tree`       | `KdTree2d<T>` / `KdTree<T>` | 扁平连续坐标列 `coords: f64[]` + Quickselect 中位数划分平衡树 + 平行 `values: T[]`，显式栈 + 反向堆剪枝  | 构建 `O(N log N)`，`nearest`、`kNearest`、`withinRadius` 查询 `0` 堆分配 |
| `kit/bk_tree`       | `BkTree<T>`                 | 扁平节点池 + 紧凑 `(distance, child_idx)` 排序边表 + `values: T[]`，支持编辑距离与 `u64` 汉明距离        | 离散度量空间阈值 `<= max_dist` 搜索，自动按三角不等式裁剪子树            |
| `kit/vp_tree`       | `VpTree<T>`                 | 扁平数组静态优势点树（存优势点下标、中位球半径 `mu: f64` 与内外子树区间）+ `values: T[]`（L2/L1/Cosine） | 高维连续度量空间阈值球查询与 K-NN 搜索，查询阶段 `0` 堆分配              |

### 4.6 域 VI：图容器与图论算法套件 + 持久化结构共享与时间旅行 Undo/Redo（6 大模块簇 — 对齐 `graphology` & `Immutable.js`）

| 子模块导出路径         | 公开类型签名                  | 内部紧凑布局与核心机制                                                                                                                                                    | 核心能力与时间复杂度                                                                                                                                                                                                                          |
| :--------------------- | :---------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `kit/graph`            | `Graph<K, N, E>` / `CsrGraph` | `Map<K, u32>` 顶点索引 + `node_attrs: N?[]` + `edge_attrs: E?[]` + 双向扁平邻接边链（支持有向/无向/混合、简单图/重边 MultiGraph、自环开关）+ `toCsr()` 紧凑压缩稀疏行快照 | 动态增删点边与度查询 `O(1)`；内置算法子集：零递归 BFS/DFS、环检测与拓扑排序、弱连通与 **Tarjan SCC**、二分图判定、**$k$-Core 分解**、无权双向 BFS / **Dijkstra**（联动 4 叉堆）/ **A\*** / Bellman-Ford、**PageRank** 与 **Louvain 社区发现** |
| `kit/persistent_map`   | `HamtPool<K, V>` + `MapSnap`  | 32 路位图压缩 HAMT（硬件 `.ones_count` 定位）+ 非原子 DAG `rc: u32[]` 差量回收 + `owner_tx` 世代号原地事务                                                                | 单点不可变 `set`/`delete`/`get` `O(log₃₂ N)`；`beginBatch`..`setMut`..`commitBatch` 批量原地更新 + `O(1)` 冻结快照                                                                                                                            |
| `kit/persistent_set`   | `HamtSetPool<K>` + `SetSnap`  | 与 `PersistentMap` 同核的 32 路位图 HAMT 持久化集合 + `owner_tx` 批量原地事务                                                                                             | 不可变 `add`/`delete`/`has` `O(log₃₂ N)`，批量事务与 `O(log₃₂ N)` 差量回收                                                                                                                                                                    |
| `kit/persistent_vec`   | `VecTriePool<T>` + `VecSnap`  | 32 路位分区 Vector Trie + 32 元素直达尾缓冲（对标 `Immutable.List`）+ `owner_tx` 批量事务 + DAG 差量回收                                                                  | 尾部 `push`/`pop` 摊还 `O(1)`，随机 `get`/`set` `O(log₃₂ N)`，批量原地更新 `setMut`/`pushMut`                                                                                                                                                 |
| `kit/persistent_stack` | `StackPool<T>` + `StackSnap`  | 扁平池化共享单向链节点 + 非原子 `rc` 回收（对标 `Immutable.Stack`）                                                                                                       | `push` / `pop` / `peek` / 分叉共享严格 `O(1)`                                                                                                                                                                                                 |
| `kit/history`          | `History<S>`                  | 有界 `past` 环形历史窗（`max_history`）+ `present` + `future` 重做栈，联动底层池自动回收被弃分支与超限差量                                                                | `commit`、`undo`、`redo`、`jumpTo(step)` 任意步时间旅行 `O(1)`（差量回收 `O(Δ)`，稳态零泄漏）                                                                                                                                                 |

---

## 5. 四方同构基准（`zray` / `Blood` / `Zig` / `Rust`）与反哺编译器闭环

### 5.1 四方同构基准硬规范（严格对齐 `Blood as Teacher` 要求）

1. **四方完全同算法、同内存布局、同伪随机输入流**：
    - 仓库内基准源码置于 `benchmarks/kit_4way/{zray,blood,zig,rust}/`，由 `scripts/run_kit_bench.py` 统一编排；所有临时构建缓存、二进制、导出待查 `.zig` 与测量结果全部放入 `tmp/kit-bench-lab/`，严禁污染工作树；
    - 覆盖全部 **37 类**结构（含标量与复杂业务结构体单态化负载、图论 CSR Dijkstra/PageRank/Tarjan SCC，以及 10 万键持久化 HAMT 单步快照 + 500 步 `withMutations` 拖拽事务 + 10,000 次 `undo`/`redo` 时间旅行差量回收压测）；
    - 编译档位对齐：`zxc build --optimize fast`（同步采集 `safe` 对照）、同级 `blood` 发布态、`zig build-exe -O ReleaseFast`、`rustc -C opt-level=3 -C target-cpu=native -C codegen-units=1`。
2. **三重硬达标线（不达标不勾完成）**：
    - **黄金校验和一致性**：`zray fast`、`zray safe`、`Blood`、`Zig`、`Rust` 输出的 `u64` 校验和 **100% 逐比特一致**（`0` 偏差）；
    - **隔离中位耗时**：空闲无干扰环境下经 `/usr/bin/time -l` 顺序独立多轮采样，`zray fast` 中位耗时相对 `Blood`、`Zig`、`Rust` 同算法实现均满足 **`<= 1.06x`**（吞吐达到同机原生对手 **`>= 94%`**）；
    - **峰值内存（RSS）与稳态零泄漏**：`zray fast` 峰值 RSS **`<= 1.50x`** Blood；稳态复用容器及有界 `max_history` 下连续百万次 `commit` + `undo` + 分叉覆写后，存活节点数与 RSS 呈严格水平平台线（零单调增长泄漏）。

### 5.2 七大预设编译器与 `genz` 探针诊断维度（基准的核心目的）

| 探针维度                                                  | 典型触发的 `kit` 结构与算法模式                                                                                                                  | 重点核查与拟改进的 `compiler` / `genz` 机制                                                                                                                           |
| :-------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **1. 单态化实例跨包内联与体积去重**                       | 外部包在百万次循环中高频调用 `kit/linked_list`、`kit/ordered_map`、`kit/persistent_map.get`、`kit/bit_vector.rank1`                              | 检查跨 `pkg.yaml` 包单态化克隆出的具体函数是否因 `callValue` 包装壳或分片边界阻断了 LLVM 内联，以及多模块同类型实例是否 100% 共享唯一符号（联动 `BT-22` / `BT-28`）。 |
| **2. 保长原地写与间接索引的边界证明**                     | `LinkedList<T>` 连续改前后节点、`SegmentTree` `tree[idx << 1]`、`FenwickTree` `idx & (0 -% idx)`、`CsrGraph` `edges[offsets[u]..offsets[u + 1]]` | 检查 `packages/genz/src/analysis/bounds/`：保长 `mut` 元素写是否误清空切片长度证明，以及算术移位/掩码区间能否进一步消去热内层越界分支（联动 `BT-12` / `AR-16`）。     |
| **3. HAMT 位图 `POPCNT` 与小数组路径复制降级**            | `PersistentMap` `(bitmap & mask).ones_count` + 複製 `1..32` 项紧凑 `u32` 子节点段 + `owner_tx == tx_id` 原地分支                                 | 对比 Zig/Rust 汇编：确认 `.ones_count` 直出单条 `CNT`/`POPCNT`，检查小跨度切片复制与 `owner_tx` 快路径是否存在多余临时 Arena 分配头开销。                             |
| **4. 泛型容器内 `T?[]` 槽位覆写与 `zx.drop` 开销**        | `LruCache<string, Session>` 淘汰、`History` `releaseSnap` 差量回收复合载荷 vs 纯标量 `PersistentVec<u64>`                                        | 确认 `T` 为纯标量时清槽为零析构单条写指令，含嵌套切片时精确原地归还容量而不滞留在单调 Arena 中（联动 `MVS-5` / `BT-15` / `BT-17`）。                                  |
| **5. 跨包泛型 `Seq<T>` 生成器零成本融合**                 | `OrderedMap.range(lo, hi)`、`Graph.outNeighbors(g, u)`、`LinkedList.iterForward(list)`                                                           | 对比 Rust `Iterator` 与 Zig `while` 循环：检查经 `index.zx` Barrel 再导出的跨包泛型 `Seq<T>` 是否 100% 融合为单层零分配平铺循环。                                     |
| **6. `<= 16B` 小快照句柄寄存器传参与死 `Allocator` 裁剪** | `MapSnap` / `VecSnap`（12B）、`KdNeighbor`（16B）、`HeapEntry`（16B）及纯只读查询函数                                                            | 核查 12–16B 纯标量快照结构体是否全程寄存器传参/返回，不分配内存的查询函数是否干净裁掉死 `zx_arena` 参数（联动 `BT-15` / `BT-26`）。                                   |
| **7. 稠密矩阵与位并行算法 SIMD 自动向量化**               | `Matrix` `i-k-j` 乘法、`BitVector` 字级布尔运算、`BloomFilter` 64B 缓存行探测、Myers 位并行编辑距离、`PageRank` 向量迭代                         | 对比 Zig/Rust 生成的 ARM64 NEON / x86_64 AVX2 汇编，消除阻碍 LLVM 向量化与 FMA/无分支指令生成的多余溢出检查或别名限制。                                               |

---

## 6. 分阶段并发实施计划（`KIT-1..7`）

> **前置依赖**：等待当前在途 `SR-1..4` 与前置 **[极简泛型专项 `LG-1..4`（收口 `AR-14`）](zx_lightweight_generics_plan.md)** 完成后分步推进；`packages/kit` 本体 100% 纯 `.zx` 实现（零手写 `.zig`、零 `.d.zx`、零 `zig:*`）；`KIT-6` 编译器/`genz` 优化与 `KIT-1..5` 库功能新增严格分提交；全程不触碰官网 `packages/website/`。

### `KIT-1`：`packages/kit` 包骨架、4 类核心泛型结构试点与四方同构基准实验室打通（先试点再扩面）

- **前置**：`LG-1..3` `[x]`。
- **严格互斥 3 轨并发**：
    - **轨 A**（`--owns`: `packages/kit/pkg.yaml`, `packages/kit/src/{linked_list,deque}/`）：`name: kit` 包清单、内部 8B 紧凑节点 SoA 的 `LinkedList<T>`（含 Barrel 导出 `Seq<T>` 正反向遍历）与 2 幂掩码环形 `Deque<T>`；
    - **轨 B**（`--owns`: `packages/kit/src/{lru,heap}/`）：条数+字节双限 `LruCache<K, V>` 与带 `O(log₄ N)` `updatePriority`/`remove` 的 4 叉索引 `MinHeap<T>` / `MaxHeap<T>`；
    - **轨 C**（`--owns`: `benchmarks/kit_4way/`, `scripts/run_kit_bench.py`, `packages/test/tests/kit/pilot/`）：4 类试点结构单测与 `zray` / `Blood` / `Zig` / `Rust` 四方同构基准运行器及 `.zig` 导出诊断流水线。

### `KIT-2`：域 I 其余关联容器与域 III 并查集、稀疏集、简洁位向量及分块布隆过滤器（11 类 + 四方基准）

- **前置**：`KIT-1` `[x]`。
- **严格互斥 3 轨并发**：
    - **轨 A**（`--owns`: `packages/kit/src/{circular_buffer,linked_hash_map,top_k,multi_map,multi_set,bi_map}/`）：`CircularBuffer<T>`、严格保序 `LinkedHashMap<K, V>`、零扩容 `TopK<T>`、扁平链式 `MultiMap<K, V>`、频次 `MultiSet<K>` 与双表同步 `BiMap<A, B>`；
    - **轨 B**（`--owns`: `packages/kit/src/{disjoint_set,sparse_set,sparse_map,bit_vector,bloom_filter}/`）：路径减半 `DisjointSet`、`O(1)` 免清零 `SparseSet` / `SparseMap<V>`、带块预索引 `O(1) rank`/`select` 的 `BitVector` 与 64B 单缓存行分块 `BloomFilter`；
    - **轨 C**（`--owns`: `benchmarks/kit_4way/`, `packages/test/tests/kit/containers/`）：11 类结构单测与四方同构基准负载接入。

### `KIT-3`：域 II 有序关联容器、跳表、树状数组、懒标记线段树与稠密矩阵（对齐 `js-sdsl` & `data-structure-typed`，6 类 + 四方基准）

- **前置**：`KIT-2` `[x]`。
- **严格互斥 3 轨并发**：
    - **轨 A**（`--owns`: `packages/kit/src/{ordered_map,ordered_set,skip_list}/`）：缓存友好扁平池 B-Tree 名次树 `OrderedMap<K, V>` / `OrderedSet<K>`（含 `lowerBound`/`upperBound`/`range: Seq`/`selectByRank`/`rankOf`）及多层跨度 `SkipList<K, V>`；
    - **轨 B**（`--owns`: `packages/kit/src/{fenwick_tree,segment_tree,matrix}/`）：`FenwickTree`（含倍增二分前缀下界）、非递归懒标记 `SegmentTree`（区间加/赋值 + 区间和/最值）与分块缓存友好 `Matrix`；
    - **轨 C**（`--owns`: `benchmarks/kit_4way/`, `packages/test/tests/kit/ordered/`）：6 类结构单测与四方同构基准负载接入。

### `KIT-4`：域 IV 前缀/后缀/全文/模糊检索与域 V 区间/多维/度量空间树（10 类 + 四方基准）

- **前置**：`KIT-3` `[x]`。
- **严格互斥 3 轨并发**：
    - **轨 A**（`--owns`: `packages/kit/src/{trie,trie_map,suffix_array,inverted_index}/`）：扁平压缩 Radix `Trie` / `TrieMap<V>`、带 Kasai LCP 与多文档映射的 `SuffixArray`、稀有词优先跳跃求交 `InvertedIndex<T>`；
    - **轨 B**（`--owns`: `packages/kit/src/{symspell,fuzzy_map,interval_tree,kd_tree,bk_tree,vp_tree}/`）：对称删字 `SymSpell`、Myers 位并行 `FuzzyMap<V>`、静态平衡 `IntervalTree<T>`、零递归 `KdTree2d<T>`/`KdTree<T>`、离散度量 `BkTree<T>` 与连续度量 `VpTree<T>`；
    - **轨 C**（`--owns`: `benchmarks/kit_4way/`, `packages/test/tests/kit/{text,spatial}/`）：10 类结构单测与四方同构基准负载接入。

### `KIT-5`：域 VI `graphology` 图论套件 + `Immutable.js` 式持久化结构共享与时间旅行 Undo/Redo（6 大模块簇 + 四方基准）

- **前置**：`KIT-4` `[x]`。
- **严格互斥 3 轨并发**：
    - **轨 A**（`--owns`: `packages/kit/src/graph/`）：`Graph<K, N, E>`（有向/无向/混合/重边/自环开关 + `toCsr()`）及核心图论算法簇（零递归 BFS/DFS、环检测与拓扑排序、弱连通与 Tarjan SCC、二分图与 $k$-Core、双向 BFS / Dijkstra / A\* / Bellman-Ford、PageRank 与 Louvain 社区发现）；
    - **轨 B**（`--owns`: `packages/kit/src/{persistent_map,persistent_set,persistent_vec,persistent_stack,history}/`, `packages/kit/src/index.zx`, `packages/kit/pkg.yaml`）：32 路位图压缩 HAMT `PersistentMap`/`PersistentSet`、32 路尾缓冲 Vector Trie `PersistentVec`、`PersistentStack`、`owner_tx` 世代号批量原地事务（`beginBatch`/`*Mut`/`commitBatch`，对标 `withMutations`）、DAG 非原子差量即时回收与开箱即用时间旅行 `History`（`commit`/`undo`/`redo`/`jumpTo`），并汇总全包 **37 类** `exports`；
    - **轨 C**（`--owns`: `benchmarks/kit_4way/`, `packages/test/tests/kit/{graph,persistent}/`）：图论算法与持久化时间旅行（含 10 万键单步快照、500 步批量拖拽事务、万次 `undo`/`redo`/分叉覆写零内存泄漏断言）单测及 `zray` / `Blood` / `Zig` / `Rust` 四方同构基准接入。

### `KIT-6`：编译器与 `genz` 第一性原理短板专项攻坚（37 类四方基准全量 `<= 1.06x` 过线）

- **前置**：`KIT-1..5` `[x]`（**独立编译器/代码生成优化提交，与 `packages/kit` 功能新增严格分提交**）。
- **执行内容**：空闲隔离跑通全量 37 类 `zray` / `Blood` / `Zig` / `Rust` 基准，对所有 `zray fast > 1.06x`（相对 `Blood`/`Zig`/`Rust` 任一）或峰值 RSS `> 1.50x` Blood 的项导出生成 `.zig` 与机器码汇编逐一定位根因，按 §5.2 七大探针维度在 `packages/compiler` 与 `packages/genz` 实施第一性原理通用优化，复测直至全部 37 类满足耗时 **`<= 1.06x` Blood/Zig/Rust**、RSS **`<= 1.50x` Blood** 且四方校验和 **100% 一致**。

### `KIT-7`：`Tape` 随机属性差分对拍、时间旅行不变量验证、基准回执与仓内文档闭环

- **前置**：`KIT-6` `[x]`。
- **严格互斥 2 轨并发**：
    - **轨 A**（`--owns`: `packages/test/tests/kit/property/`）：基于 `BT-7` 纯 ZX `Tape` 对全部 37 类结构（特别覆盖随机增删 + `beginBatch`/`commitBatch` + `undo`/`redo`/`jumpTo` 任意历史状态精确还原与节点池零泄漏不变量、图论最短路/SCC 差分不变量）做高强度属性对拍，并在 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`、`CountingAllocator` 与 `FailingAllocator` OOM 零泄漏下全绿；
    - **轨 B**（`--owns`: `benchmarks/receipts/kit_4way_baseline.json`, `SKILL.md`, `packages/kit/`）：生成绑定 commit/硬件/四语言工具链版本的四方基准回执，确认全包通过 `zxc format --check`、`zxc lint --semantic --no-comments`（零注释、单文件 `<= 360` 行、6 条 Barrel 规则、`unref == 0`），并在根 `SKILL.md` 补充 `kit/*` 全景索引（不含官网 `packages/website/`）。
