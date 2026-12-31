# 内置 `Map<K, V>` / `Set<T>` 默认列式存储、零拷贝 `.values` / `.keys` 视图与全表扫描融合方案（`CM-1..4` / `BT-30`）

> **定位**：在不引入 `move`、不引入 `view T` 表面类型、不区分 `.values()` 与 `.values_view()` 双套方法、不增加运行时库或分配器调用次数的前提下，彻底补齐 zray 内置 `Map<K, V>`（及 `Set<T>`）在**全表遍历与聚合扫描**场景下的两处结构性短板：
>
> 1. **底层默认单块 64B 对齐列式存储（SoA 拆列，`CM-1`）**：将 `map_runtime` 当前按行交错的 `entries: [*]Entry`（`{ key, val, val_cap }` AoS）升级为**单次 64B 缓存行对齐分配内的平行紧凑列**（`keys: [*]StoredKey` + `vals: [*]V` + 按需编译期启用的 `hashes: [*]u32` 与 `val_caps: [*]usize`）。既保住现有 16B `UmbraStr` 与 16 路 SIMD SwissTable 的单点查改优势，又让 `vals[0..len]`（乃至 `V = T[]` 嵌套切片值）永远是 **100% 纯净连续、64B 对齐、无键污染、可直接喂入硬件 SIMD 向量加载的原生数组**，同时消除字符串/复合键扩容 `rehash` 与 `delete` swap-remove 时的重复哈希计算；
> 2. **表面零仪式 `.values` / `.keys` 切片视图（ZX + RX 统一）与单消费过滤计数融合（`CM-2`）**：为 `Map<K, V>` 开放 `m.values`（`V[]`）与 `m.keys`（`K[]`）、为 `Set<T>` 开放 `s.values`（`T[]`），依托 zray `T[]` 默认 16B 只读借用切片与 `uniqueness` 借用活跃期保护，使 `m.values` 直接降级为 **`O(1)` 两条寄存器读取 `{ ptr: m.vals, len: m.len }`（0 堆分配、0 字节拷贝）**；并同步打通单消费 `.filter(pred).value.{length,is_empty,is_not_empty}` 零分配无分支计数融合（衔接 `BT-20`），让最日常的函数式一行写法 `last_seen.values.filter(at => at >= now - 300).value.length` 直接生成与手写列式 SIMD 循环等价的机器码。
>
> **排期阶段**：`CM-1..4`（协同收口 **`BT-30`**；紧随当前在途 `DX-89` 清理完成后独立推进，与 `SH-*` 删 Zig 自举迁移波严格分离；`CM-3` 晋升新 `stage0` 前编译器自举源码不使用 `.values` / `.keys` 新属性）。

---

## 1. 硬件第一性原理诊断：从 GH Archive 在线人数扫描看两处真实短板

### 1.1 三种哈希映射物理布局在“13.7 万次插入 + 3,599 次全表扫描”下的硬件账本

以典型混合负载（GH Archive 1 小时事件流：`137,019` 次 `last_seen` 更新、`32,508` 个独立活跃用户、`3,599` 次扫描统计 `at >= now - 300` 在线用户数）做缓存与指令级核算：

| 维度                         | Rust `HashMap<String, u64>`（稀疏桶 + AoS）              | Blood `Map<str, u64>`（紧凑索引 + 列式 SoA）                      | zray 现状 `Map<string, u64>`（紧凑索引 + 16B `UmbraStr` + **行式 `Entry`**） | **zray 目标 `Map<string, u64>`（紧凑索引 + 16B `UmbraStr` + 单块 64B 列式）**              |
| :--------------------------- | :------------------------------------------------------- | :---------------------------------------------------------------- | :--------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------- |
| **键值物理排布**             | 稀疏 `65,536` 桶内交错存 `(24B String, 8B u64) = 32B`    | 独立连续列 `keys: str[N]`（24B）+ `values: u64[N]`（8B）          | 紧凑无空洞 `entries: Entry[N]`，但每行交错 `(16B UmbraStr, 8B u64) = 24B`    | 单块 64B 对齐分列：`keys: UmbraStr[N]`（16B）+ `vals: u64[N]`（8B）+ `hashes: u32[N]`      |
| **单次全表扫 `values` 流量** | 扫 `65,536` 控制字节 + 跨空洞跳读 **`2,048 KiB`** 桶内存 | 连续顺序读 `32,508 × 8B =` **`254 KiB`**（稳驻 L2）               | 虽无空桶，仍需跨 24B 步长扫 `32,508 × 24B =` **`762 KiB`**（**3 倍流量**）   | 连续顺序读 `32,508 × 8B =` **`254 KiB`**（**100% 有效缓存行利用率**）                      |
| **64B 缓存行有效载荷比**     | 每行最多 2 个 `u64`（**25%**，75% 被 `String` 与空桶占） | 每行装满 8 个 `u64`（**100%**，0 字节 `key` 污染）                | 每行约 2.67 个 `u64`（**33.3%**，66.7% 带宽浪费在未读取的 `UmbraStr` 上）    | 每行装满 8 个 `u64`（**100%**，64B 对齐直喂 NEON/AVX2 向量加载）                           |
| **SIMD 自动向量化**          | 被稀疏 `ctrl` 位掩码 `ctz` 分支阻断（`22.9 µs/scan`）    | 连续 `[u64]` 循环自动 SIMD 向量比较归约（`3.5 µs/scan`）          | 24B 非 2 幂跨步阻碍零拷贝切片直出与满宽连续向量化加载                        | 连续 `[]const u64` + 无分支 `@intFromBool` 累加，满宽 SIMD 向量化                          |
| **扩容 `rehash` 成本**       | 桶内缓存 `h2` 但重排需搬移 32B 桶                        | 缓存 `hash_lo: u32` 列，扩容 0 次字符串重哈希                     | `rehash.zx` 与 `delete_swap_remove.zx` 重新对 `>12B` 键追指针跑 `Wyhash`     | 字符串/复合键启用 `hashes: u32` 列（整数键 0B 开销），扩容/删除 **0 次重哈希**             |
| **表面“快乐路径”心智负担**   | `.values().filter(...).count()` 自然但慢 6.5 倍          | 须记 `move user` 且须避开分配版 `.values()` 改调 `.values_view()` | **缺失 `.values` / `.keys`**，且 `.filter(...).value.length` 会分配临时数组  | **零 `move`、零 `_view` 后缀**：`last_seen.values.filter(...).value.length` 零分配直达峰值 |

### 1.2 源码级实证定位（zray 当前两处短板）

1. **短板一：底层 `Entry` 行式耦合阻断零拷贝列投影、污染缓存并拖慢扩容/点查**
    - 在 [map_entry.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/declarations/containers/map_entry.zx#L140-L148) 与 [map_finish.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/declarations/containers/map_finish.zx#L29-L43) 中，`Map` 将 `key: StoredKey`、`val: V` 与 `val_cap: usize | void` 打包为行结构体 `Entry`：
        - **无法零拷贝切出 `V[]`**：不仅 `key` 与 `val` 交错导致步长变为 `@sizeOf(Entry)`，而且当 `V` 为切片类型（如 `Map<string, u64[]>`）时，`Entry` 内还嵌有 8 字节 `val_cap`，连 `V` 自身的步长都被撑成 40B，根本无法将 `entries` 零拷贝视作 `[]const V`；
        - **点查与扫描双向缓存污染**：只扫 `val` 时拖入 16B `key`；反过来当 `V` 是宽业务结构体（如 64–256B 符号/会话记录）而执行高频点查 `m.has(k)` / `findEntry(k)` 时，每次 `h2` 命中探测 `entries[slot].key` 又会把冷 `val` 整行拖入 L1 Cache；
        - **字符串扩容与删除重复哈希**：[rehash.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/declarations/table/rehash.zx#L91-L93) 与 [delete_swap_remove.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/declarations/mutate/delete_swap_remove.zx#L52-L53) 每次均重调 `hashStoredKey(&entry.key)`，对 `> 12B` 字符串键反复解引用外部指针重跑 `Wyhash`。
2. **短板二：前端/IR 未暴露 `.values` / `.keys`，且 `.filter(...).value.length` 未做单消费去中间化**
    - 在 ZX 前端 [field.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/projections/field.zx#L54-L88)、[plan.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/calls/map/plan.zx#L36-L65) 与 RX 推导器 [access.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/inference/fields/access.zx#L44-L59) 中，`Kind.Map` 与 `Kind.Set` 的属性投影仅放行了 `.size`，未开放 `.values` 与 `.keys`；
    - 即便开放了 `.values`，若用户按直觉写出 `last_seen.values.filter(at => at >= cutoff).value.length`，现有集合降级会先分配一块 `u64[]` 缓冲、循环 `push` 所有满足条件的元素、取完 `.length` 后立刻丢弃——在每小时 3,599 次扫描下会平白制造 3,599 次无意义的数组分配与写内存流量。

---

## 2. 机制一：单块 64B 对齐列式 `Map<K, V>` 与 `Set<T>` 物理布局（`CM-1`）

### 2.1 单块多列物理内存布局（零额外分配器调用、零头部膨胀）

严守“拆列绝不拆碎分配次数”原则：仿照 [alloc_buckets.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/declarations/ast/alloc_buckets.zx) 将 `slots` 与 `ctrl` 合并在单次 `64B` 对齐分配中的成熟做法，将容量为 `cap` 的所有数据列打包进**单次 `alignedAlloc(u8, .fromByteUnits(64), colBytes(cap))` 分配块**，并以 `self.keys` 作为该连续块的起始基址（偏移 `0`）：

```text
单块 64B 对齐列式数据区 (col_raw，总长 colBytes(cap)，仅 1 次 alignedAlloc / 1 次 free)：
偏移 0 (64B 对齐)          : keys[0..cap]     : StoredKey (string 为 16B UmbraStr，其余为 K)
偏移 valsOff(cap) (64B 对齐): vals[0..cap]     : V         (当 V == void 即 Set<K> 时占 0 字节)
偏移 hashesOff(cap) (4B 对齐): hashes[0..cap]  : u32       (仅 need_cached_hash 为真时存在；<=8B 标量/枚举键占 0 字节！)
偏移 capsOff(cap) (8B 对齐) : val_caps[0..cap] : usize     (仅 has_slice_val 为真时存在；非切片值占 0 字节！)
```

生成容器结构体字段定义（取代原 `entries: [*]Entry`）：

```zig
pub const need_cached_hash: bool = is_str_key or (@sizeOf(K) > 8) or !isFastScalarKey(K);
pub const has_val_payload: bool = @sizeOf(V) > 0;
pub const ValsPtr = if (has_val_payload) [*]V else void;

// Map(K, V) 容器头部（有值 Map 保持 40 字节不变；Set(K) = Map(K, void) 缩至 32 字节！）
keys: [*]StoredKey = emptyPtr(StoredKey),
vals: ValsPtr = if (has_val_payload) emptyPtr(V) else {},
len: u32 = 0,
cap: u32 = 0,
ctrl: [*]u8 = emptyPtr(u8),
slots: [*]u32 = emptyPtr(u32),
bucket_mask: u32 = 0,
growth_left: u32 = 0,
```

### 2.2 五大硬件与架构收益

1. **`m.values` 对任意值类型 `V` 恒为 2 条指令的纯零拷贝切片**：
    - `self.vals` 直接持有 64B 对齐的 `[*]V` 首地址；读取 `m.values` 仅执行 `self.vals[0..self.len]`（零偏移乘法、零堆分配、零转换）；
    - **关键突破**：因为切片元素的独占容量 `val_caps` 被彻底剥离到尾部独立列 `valCapsPtr(self.keys, self.cap)[slot]`，哪怕是 `Map<string, u64[]>`，`self.vals[0..self.len]` 依然是 100% 纯正连续的 `[]const []const u64`（`u64[][]`），无需任何逐元素解包拷贝！
2. **按键自适应的 `hashes: u32` 缓存列（兼顾字符串免重算与整数键极致低内存）**：
    - 当 `K` 为 `u32`/`u64`/枚举等 `<= 8B` 快哈希标量时：`need_cached_hash == false`，`hashes` 列占 **0 字节**，完整保住 `map_insert_u64` `2.22 MiB` 极致 RSS 与 `0.79x` 速度；
    - 当 `K` 为 `string`（`UmbraStr`）或复合结构/切片/元组时：`need_cached_hash == true`，插入时顺手写入 32 位混合哈希 `hashes[slot] = @truncate(h)`：
        - 扩容 `rehash` 直接顺序扫 `hashes[0..len]`（连续 `4B` 整数流）重建 `ctrl` 与 `slots`，**0 次 `Wyhash` 重算、0 次外部字符串指针解引用**；
        - `delete` 末尾元素回填（`delete_swap_remove.zx`）直接读 `hashes[last_slot]` 定位原桶并同步交换各列槽位，同样 **0 次重哈希**；
        - 点查碰撞慢路径（`h2` 7 位相同概率 1/128）可先比 `hashes[slot] == probe_h32` 与 `UmbraStr.word0`，彻底杜绝冷指针误追逐。
3. **点查与全表扫缓存严格物理隔离**：
    - `findEntry` / `has` 全程只访问 `ctrl`、`slots` 与紧凑 `keys` 列，绝不触碰 `vals` 缓存行；`m.get(k)` 与 `mut` 槽位投影 `getPtr`/`getOrPutDefaultPtr` 仅在确认命中的唯一 `slot` 上读写 `&self.vals[slot]`（及 `&valCaps[slot]`）。
4. **`Set<T>` 零冗余列收益**：
    - [set_container.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/declarations/containers/set_container.zx) 底层复用 `Map(K, void)`；当 `V == void` 时 `vals` 字段自动退化为 0 字节 `void`，`colBytes(cap)` 仅分配 `keys`（与按需 `hashes`），且 `Set<T>.values` 直接复用同一套 `keys` 列投影逻辑。
5. **全链路生命周期与 `<State>` 三纪元无缝合流**：
    - `cowClone` / 扩容搬移：按列对 `[0..self.len]` 执行连续 `@memcpy`（`keys`、`vals`、`hashes`；`cowClone` 克隆共享副本时直接将新块 `val_caps` 置零，省去原 `clearSliceCaps` 逐行跨步清零循环！）；
    - `freeOldBuffers` / `zx.drop`（`growth/declarations/drop_map_*.zx`）：若键值含需析构子容器则按列遍历 `[0..len)` 释放，最后对 `colRawSlice(self.keys, self.cap)` 执行单次释放；
    - `<State>` 跨纪元晋升（`table/promote_epoch*.zx` 与 `store/epoch/{promote_struct,seal_seq*}.zx`）：纯标量值列（如 `vals: u64[]`）直接单次整列 `@memcpy` 晋升（免逐元素循环写值！），`keys` 列对 `<= 12B` 内联 `UmbraStr` 继续保持 0 次字符串 Arena 分配；
    - `std:json` 强类型编码（`json_codec/codec/encode_map.zx`）：直接并行索引 `val.keys[j_i]` 与 `val.vals[j_i]`。

---

## 3. 机制二：零仪式 `.values` / `.keys` 视图（ZX + RX）与单消费过滤计数融合（`CM-2`）

### 3.1 语言表面契约（零新关键字、零 `_view` 认知分裂）

遵循 zray 内建属性 `snake_case` 规范（`P8`，与 `.size`、`.length`、`.bytes` 一致），在 ZX 与 RX 表达式中统一开放以下只读属性投影：

| 接收者类型      | 属性名        | 静态返回类型 | 顺序与语义契约                                                                                                        |
| :-------------- | :------------ | :----------- | :-------------------------------------------------------------------------------------------------------------------- |
| `Map<K, V>`     | `.size`       | `u64`        | 既有属性：当前键值对数量                                                                                              |
| **`Map<K, V>`** | **`.values`** | **`V[]`**    | **新增**：紧凑 `[0..size)` 值切片视图；与 `.keys` 同下标严格一一对应（`m.keys[i]` 对应 `m.values[i]`），`O(1)` 零拷贝 |
| **`Map<K, V>`** | **`.keys`**   | **`K[]`**    | **新增**：紧凑 `[0..size)` 键切片视图；插入保序（未发生 `delete` 时严格等于插入顺序，`delete` 后为紧凑末尾回填序）    |
| `Set<T>`        | `.size`       | `u64`        | 既有属性：当前集合元素数量                                                                                            |
| **`Set<T>`**    | **`.values`** | **`T[]`**    | **新增**：紧凑 `[0..size)` 集合元素切片视图（底层直通 `inner: Map<T, void>` 的 `keys` 列）                            |

> **为什么不学 Blood 分拆 `.values()` 与 `.values_view()`？**
> Blood 之所以被迫暴露 `.values_view()`，是因为其默认 `.values()` 返回拥有所有权的堆数组 `Vec<V>`，普通用户一旦顺手调了 `.values()` 就会触发整列内存分配与拷贝。而在 zray 中，`T[]` 本身就是 16 字节只读切片视图（`[]const T`），默认借用零拷贝；只有当用户明确需要脱离原容器长期独立修改副本时，才显式写通用原语 `copy(m.values)`。**最简日常写法 `.values` 本身就是最高速零拷贝路径。**

### 3.2 `UmbraStr` 字符串键列的三档安全零拷贝/低开销降级

对于 `m.values`（任意 `V`）以及非 `string` 键的 `m.keys` / `set.values`（`K != string`），物理列元素类型与对外 ABI 类型 100% 相同，一律直接发射 `target.vals[0..target.len]` / `target.keys[0..target.len]`（**0 堆分配、0 拷贝**）。

当 `K == string` 时，内部 `keys` 列元素为 16B `UmbraStr`（`<= 12B` 字节内联在 `keys[i]` 偏移 `[4..16]` 中），而对外 `string[]` ABI 为 `[]const []const u8`。为同时达成**扫描零分配**与 **`ZXC_RT_SCRUB=1` 绝对零悬垂**，`genz` 按消费形态做三档精确降级：

1. **第 1 档（直接扫描消费快路径——0 分配、0 拷贝，覆盖 >95% 遍历场景）**：
    - 当 `m.keys` 或 `set.values` 直接作为非逃逸遍历/聚合的输入源（如 `.filter` / `.map` / `.reduce` / `.every` / `.some` / `.find` / `.includes` / `.length` 或单点下标 `m.keys[i]`）时，**完全不物化中间 `[]const []const u8` 数组**，直接在生成循环中对 `i: 0..m.len` 调用内联 `m.keys[i].asSlice()` 在寄存器中还原 16B 切片！
2. **第 2 档（函数内非逃逸 `string[]` 切片视图——仅分配 `16B × len` 描述符头，0 字节字符串拷贝）**：
    - 当 `m.keys` 绑定到局部 `string[]` 变量或传给只读借用入参，且经逃逸与借用分析确认**不逃出当前函数、且在其存活期内 `m` 未被改写/销毁**时，在次级 Scratch Arena 分配 `[]const u8` 切片头数组并填入 `m.keys[i].asSlice()`。
3. **第 3 档（逃逸或跨 `m` 改写存活的独立 `string[]`——`>12B` 零拷贝共享、`<=12B` 安全拷入目标 Arena）**：
    - 当 `m.keys` 作为函数返回值逃逸、存入外部结构/`<State>`、或在其存活期内原 `m` 发生原地扩容/`delete`/离域 `zx.drop` 时，调用 `m.keysOwned(result_allocator)`：`len > 12` 的长键直接共享 Arena 中的 `ptr[0..len]`（0 字节拷贝），`len <= 12` 的内联短键将其 `<= 12` 字节拷入 `result_allocator`，在 `ZXC_RT_SCRUB=1` 与 `ZXC_RT_GUARD=1` 擦除旧块后 **100% 零悬垂指针**。

### 3.3 借用别名与原地更新安全保护（`uniqueness/` 联动）

由于 `const vs = m.values` 是指向 `m.vals[0..m.len]` 的零拷贝借用视图：

- 在 `packages/genz/src/analysis/uniqueness/` 中将 `.values` / `.keys` 注册为对父容器 `m` 的只读借用观察（`Role.observe` / 借用别名投影，与 `slice.slice(a, b)` 同级）：
    - **先扫后改（零冲突原地更新）**：`const online = ...m.values...; m = m.set(user, now).value` —— 扫描在 `.set` 前已结束，`m` 仍保持 100% 独占，`.set` 走 `in_place = true` 原地更新；
    - **持视图跨改写（安全拦截或 COW 解耦）**：若用户在持有 `const vs = m.values` 且后续仍要读取 `vs` 的同时对 `m` 执行消费式 `.set`/`.delete` 或 `mut` 改写，前端所有权检查器与 `mut_check`（`E3` 容器活跃借用冲突）直接拦截并提示先完成读取或显式 `copy(m.values)`，从根源杜绝原地 `realloc` 或 `delete` `swap-remove` 篡改/悬垂活跃切片视图。

### 3.4 快乐路径闭环：单消费 `.filter(pred).value.length` 零分配无分支 SIMD 计数融合（衔接 `BT-20`）

为让开发者无需像图右侧 Blood 那样退回手写命令式计数循环，直接在 `packages/genz/src/analysis/collections/`（并与 `BT-20` 序列生产者—消费者融合共用同一套单消费判定）落地**过滤末端消费者直融快路径**：

当检测到任意切片源 `src`（包括普通 `T[]`、`m.values`、`m.keys`、`set.values`）上的 `.filter(pred)` 返回元组**仅被单一非逃逸末端属性读取**（未解构保留过滤后数组本身）时：

1. **`src.filter(pred).value.length` → 零分配无分支标量/SIMD 归约循环**：
   直接消去中间数组、`reserveExclusive` 与 `Allocator` 依赖，发射平坦计数循环：
    ```zig
    var zx_cnt: u64 = 0;
    for (src_slice) |item| {
        zx_cnt +%= @intFromBool(pred_inline(item));
    }
    ```
    当 `pred` 为纯比较/位运算表达式（如 `at => at >= now - 300`）时，循环体内无内存写入、无条件跳转分支，LLVM 在 ARM64 NEON 与 x86_64 AVX2 下自动将其向量化为连续向量加载 + 向量比较掩码累加（单周期吞吐 4–8 个 `u64`）！
2. **`src.filter(pred).value.is_empty` / `.is_not_empty` → 零分配短路查找**：
   自动等价降级为 `!src.some(pred)` / `src.some(pred)`，命中首项即刻 `break` 返回，**0 次堆分配**。
3. **`src.filter(pred).value.reduce(fn, init)` / `.every(...)` / `.some(...)` / `.find(...)`**：
   与 `BT-20` 统一合流为单遍带过滤守卫的状态机循环，彻底消除中间过滤数组物化。

于是，在 zray 中书写最自然的一行代码：

```zx
const online = last_seen.values.filter(at => at >= now - 300).value.length
```

编译产物同时拥有**左边 Rust 函数式链的简洁度**与**右边 Blood `values_view()` 手写循环的 `3.5 µs` 级零分配列式 SIMD 吞吐**。

---

## 4. 分阶段执行计划与严格互斥 `--owns` 子代理并发轨道（`CM-1..4`）

> **并发编排纪律（遵循 `AGENTS.md` §4）**：`CODEX_DELEGATION=off` 下，凡包含 `>= 2` 条独立轨道的阶段，主控实施前必须先在 `docs/自举执行计划/plans/plan-NNN.md` 创建计划文件，再通过 `invoke_subagent`（显式传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，并在 `Prompt` 中要求先通读根目录 `SKILL.md`；**严禁任何子代理运行 `zig build` 或无路径全局 `zxc format --write`**）按下方严格互斥 `--owns` 派发 2–3 个子代理，完成后立即 `manage_subagents(Action="kill")` 清理，所有 `zig build` 与测试统一由主控经 `scripts/run_bounded.py` 串行执行。

### 阶段一：`CM-1` — `map_runtime` 单块 64B 对齐列式存储重构与全链路同步（零新语法、免 `stage0` 即可编译验证，2 轨并发）

- **轨 A（`map_runtime` 单块 64B 列式布局、`hashes` 按需缓存列与 `Set` 共享底座）**
    - `--owns`：`packages/genz/src/analysis/map_runtime/`
    - 任务：
        1. 移除行式 `Entry` 结构体，新增单块 64B 对齐列分配/释放与编译期偏移计算原语（`keys` @ `0`、`vals` @ 64B 对齐偏移、`hashes: u32` 仅在 `is_str_key` 或非快哈希复合键时启用、`val_caps: usize` 仅在 `has_slice_val` 时启用；`V == void` 时 `vals` 退化为 `void`）；
        2. 更新 `find_entry`、`get_slow`、`find_bucket`、`get`、`has`、`set*`、`get_or_put*`、`delete*`、`cow_clone`、`free_old_buffers`、`rehash`、`promote_epoch*`：在 `rehash` 与 `delete_swap_remove` 中当 `need_cached_hash` 为真时直接读取 `hashes` 列免除重调 `hashStoredKey`；`cow_clone` 改为按列连续 `@memcpy` 并将新块 `val_caps` 置零；
        3. 在生成容器上导出内部辅助方法 `valuesSlice()`、`keysDirectSlice()` / `keysBorrowedSlice(alloc)` / `keysOwnedSlice(alloc)` 供 `CM-2` 直接调用。
- **轨 B（外部 `entries` 耦合点同步：深拷贝、确定性 `zx.drop`、`<State>` 纪元封存与 `json.encode`）**
    - `--owns`：`packages/genz/src/analysis/growth/declarations/`、`packages/genz/src/analysis/store/epoch/`、`packages/genz/src/analysis/json_codec/codec/encode_map.zx`
    - 任务：将上述目录中所有检查 `@hasField(T, "entries")` 或访问 `.entries` 的结构化 AST 统一升级为列式 `.keys` / `.vals`（及 `valCapsPtr`）访问：`copy_map_*` 按列拷贝、`drop_map_*` 按列析构非平凡键值后单次释放列块、`store/epoch/{promote_struct,seal_seq*}` 按列晋升/清零容量、`encode_map.zx` 直接读取 `val.keys[j_i]` 与 `val.vals[j_i]`。
- **主控串行试点与验证**：跑通现有 `test-map`、`test-state`、`test-bt17`（含 `ZXC_RT_SCRUB=1` / `GUARD=1`）、`test-standard-json`、`mut_lowering_test` 以及 `map_insert_u64` / `map_str_insert` / `nested_map_vec_mut` / `forest_lru_64x64` / `interner_100k` 确认单点查改耗时与 RSS 零退化。

### 阶段二：`CM-2` — ZX/RX `.values` 与 `.keys` 零拷贝视图、借用安全与 `.filter(...).value.length` 零分配融合（3 轨并发）

- **轨 A（ZX 与 RX 前端属性类型推导、IR 规范化与格式化/Lint 适配）**
    - `--owns`：`packages/compiler/src/zx/analysis/analyzer/expressions/{projections,hints}/`、`packages/compiler/src/zx/ir/canonical/expressions/rules/`、`packages/compiler/src/zx/analysis/mut_check/`、`packages/compiler/src/rx/analysis/inference/fields/`、`packages/core/src/expression_table/`
    - 任务：在 ZX 与 RX（复用 `OutcomeAction.WrapKnownList`）同步支持 `Map<K, V>.values -> V[]`、`Map<K, V>.keys -> K[]` 与 `Set<T>.values -> T[]`；在 `mut_check` 中确保持有活跃 `.values`/`.keys` 借用切片期间对同一容器发起 `mut` 借出报清晰冲突诊断（`E3`），补齐前端类型与反例单测。
- **轨 B（`genz` 视图零拷贝/三档 `UmbraStr` 降级与 `uniqueness` 借用别名保护）**
    - `--owns`：`packages/genz/src/analysis/{expressions,uniqueness,arena_runtime,state}/`
    - 任务：将 `Map.values` 与非字符串 `Map.keys` / `Set.values` 直降为 `O(1)` 零拷贝列切片；为字符串键 `Map<string, V>.keys` / `Set<string>.values` 落地 §3.2 三档降级（直接扫描消费者 `asSlice()` 零分配 / 函数内非逃逸 Scratch 切片头 / 逃逸或跨改写存活 `keysOwnedSlice`）；在 `uniqueness` 中登记父容器只读借用关系，防止原地改写悬垂活跃切片。
- **轨 C（单消费 `.filter(pred).value.{length,is_empty,is_not_empty}` 零分配无分支计数/短路融合）**
    - `--owns`：`packages/genz/src/analysis/collections/`
    - 任务：识别任意切片源（含 `m.values` / `m.keys` / `set.values` / `T[]`）上非逃逸单消费 `.filter(pred).value.length`、`.is_empty`、`.is_not_empty`，消去中间数组分配与 `reserveExclusive`，直降为无分支 `@intFromBool` 累加循环（释放 LLVM NEON/AVX2 自动向量化）或短路存在性扫描，并与 `BT-20` 流式融合接口对齐。
- **主控串行试点验证**：导出最小 GH Archive 在线计数样例的生成 `.zig`，核实 `last_seen.values.filter(at => at >= now - 300).value.length` 生成代码中 **0 次 `alloc`/`reserveExclusive`、直接遍历 `last_seen.vals[0..last_seen.len]` 连续 `u64` 切片**。

### 阶段三：`CM-3` — 三阶段自编译不动点、新 `stage0` 晋升与 GH Archive 全表扫描隔离基准验收（前置：`CM-1` + `CM-2` `[x]`）

1. **主控三阶段不动点晋升**：清缓存执行单分区 `ReleaseSmall` `stage0 -> stage1 -> stage2 -> stage3`，确认 `stage2 == stage3` 逐字节一致、3× 空闲隔离 `smoke_stage1.py` 耗时与峰值 RSS 无退化，晋升新 `stage0` 并重编 `ReleaseFast` `zxc`。
2. **3 轨并发补齐严格测试矩阵与 GH Archive 对照基准**：
    - **轨 A**（`--owns`：`packages/test/tests/collections/` 或新建 `columnar_map_views_test.zig`）：覆盖空表、单元素、跨扩容阈值（`1 -> 16 -> 64 -> 4096`）、`delete` swap-remove 后 `.keys[i]` 与 `.values[i]` 一一对应、嵌套切片值 `Map<string, u64[]>.values` 零拷贝、`Set<T>.values`、`UmbraStr` `<= 12B` 内联键与 `> 12B` 长键在函数返回逃逸 + `ZXC_RT_SCRUB=1` / `GUARD=1` 下零悬垂、RX `<Loop over={$state.s.m.values}>` 与 `<State>` 三纪元晋升一致性、活跃视图跨改写拦截反例，以及 **`expectZeroHeapAllocs` 断言 `m.values` 遍历与 `.values.filter(...).value.length` 全程 `0` 次堆分配**；
    - **轨 B**（`--owns`：`skills/blood-as-teacher/`）：新增 **`gh_archive_online_scan`** 双语言同构基准（严格复现 `137,019` 次用户事件时间戳更新、`32,508` 独立字符串用户键 + `3,599` 次 `at >= now - 300` 在线用户全表扫描，校验和逐比特一致），纳入 `--group BT-30`；
    - **轨 C**（`--owns`：`packages/lint/src/semantic/`）：评估并补充语义级性能提示（如检测到仅为遍历而平行维护冗余数组或手写可简化为 `.filter(...).value.length` / `.values` 的反模式时给出清晰提示，零误报）。
3. **主控空闲隔离基准硬验收（同步收口 `[x] BT-30`）**：
    - 在无并行构建的空闲环境下独立运行 `python3 skills/blood-as-teacher/scripts/run_bench.py --group BT-30 --assert-target`：
        - `gh_archive_online_scan`（全流程 137K 插入 + 3,599 次扫描，以及单次扫描延迟）耗时 **`<= 1.06x` Blood `values_view()`**、峰值 RSS **`<= 1.50x` Blood**、扫描阶段分配次数 **`== 0`**；
        - 既有 `map_u64_lookup`、`map_insert_u64`、`map_str_insert`、`map_count_words`、`nested_map_vec_mut`、`interner_100k`、`forest_lru_64x64` 全组零回退并保持 `<= 1.06x` Blood。

### 阶段四：`CM-4` — 工具链热点采用与全仓/官网四语种文档防漂移闭环（前置：`CM-3` `[x]`，2 轨并发）

- **轨 A（编译器/工具链自举源码热点收敛）**
    - `--owns`：`packages/{compiler,genz,lint,pkgs,cli}/src/` 中为弥补旧 `Map` 无法遍历而额外维护平行键/值列表的纯内部模块
    - 任务：在已晋升的新 `stage0` 支撑下，筛查并简化因旧 `Map` 缺少 `.keys`/`.values` 而双份维护 `map + list` 的冗余结构，降低内存占用与维护复杂度（保持生成产物语义 100% 等价）。
- **轨 B（语言手册、技能与官网四语种文档同步 + 防漂移测试）**
    - `--owns`：`SKILL.md`、`rules/`、`docs/{zx_design_doc,rx_design_doc,blood_as_teacher}.md`、`packages/website/content/docs/{en,zh,ja,ko}/`、`packages/test/tests/docs/`
    - 任务：在语言手册与官网四语种集合章节补充 `Map<K, V>.values`、`Map<K, V>.keys`、`Set<T>.values` 与零拷贝列式扫描特性说明（内部编译器实现细节不写入官网用户文档），并将 GH Archive 在线人数统计示例纳入 `doc_examples_drift_test.ts` 真实编译与 Lint 校验全绿。
