# zray 全仓编程语言与编译器架构深度诊断及工程级根治蓝图（对标 LLVM / Rust / Go / Zig）

> **诊断基线**：`HEAD d90af9575`（`IR v37`，Wave 142 后最新状态）  
> **覆盖范围**：全仓 14 个包无死角穿透审计——`core`、`compiler`（`zx/frontend`、`zx/analysis`、`zx/modules`、`rx`、`verification`、`backends/{zig,hardware,verilog}`、`build/resident`）、`genz`（`node`、`printer`、`zx`、`analysis/{uniqueness,state,growth,simd,gateway,host}`）、`std`、`dsl`、`lint`、`cli`、`napi`、`pkgs`、`translib`、`test`，以及 `.zig-cache` 中实际生成的 Zig 产物。  
> **设计前提与红线约束**：100% 尊重 `docs/` 语言演进时间线与现有 zray 架构宪法——
>
> 1. **Zero Runtime & 静态链接**：所有特性编译为普通静态 Zig 代码，绝不引入 GC、解释器、专用运行库或通用动态引用计数对象头；
> 2. **结构化 Zig 生成**：以下蓝图中所有“目标生成 Zig 结构/逻辑”示意，均指通过 `genz.Builder` AST 原语构造并由统一 `printer` 输出，严禁字符串模板拼接或 `RawCode`；
> 3. **应用层无指针、纯 `const` 绑定与消费式语义**：保留 `[new_owner, value]` 元组契约、单可执行文件单函数、跨文件严格无环（DAG）、无用户自定义泛型、固定 RX 编排标签集、`std:*` 零 `mutable_opaque` 可变句柄。

---

## 执行摘要：全仓最核心的十个根源性判断

1. **值与集合内存模型存在系统性装箱税**：非递归复合类型的列表 `T[]` 仍被编译为指针数组 `[]const *const Struct`，叠加每个类型分裂出 `zx_type_*` / `value_*` / `view_value_*` 三套平行结构体与隐藏 `zx_origin` 字段，既破坏 CPU 缓存局部性，又倒逼编译器源码到处手搓二三十个平行 `u32[]`/`u64[]` 切片。
2. **`<Store>` 的“零拷贝结构共享”与“请求内存回收”在机制上互斥**：只要全程序任意一处写出标准的 `{ ...in.state, count: in.state.count + 1 }`（借用了旧状态的列表/字符串），`can_release_retired` 就会全局永久置 `false`，导致 Gateway 服务端每次请求的整块 Request Arena 100% 永久泄漏直至 OOM。
3. **近期落地的“子系统门面”与“类型分片”引入了新的编译期反模式**：门面未采用多函数静态导出，而是拼装出含 50+ 个可空字段的上帝 `Request`/`Response` 结构体；类型分片则是先生成 3.6 MB 单体 `types.zig` 字符串，再**用词法解析器重扫生成文本**切出 `24,192` 个微文件，且顶层 `types.zig` 仍全量重导出所有分片，一改全碎。
4. **前端类型表、RX 合一求解器与底座哈希表隐藏大量 $O(N^2)$ 甚至 $O(2^D)$ 退化**：`TypeTable` 无哈希索引（全表线性扫描 $O(T^2)$）；因缺零拷贝 `array.slice` 而滥用 `.splice(start, count, [])[1]` 触发整列克隆；`core/integer/map` 缺失 `tombstones` 计数导致墓碑填满后永久退化为 $O(N)$ 全表死扫；RX 类型合一 Union-Find 无路径压缩/按秩合并，Occurs Check 无访问位图呈 $O(2^D)$ 指数爆炸。
5. **缺少中端 Place/CFG IR 优化层，且错误联合返回值阻断 LLVM 自动向量化**：200 行 `.zx` 可膨胀为 4,050 行嵌套块 Zig，`loop.next` 每改一个字段就拷贝一次完整结构体；所有 `arr[i]` 显式返回 `error.IndexOutOfBounds` 污染 95% 纯函数签名为 `ErrorSet!T`，导致 LLVM `LoopVectorize` 因循环侧出口而全面放弃向量化。
6. **多目标运行时宿主（Gateway HTTP / JSON / WASM / N-API）存在生产级阻塞缺陷**：生成的 HTTP Gateway 是单线程同步无超时循环，**1 个不发完请求头的 TCP 连接即可永久冻死整台服务器（Slowloris DoS）**，且无 Keep-Alive、`accept` 瞬态错误或单请求 OOM 直接杀进程；N-API 遇到 `tagged_union` 直接触发 `unreachable` 编译器崩溃。
7. **`string` 的 UTF-8 契约在文档、标准库与 JSON 边界处于分裂态**：多处 `std:*` 与 CLI/WASM JSON 入口允许非法 UTF-8 字节混入 `string`，同时下游消费者因不敢信任 `string` 而反复重跑 $O(N)$ `utf8ValidateSlice` 全量校验。
8. **形式化验证（SMT/Z3）存在两处可靠性（Soundness）漏洞与严重进程风暴，硬件后端走“SMT 文本打印再重解析”弯路**：`verification` 漏检有符号 `INT_MIN % -1` 溢出与非 `void` 落空分支，且每次校验连启 3–4 个 Z3 进程；`hardware` 后端把类型化 IR 先格式化为 SMT-LIB2 字符串再重新词法语法解析回硬件图节点。
9. **`--serve` 常驻守护进程死锁/泄漏根因查明，构建与测试管线存在进程风暴**：`service.zig` 用 `.stdin = .ignore` 启动守护进程导致父管道监听立即失效，且 `watch.state == active` 时看门狗永久跳过超时检查；`packages/test` 拆出 ~700+ 个独立测试二进制链接与 >650 次冷启动 `node` 进程（`.zig-cache` 堆积 53 万文件）。
10. **语言与标准库急需补齐无句柄纯值原语**：完全缺失 `Map<K, V>` / `Set<K>`、受切片保护的名义递归类型、零拷贝 `array.slice`/`string.slice`、`std:json`、`std:time` 与密码学随机数 `std:random`。

---

## 第一章：值表示、内存布局、切片扩容与 `<Store>` 生命周期模型

### 1.1 聚合元素列表 `T[]` 被编译为指针数组 `[]const *const Struct`（系统语言中的装箱陷阱）

- **代码实证**：
    - [IR契约.md](../packages/core/IR契约.md#L114)、[element_storage.zx](../packages/genz/src/analysis/state/element_storage.zx#L36-L85)；生成产物 `zxc_module_a293809151d06485.zig`（L8-L17、L226-L250）。
- **机制与危害**：
    - `element_storage.zx` 仅对二维嵌套列表 `T[][]` 开启内联存储；其余所有 `Object[]`、`Tuple[]`、`TaggedUnion[]` 在生成的 Zig 中一律表示为 `[]const *const zx_type_...`，每追加一个元素都必须执行 `try allocator.create(zx_type_...)`。
    - 在 `std:fs.readdirMetadata`（[directories.zig](../packages/std/src/fs/directories.zig#L128-L166)）中，连 12 字节的 `TimestampNs` 都被指针装箱——遍历 10,000 个文件的目录竟触发 **40,001 次独立堆分配**！同时这也倒逼编译器自身在数千个 `.zx` 文件中手工维护十几列平行 `u32[]`/`u64[]` 切片。

#### 最优最佳实践根治蓝图（对标 Rust `Vec<T>` 连续平铺布局 + Place 投影 + 结构体字段重排）

1. **统一元素存储判定规则（`element_storage.zx`）**
    - **目标文件**：`packages/genz/src/analysis/state/element_storage.zx`、`packages/core/IR契约.md`、`packages/std/src/**`（同步调整 `std:*` C/Zig 宿主边界的返回切片元素类型）。
    - **判定不变量**：由于 zray 所有复合值均为纯值语义（语言规范明确禁止引用地址比较 `===`），除编译期检测到跨内联值环的自递归类型（见 3.2 节）外，**所有 `Scalar`、`Enumeration`、`Optional`、`Tuple`、`Object`、`TaggedUnion` 作为 `List(T)` 元素时一律返回 `.inlined`**。
    - **内存布局对比（以 `readdirMetadata` 的 `MetadataEntry[]` 为例）**：
        ```zig
        // 旧生成布局：1 次外层数组分配 + 4N 次独立堆分配，随机指针追逐（Pointer Chasing）
        // []const *const struct { name: []const u8, kind: Kind, size: u64, mtime: *const TimestampNs, ctime: *const TimestampNs }

        // 新规范平铺布局：整批目录仅 1 次连续缓冲区分配 + 1 个文件名紧凑字节池，100% 顺序预取命中
        pub const TimestampNs = struct { seconds: i64, nanoseconds: u32 }; // 16B 内联
        pub const MetadataEntry = struct {
            name: []const u8,      // align 8, offset 0  (16B)
            size: u64,             // align 8, offset 16 (8B)
            mtime: TimestampNs,    // align 8, offset 24 (16B)
            ctime: TimestampNs,    // align 8, offset 40 (16B)
            kind: EntryKind,       // align 1, offset 56 (1B + 7B tail pad = 64B，恰好 1 条 Cache Line！)
        };
        // 列表表示：ZxSlice(MetadataEntry)（连续平铺 MetadataEntry 数组）
        ```

2. **按位置投影（Place Projection）避免大元素栈上盲拷贝**
    - **目标文件**：`packages/genz/src/analysis/expressions/read/`、`packages/genz/src/analysis/collections/`。
    - **降级规则**：
        - **链式字段/下标读取**：当 IR 表达式链形如 `FieldRead(IndexRead(list, idx), field_k)` 或 `Match(IndexRead(list, idx))` 且中间 `IndexRead` 的引用计数 `use_count == 1` 时，`genz` **不生成** `const elem = list.ptr[idx];` 按值拷贝，而是直接生成基于地址的字段投影 `&list.ptr[idx]` → `list.ptr[idx].field_k`（LLVM 编译为单条基址变址加载 `ldr x0, [x_base, x_idx, lsl #6]`）；
        - **实参传递**：当 `list.ptr[idx]` 直接作为子函数参数传递时，直接发射 `callee(list.ptr[idx])`，由 Zig 编译器的 **PRO（Parameter Reference Optimization）** 对 $>16\text{B}$ 结构体自动改写为传只读指针 `*const T`，零栈拷贝；
        - **原地更新与追加**：`list.push(elem)` 直接在扩容后的槽位就地构造 `slice.ptr[slice.len] = .{ ... };`；独占列表上的 `arr[i] = next_elem` 直接生成 `slice.ptr[i] = next_elem;`；独占列表上的局部字段更新 `arr[i] = { ...arr[i], count: arr[i].count + 1 }` 直接合并为单字段写 `slice.ptr[i].count = next_count;`！

3. **编译期确定性字段对齐重排（Struct Field Layout Packing）**
    - **目标文件**：新增 `packages/genz/src/analysis/types/field_order.zx`，接入 `packages/genz/src/zx/types.zig`。
    - **重排算法**：
        - 对每个 `Object` 类型的逻辑字段列表 $0 \dots F-1$（当前按字段名 ASCII 序排列），计算每个字段物理类型的 `(align_bytes, size_bytes)`；
        - 按稳定键 `(-align_bytes, -size_bytes, logical_index)` 排序生成物理声明顺序（保证 16B/8B 对齐字段在前，4B 居中，2B/1B `bool`/`u8`/小枚举紧凑排在末尾），消除交错声明导致的内部 padding 空洞；
        - **求值顺序 100% 保真**：Zig 的 `.{ .a = expr_a, .b = expr_b }` 按字面量书写顺序求值。`genz` 在发射结构体构造字面量时，始终按 IR 规定的源码求值顺序先绑定有副作用/可能报错的子表达式，再填入结构体具名初始化器，语义 100% 等价。

---

### 1.2 三套平行类型宇宙（`zx_type_*` / `value_*` / `view_value_*`）、`zx_origin` 膨胀与指数级重复求值 Bug

- **代码实证**：
    - [types.zig](../packages/genz/src/zx/types.zig#L57-L75)、[plan.zx](../packages/genz/src/analysis/types/state/plan.zx#L81)、[small_value.zx](../packages/genz/src/analysis/state/small_value.zx#L140-L169)、[unboxed.zx](../packages/genz/src/analysis/state/unboxed.zx#L113-L125)。
    - 生成产物 `types/abi_96534658...zig`（L9-L14）与 `public_a80ce9b5d7615081.zig`（L2341-L2349）。
- **机制与危害**：
    1. 同一对象衍生出 `zx_type_*`（指针化 ABI）、`value_*`（带 `{ items, storage }` 的内部 State）及 `view_value_*`（裸切片按值 View），跨模块公开边界产生海量递归封送循环。
    2. 所有 `value_*` 结构体塞入隐藏字段 `zx_origin: ?*const zx_type_* = null`（+8~16B），使双字段轻量结构越过 16B 双寄存器上限。
    3. **指数级重复求值 Bug**：`public_a80ce9b5d7615081.zig:2342-2346` 在列表元素类型转换时未将源复合表达式绑定到局部变量，导致源结构体字面量被**原样复制展开 `2 + F` 次**（嵌套 $D$ 层呈 $O((2+F)^D)$ 膨胀）。

#### 最优最佳实践根治蓝图（对标 Zig PRO + LLVM `sret` NRVO + ANF 正规化）

1. **第一阶段（立即止血，单波可落地）：修复 `state_value/conversion` 重复展开 Bug**
    - **目标文件**：`packages/genz/src/analysis/state_value/`（结构体与列表元素跨表示转换发射器）。
    - **精确改法（ANF 临时绑定）**：
        - 在发射从 `value_*` 到 `zx_type_*`（或反向）的转换表达式前，检查源 AST 节点 `source_expr`：若 `source_expr` 不是简单的 `.identifier` 或无副作用字段链，必须在当前块先插入单次求值声明：
            ```zig
            const __zx_src_N = <source_expr>;
            ```
        - 若 `source_expr` 在编译期已知为刚构造的字面量（其 `.zx_origin` 必为 `null`），直接常量折叠省去 `if (__zx_src_N.zx_origin) |origin| origin else ...` 分支，直接构造目标值。

2. **第二阶段（架构根治）：三套平行类型合一为唯一规范按值 `CanonicalStruct`**
    - **目标文件**：`packages/genz/src/zx/types.zig`、`packages/genz/src/analysis/types/state/plan.zx`、`packages/genz/src/analysis/state/{small_value,unboxed}.zx`、`packages/compiler/build/partition/bridge.zig`。
    - **合一设计**：
        - 配合 1.1（列表元素平铺）与 1.4（切片统一为 24B `ZxSlice(T)`，见下），内部计算态与公开模块 ABI 态的字段类型达到 **100% 物理同构**！
        - **彻底删除**：① `zx_type_*` 中的 `*const` 子结构指针包装；② `view_value_*` 视图镜像结构；③ `zx_origin: ?*const zx_type_*` 隐藏回指字段；④ 跨公开入口生成的 `toPublic_*` / `fromPublic_*` 全树递归拷贝包装器（公开只读调用者与宿主需要暴露给纯外部 Zig 调用方时，仅在最外层应用导出门面提供零拷贝 `.items()` 视图辅助方法）。
    - **调用约定与寄存器效率证明**：
        - **入参 `fn foo(in: MyStruct)`**：Zig 语言规范规定值参数不可变，编译器前端在 ZIR→AIR 降级时自动实施 **PRO**——若 `@sizeOf(MyStruct) <= 16`（如 `{ a: u64, b: u64 }` 或单 `string`），直接装入 `x0, x1`（ARM64）/ `rdi, rsi`（x86_64）两个通用寄存器；若 `> 16B`，Zig 自动静默传递只读指针 `*const MyStruct`，完全无需 zray 手动套 `*const` 堆分配！
        - **出参 `fn foo(...) MyOutput`**：若 `@sizeOf(MyOutput) <= 16`，直接寄存器返回（例如 `[new_owner, bool]` 或小元组）；若 `> 16B`，LLVM 自动生成 `sret` 隐藏首参指针，被调函数的 `return .{ ... }` 直接在调用方的栈帧目标槽位就地写入（NRVO），**堆分配次数 = 0，跨边界转换指令 = 0**。

---

### 1.3 `<Store>` 长期内存模型悖论：结构共享（`...state`）直接关闭全局内存回收（服务端 OOM 定时炸弹）

- **代码实证**：
    - [Store独占区域回收参考.md](2026-10-05/Store独占区域回收参考.md#L9-L36)、[RX开发约定.md](../rules/RX开发约定.md#L53-L90)、[modules.zig](../packages/compiler/src/backends/zig/modules.zig#L749)。
- **机制与危害**：
    1. `frontend.storesOwnValues` 要求全程序所有 Store 写入均不借用旧 Store 内部切片才置 `can_release_retired = true`。只要任一处写出标准的 `store.app.s = { ...in.s, count: in.s.count + 1 }`，**全程序内存回收永久关闭，每次请求的整块 Request Arena 100% 永久驻留直至 OOM**。
    2. 即便 `can_release_retired = true`，处理 20 MB 请求体后仅更新 32B 状态也会把整座 20 MB Request Arena 钉在内存中；且 `<Store>` 缺乏并发读写协议，锁死 Gateway 多核扩展。

#### 最优最佳实践根治蓝图（对标 GHC Compact Regions + Rust `crossbeam-epoch` 三纪元无锁快照回收）

在 **100% 严守 Zero Runtime（无 GC、无后台扫描线程、无逐对象引用计数头）** 的前提下，由 `genz` 为每个声明了 `<Store>` 的应用静态生成以下三层确定性内存架构：

1. **核心状态数据结构（由 `genz/src/zx/state/` AST 生成）**

    ```zig
    pub const MAX_READER_SLOTS: usize = 128;
    pub const UNPINNED: u64 = std.math.maxInt(u64);

    pub const ReaderSlot = struct {
        epoch: std.atomic.Value(u64) align(64) = .init(UNPINNED), // 独占 64B 缓存行，消除伪共享
    };

    pub fn StoreCell(comptime T: type) type {
        return struct {
            /// 当前已发布快照指针（无锁并发读者通过 .acquire 原子加载）
            published: std.atomic.Value(*const T),
            /// 写者互斥锁（仅串行化 Store 提交者，读者完全无锁！）
            commit_mutex: std.Io.Mutex = .init,
            /// 双缓冲持久 Arena：regions[active] 承载当前代及增量晋升数据；regions[active ^ 1] 用于疏散压缩
            regions: [2]zx.Arena,
            active: u1 = 0,
            /// 存活字节与累计废弃字节精确账本（驱动 O(Live) 疏散压缩）
            live_bytes: usize = 0,
            dead_bytes: usize = 0,
            /// 等待旧读者排空后待 reset 的退役池标记
            pending_reset_epoch: ?u64 = null,
        };
    }
    ```

2. **物理隔离不变量与零拷贝增量晋升算法（Commit-Time Incremental Promotion）**
    - **铁律 1（Request Scratch 100% 即时归零）**：每个工作线程持有一个专属 `request_scratch: zx.Arena`。每次请求/调用结束写出响应后，**无条件执行 `request_scratch.reset(256 << 10)`**。`<Store>` 绝不再接管任何 `request_scratch` 块。
    - **铁律 2（$O(1)$ 归属判定 + 零拷贝增量复制 + DAG 共享保真）**：
        - 在一个请求执行期间，新状态值 `pending: T` 中触达的任意切片/字符串指针 `p` 只能有三种物理来源：① 编译期静态常量段 `.rodata`（`cap == 0` 且不在 `request_scratch`）；② 从旧快照 `in.state` 原样借用的持久区数据（已位于 `regions[active]` 中，即 `{ ...in.state, count: in.state.count + 1 }` 未改动的切片！）；③ 本次请求刚在 `request_scratch` 中新分配的切片。
        - 为 `zx.Arena` 增加区间总包围盒 `{ min_addr: usize, max_addr: usize }`（单块常态下就是 `ptr - chunk_base < chunk_end` 两条指令，多块下先过包围盒过滤再扫 2–3 个块节点）实现 `request_scratch.contains(ptr)`。
        - `genz` 按类型 `T` 的结构静态生成无反射特化函数 `promote_T(dst_arena: *zx.Arena, scratch: *const zx.Arena, forward_map: *PtrForwardMap, value: T, stats: *PromoteStats) !T`：
            - 若字段是标量或无嵌套切片的内联结构：按值直接返回（0 分配）；
            - 若字段是切片 `s` 且 **`!scratch.contains(s.ptr)`**：说明它来自 `regions[active]` 旧快照或 `.rodata`——**原指针原样零拷贝返回**（仅累加本次被替换掉的旧字段字节估算到 `dead_bytes`）！
            - 若 **`scratch.contains(s.ptr)`**：先查部署在 `scratch` 尾部的轻量开放寻址表 `forward_map`（防止同一请求内构造的菱形共享切片 `{ a: shared, b: shared }` 在晋升时退化膨胀为两份副本！）；若未命中，则在 `regions[active]` 中紧凑分配 `s.len` 个元素（晋升后置 `cap = 0` 冻结为持久不可变切片）、递归晋升其内部子切片，登记 `forward_map` 并累加 `live_bytes += s.len * @sizeOf(Elem)`。

3. **无锁读取协议与线性 $O(\text{Live})$ 双缓冲疏散压缩（Epoch-Based Compaction）**
    - **读者路径（0 锁、0 堆分配）**：
        1. 工作线程 `tid` 进入请求时：`const e = global_epoch.load(.monotonic); reader_slots[tid].epoch.store(e, .seq_cst);`
        2. 读取 `<Store>`：`const snap = store_cell.published.load(.acquire).*;`（直接零拷贝借用快照中的所有切片！）
        3. 请求结束 `request_scratch.reset` 后：`reader_slots[tid].epoch.store(UNPINNED, .release);`
    - **写者提交与阈值压缩路径**：
        1. 获取 `commit_mutex`；若 `pending_reset_epoch` 非空且扫描 `reader_slots` 确认所有活跃读者 `slot.epoch > target_epoch`，立即将退役池 `regions[active ^ 1].reset(64 << 10)` 彻底释放内存并清空标记；
        2. **正常增量提交**（当 `dead_bytes <= 2 * live_bytes` 或 `dead_bytes < 64 KiB`）：直接把 `pending` 中属于 `request_scratch` 的增量部分 `promote` 到 `regions[active]`，分配新根槽并用 `published.store(new_root, .release)` 原子切换；
        3. **双缓冲紧凑疏散**（当 `dead_bytes > 2 * live_bytes` 且旧池已排空）：翻转目标池为干净的 `standby = active ^ 1`，调用同一套静态生成的 `evacuate_T(&regions[standby], &regions[active], pending)` 将当前根全部存活可达切片紧凑搬入 `regions[standby]`（`.rodata` 依然跳过），重置 `live_bytes = compacted_bytes, dead_bytes = 0`，原子发布新根，推进 `global_epoch += 1` 并将旧池登记为 `pending_reset_epoch`！
    - **目标修改文件**：`packages/compiler/src/backends/zig/modules.zig`（移除 `storesOwnValues` 阻塞门控）、`packages/genz/src/zx/state/**`、`packages/genz/src/analysis/state/**`、`packages/core/src/memory/arena.zig`。
    - **效果**：`{ ...in.state, x: 1 }` 恢复 **100% 零拷贝**，Request Arena 每次请求结束 **100% 立即清零**，持久 Store 内存上限严格锁定在 $\le 3 \times \text{LiveBytes}$，且原生支持百核无锁并发读！

---

### 1.4 列表扩容的元数据分裂（`ZxHeader` vs `.storage`）与 Arena 2–3 倍死内存泄漏

- **代码实证**：
    - 生成物 `zxReserve`（`types/abi_1d294ca9...zig` L5-L19）、`zxAllocate`（`types/abi_70d6f4cb...zig` L3-L19）、[arena.zig](../packages/core/src/memory/arena.zig#L180-L209)。
- **机制与危害**：
    - `zxAllocate` 在独占扩容时从不调用 `allocator.remap` 或 `allocator.free`，导致 Arena 内循环 `push` 遗留 100% 历史旧缓冲死内存 + 最高 50% 2 的幂向上取整碎片；同时外层 24B `{ items, storage }` 与堆上负偏移 `ptr - 16` 的非原子 `ZxHeader` 双重维护状态。

#### 最优最佳实践根治蓝图（对标 Go 三字长切片容量截断 + Perceus 原地 `remap`）

1. **废除堆上 `ZxHeader` 与 `.storage` 包装，统一为 24 字节无头三字长值切片 `ZxSlice(T)`**
    - **目标文件**：`packages/genz/src/analysis/collections/**`、`packages/genz/src/analysis/growth/**`、`packages/genz/src/zx/types.zig`。
    - **精确内存布局与 `cap == 0` 哨兵不变量**：
        ```zig
        pub fn ZxSlice(comptime T: type) type {
            return struct {
                ptr: [*]T = undefined,
                len: usize = 0,
                cap: usize = 0, // 核心不变量：cap == 0 表示只读借用/共享/.rodata；cap >= len (且 cap > 0) 表示当前绑定独占拥有 ptr[0..cap]！

                pub inline fn items(self: @This()) []const T {
                    return if (self.len == 0) &.{} else self.ptr[0..self.len];
                }
                /// 共享化/借用化转换（Go 式三下标截断 s[a:b:b] 的零开销加强版）：仅清零 cap，1 条寄存器置零指令，0 内存写！
                pub inline fn share(self: @This()) @This() {
                    return .{ .ptr = self.ptr, .len = self.len, .cap = 0 };
                }
            };
        }
        ```
    - **为什么 `cap == 0` 哨兵设计是最优解**：
        - **静态字面量 / 外部入参 / 子切片 `slice(a, b)` / 非独占分支共享**：一律令 `cap = 0`。此时执行 `push` 时，快路径判断 `if (s.len < s.cap)`（无符号比较 `len < 0`）恒为 `false`（仅 **1 条 `cmp` + `b.hs` 指令**，无需额外检查 `storage == .dynamic` 或读取 `ptr - 16` 缓存行！）；
        - **独占快路径（Unique Push）**：当 `s.len < s.cap` 为真时，直接证明：① 内存非 `.rodata`；② 无任何其他活跃别名共享该尾部空间；③ 容量充足。快路径生成代码仅 **3 条机器指令**：
            ```zig
            if (s.len < s.cap) {
                s.ptr[s.len] = elem;
                return .{ .ptr = s.ptr, .len = s.len + 1, .cap = s.cap };
            }
            return zxGrowPush(T, allocator, s, elem);
            ```
        - **零线程竞争**：共享状态编码在按值传递的局部寄存器/栈槽 `cap = 0` 中，彻底消除了两个线程并发读写堆上同一个 `ZxHeader.committed` 的数据竞争隐患，且每次列表分配直接省下 16 字节前置头！

2. **升级 `zxGrow` 与 `zx.Arena.resize`，实现 Arena 尾部零拷贝原地延展 + $1.5\times$ 增长因子**
    - **目标文件**：`packages/core/src/memory/arena.zig`（L186-L209）与 `genz` 扩容辅助函数发射器。
    - **在 `zxGrow` 中区分独占重分配与共享复制**：
        ```zig
        fn nextCapacity(current: usize, min_needed: usize) usize {
            // 1.5x 增长因子（允许通用分配器复用前序释放块，消除 2^k 最高 50% 尾部浪费）
            const grown = current + (current >> 1);
            return @max(min_needed, @max(8, grown));
        }

        pub fn zxReserveExclusive(comptime T: type, allocator: std.mem.Allocator, s: ZxSlice(T), additional: usize) !ZxSlice(T) {
            const needed = try std.math.add(usize, s.len, additional);
            if (needed <= s.cap) return s;
            const new_cap = nextCapacity(if (s.cap > 0) s.cap else s.len, needed);

            if (s.cap > 0) {
                const old_mem = s.ptr[0..s.cap];
                // 1) 优先尝试原地延展或由底层分配器 remap（命中 Arena 块尾部仅改 self.end，0 拷贝、0 死内存！）
                if (allocator.remap(old_mem, new_cap)) |remapped| {
                    return .{ .ptr = remapped.ptr, .len = s.len, .cap = new_cap };
                }
                // 2) 跨块分配新缓冲后，立即归还旧块（通用 GPA 回收内存，Arena 若恰在块尾也可回退游标）
                const fresh = try allocator.alloc(T, new_cap);
                @memcpy(fresh[0..s.len], s.ptr[0..s.len]);
                allocator.free(old_mem);
                return .{ .ptr = fresh.ptr, .len = s.len, .cap = new_cap };
            } else {
                // 旧切片为借用/共享/.rodata：分配新块并拷贝有效前缀，绝不释放旧指针
                const fresh = try allocator.alloc(T, new_cap);
                if (s.len > 0) @memcpy(fresh[0..s.len], s.ptr[0..s.len]);
                return .{ .ptr = fresh.ptr, .len = s.len, .cap = new_cap };
            }
        }
        ```
    - **同步增强 `packages/core/src/memory/arena.zig` 的 `resize`（L186-L199）**：当 `self.last(memory)` 为真但 `start + new_len > chunk.size` 时，增加调用 `self.child.rawResize(bytes(chunk), chunk_align, header + start + new_len, ret_addr)`——若底层页分配器支持原地扩页，连跨 Chunk 拷贝都彻底省去！

---

### 1.5 `string` 与 `u8[]` 的 UTF-8 类型契约分裂（非法字节注入 + 下游重复 $O(N)$ 全扫）

- **代码实证**：
    - [zx_design_doc.md](zx_design_doc.md#L185-L190) vs [IR契约.md](../packages/core/IR契约.md#L36)；穿透点：[encoding.zig](../packages/std/src/encoding.zig#L56-L60)（`sliceBytes`）、[directories.zig](../packages/std/src/fs/directories.zig#L79-L103)（`readdirMetadata`）、[blake3.zig](../packages/std/src/crypto/blake3.zig#L45)、[batch.zig](../packages/std/src/child_process/batch.zig#L92)、[cli/input/json.zx](../packages/genz/src/analysis/host/cli/input/json.zx#L57-L71)、[cli/output/write.zx](../packages/genz/src/analysis/host/cli/output/write.zx#L73-L87)。
- **机制与危害**：安全代码可构造截断 UTF-8 的 `string` 并经 JSON 入口注入任意字节或输出非法 JSON；同时下游 `writeText`/`writeStdoutText`/`encodeUtf8`/`url`/`http` 被迫每次重跑 $O(N)$ `utf8ValidateSlice`。

#### 最优最佳实践根治蓝图（对标 Rust `str` 构造期类型安全不变量 + SIMD 向量化校验）

1. **统一文档与类型系统契约**
    - 修订 `packages/core/IR契约.md:36` 与 `packages/std/README.md`：**`Scalar.String`（`string`）在运行期恒为合法 UTF-8 编码字节序列；任意二进制数据必须且只能使用 `u8[]`**。

2. **闭合全部外部构造入口（附 SIMD UTF-8 校验器）**
    - **在 `packages/core/src/utf8.zig` 提供全局共享 SIMD 校验器 `isValidUtf8(input: []const u8) bool`**：
        - 每次按 32 字节加载 `const chunk: @Vector(32, u8) = input[i..][0..32].*`；
        - **纯 ASCII 快路径**：`if (@reduce(.Or, chunk) < 0x80)` 单条向量归约指令一次放行 32 字节（吞吐量 >15 GB/s，是逐字节状态机的 15–20 倍）；
        - 遇到含 `>= 0x80` 的块时回退至 Keiser–Lemire 双查表 SIMD 算法或 `std.unicode.utf8ValidateSlice` 处理块及跨界字节。
    - **逐个封堵穿透口**：
        - `packages/std/src/encoding.zig`：废弃返回 `string` 却不做边界校验的 `sliceBytes`（迁移至 9.1 节的 `string.slice(start, end)`，在 `start` 与 `end` 两点执行 $O(1)$ UTF-8 码点边界断言：`inline fn isCharBoundary(s: []const u8, idx: usize) bool { return idx == s.len or (idx < s.len and (s[idx] & 0xC0) != 0x80); }`——因为合法 UTF-8 中唯有后续字节形如 `10xxxxxx`，仅需 **2 条位运算指令**即可 100% 阻止半个汉字/Emoji 截断！）；新增 `decodeUtf8Lossy(allocator, bytes: u8[]): string`（先跑 `isValidUtf8`，若全合法**零拷贝直接借用原切片返回**，仅含坏字节时才分配并替换为 `U+FFFD`）；
        - `packages/std/src/fs/directories.zig`：`readdirMetadata` 对系统返回的 `entry.name` 调用 `isValidUtf8`，非法文件名返回显式 `InvalidUtf8` 错误；同时新增 `readdirMetadataBytes`（`name: u8[]`）供底层工具无损遍历任意 POSIX 字节路径；
        - `packages/std/src/crypto/blake3.zig:45` 与 `child_process/batch.zig:92`：文件路径转系统调用前无需重扫 UTF-8（仅检查不含内部 `\x00` 字节返回 `InvalidPath`）；`batch.zig` 错误原因改用受控枚举或经合法性保证的静态 ASCII 串；
        - `packages/genz/src/analysis/host/{cli,wasm,gateway}/`：JSON 解析器在将 JSON string 赋给 `Scalar.String` 时强制校验 UTF-8 及合法代理对解码；将 `List(u8)` 映射为 JSON 数值数组 `[number]`（与 `Scalar.String` 彻底解耦）。

3. **摘除全部消费端冗余 $O(N)$ 全扫**
    - 闭合构造端后，物理删除 `std/src/fs/files.zig`（`writeText`/`appendText`）、`std/src/process.zig`（`writeStdoutText`/`writeStderrText`）、`std/src/encoding.zig`（`encodeUtf8` 变为与 `bytes.fromText` 对称的 **$O(1)$ 零开销视图转换**）、`std/src/http/`、`std/src/url/`、`std/src/querystring/` 中所有入口处的重复 `utf8ValidateSlice` 调用。

---

## 第二章：底座数据结构、未定义行为（UB）风险与唯一性（Perceus/MVS）求解器

### 2.1 `core/integer/map` 墓碑饱和导致 $O(N)$ 永久死扫，以及全仓哈希表的 `urem` 与 `.push` 扩容

- **代码实证**：
    - [integer/map/model.zx](../packages/core/src/integer/map/model.zx#L1-L6)、[capacity.zx](../packages/core/src/integer/map/capacity.zx#L11-L25)、[remove.zx](../packages/core/src/integer/map/remove.zx#L19-L28)、[find.zx](../packages/core/src/integer/map/find.zx#L20-L49)；[u64_map/grow.zx](../packages/core/src/u64_map/grow.zx#L20-L36)、[u64_map/probe.zx](../packages/core/src/u64_map/probe.zx#L21-L48)、[bytes/index/insert.zx](../packages/core/src/bytes/index/insert.zx#L22-L48)。
- **机制与危害**：`integer/map` 删键写墓碑减 `count` 但无 `tombstones` 计数，频繁增删把空槽全部变成墓碑后永不触发 rehash，未命中查询 **100% 永久退化为扫满全表 $O(\text{capacity})$**；4 套哈希表在 $2^k$ 容量上用慢速 64 位无符号除法 `% capacity`（20–35 周期），扩容用循环 `.push` 反复重分配，`bytes/index/insert.zx` 每次插入探测两遍。

#### 最优最佳实践根治蓝图（对标 Rust `hashbrown` 控制字节 + 无墓碑后移删除 Robin-Hood 哈希）

1. **统一底座哈希模型：无墓碑后移删除（Backward-Shift Deletion）+ 位掩码寻址**
    - **目标文件**：合并精简 `packages/core/src/integer/map/` 与 `packages/core/src/u64_map/` 为统一实现，同步升级 `packages/core/src/bytes/index/` 与 `packages/compiler/src/rx/analysis/project/index_map.zig`。
    - **状态模型（零墓碑字段、负载恒准）**：
        ```ts
        // packages/core/src/u64_map/model.zx
        export type Map = {
            states: u8[] // 0 = Empty, 1..255 = H2 指纹 ((hash >> 57) | 0x80)，1B/槽极致紧凑！
            keys: u64[]
            values: u64[]
            count: u64 // 真实存活元素数；因无墓碑，占用槽数恒等于 count！
        }
        ```
    - **哈希混淆与 1 周期掩码寻址**：
        - 对整数键执行 64 位斐波那契/Wyhash 终混函数消除低位聚集：
          `h = mix64(key)`（两次异或移位乘法），取 `mask = capacity - 1`，起始桶 `slot = andBits(h, mask)`，短指纹 `tag = orBits(h >> 57, 0x80)`（非零单字节）。
        - 查找时先比对 `states[idx] == tag`（1 字节比较过滤掉 99.2% 的哈希冲突，避免无效加载 8B `keys[idx]` 或解引用 `bytes` 切片！），遇到 `states[idx] == 0` 立即终止。
    - **无墓碑后移删除算法（Backward-Shift Deletion，彻底根治墓碑死扫）**：
        - 定位到待删除槽位 `hole` 后，考察紧邻槽 `next = andBits(hole + 1, mask)`：
            - 若 `states[next] == 0`（本来就是空槽）或该元素的自然起始桶 `ideal = andBits(mix64(keys[next]), mask)` 恰好等于 `next`（说明它没有被挤占偏移，即探测距离 DIB = 0）：停止循环，将 `states[hole] = 0`，`count -= 1`；
            - 否则（`next` 处的元素是被挤占推后的元素）：将 `states[next]`、`keys[next]`、`values[next]` 整体前移一格填入 `hole`，令 `hole = next` 继续下一轮（平均仅需移动 $< 1.5$ 个槽位）！
        - **数学性质证明**：删除操作保持探测链连续无断口，表中**永远不存在 Tombstone 状态**，`count` 与真实占用槽数恒等，未命中查询平均探测长度恒定 $< 1.5$，永无同容量清理 Rehash 开销！

2. **批量零初始化分配与单次探测 `findOrPrepareSlot`**
    - **消除 `.push` 循环建桶**：分配新表容量 `cap` 时，直接调用单次定长零填充原语 `bytes.zeros(allocator, cap)` 初始化 `states`，单次定长分配 `keys` 与 `values`。
    - **单次探测插入协议（修复 `bytes/index/insert.zx` 双重探测）**：
        - `probeSlot(map, bytes_pool, target_bytes, hash)` 直接返回 `{ found: bool, slot: u64 }`：命中返回已有槽位；遇到 `states[slot] == 0` 直接返回该首个空槽坐标。外层 `insert` 若 `!found`，先确保扩容容量（扩容阈值 `count * 8 >= capacity * 7`，即 87.5% 高负载因子），随后直接写入 `slot`，探测次数严格减半。

---

### 2.2 `core/memory` 中的 `std.ArrayList` 私有布局强转、`align 1` 降级、`ScratchArena` 错位与浅拷贝泄漏

- **代码实证**：
    - [column_transfer.zig](../packages/core/src/memory/column_transfer.zig#L55-L99) 及 [L236-L338](../packages/core/src/memory/column_transfer.zig#L236-L338)、[rows.zig](../packages/core/src/memory/rows.zig#L21-L55) 及 [L403-L431](../packages/core/src/memory/rows.zig#L403-L431)、[columns.zig](../packages/core/src/columns.zig#L295-L392)、[arena.zig](../packages/core/src/memory/arena.zig#L18-L39) 及 [L124-L165](../packages/core/src/memory/arena.zig#L124-L165)。
- **机制与危害**：`column_transfer.zig` 将 `std.ArrayList` 强转为私有 `LengthSlot` 篡改 `.len`，空切片 `@alignCast` 存 Debug panic 隐患，且有效拷贝漏写 `@alignCast` 导致 16B 切片退化为 `align 1` 逐字节加载存储；`rows.zig` 对 `.auto` 布局联合体字节重解释且步长乘法无溢出保护；`ScratchArena` 16B 头配 8B 块对齐导致 `initCapacity` 50% 概率立即溢出重分配；`columns.own` 无 `errdefer` 且对嵌套切片浅拷贝。

#### 最优最佳实践根治蓝图（对标 Zig 编译期类型化分派表 + 16B 自然对齐契约）

1. **`packages/core/src/memory/arena.zig` 精确对齐与异常安全修复**
    - 定义模块级常量：`const chunk_align: std.mem.Alignment = .@"16"; comptime { std.debug.assert(header % 16 == 0); }`。
    - 将第 34、109、146、149、163 行所有 `.of(Chunk)` 统一替换为 `chunk_align`。如此 `chunk` 起始地址恒为 16 的倍数，`base(chunk) = @intFromPtr(chunk) + 16` 也恒为 16 的倍数，`initCapacity(child, size)` 后首次任意 $\le 16\text{B}$ 对齐分配 `alignment.forward(base(chunk)) == base(chunk)` **100% 零浪费命中预分配块**！
    - 修复 `alloc` 中慢路径状态修改顺序：先保存局部变量 `var prev_chunk = self.current; var prev_end = self.end;`，仅在 `rawAlloc` 成功返回非空指针后才推进 `self.current` 与链表尾指针，保证 OOM 后 Arena 仍处于完好可 `deinit`/`rewind` 状态。

2. **`packages/core/src/memory/column_transfer.zig` 编译期类型化列适配器（零私有字段强转 + 满速对齐拷贝）**
    - 删除 `LengthSlot`（L55-L61）及所有 `@ptrCast(list)` 强转。改为编译期生成每个具体列字段类型 `ColList = std.ArrayList(Elem)` 的正规操作包装：
        ```zig
        fn reserveAndSlice(comptime Elem: type, list: *std.ArrayList(Elem), allocator: std.mem.Allocator, count: usize) ![]Elem {
            if (count == 0) return &.{};
            try list.ensureUnusedCapacity(allocator, count);
            const dst = list.unusedCapacitySlice()[0..count];
            list.items.len += count; // 走标准公开字段语义，容量已由上一行担保
            return dst;
        }
        ```
    - 在切片读取端修复空切片与对齐丢失：
        ```zig
        if (byte_slice.len == 0) return &.{};
        const aligned: []align(@alignOf(Value)) const u8 = @alignCast(byte_slice);
        const typed = std.mem.bytesAsSlice(Value, aligned);
        @memcpy(dst, typed); // LLVM 直接生成 ldp/stp q0, q1 向量化宽拷贝！
        ```

3. **`packages/core/src/memory/rows.zig` 与 `packages/core/src/columns.zig` 安全重构**
    - 在 `rows.zig` 中删除 `bytesValue` 对 `.auto` union 的 `std.mem.asBytes` 切片重解释，改为按 `Scalar` 标签 `switch` 直接构造对应标量变体；将 `index * stride + offset` 统一替换为：
        ```zig
        const row_off = std.math.mul(usize, index, stride) catch return error.InvalidTableLayout;
        const field_off = std.math.add(usize, row_off, offset) catch return error.InvalidTableLayout;
        if (field_off + size > buffer.len) return error.InvalidTableLayout;
        ```
    - 在 `columns.zig` 的 `own()` 中改为走 `comptime` 递归深拷贝函数 `cloneOwned(comptime T: type, allocator: std.mem.Allocator, val: T) !T`：
        - 标量直接返回；`?Child` 递归拷贝非空载荷；`[]const Elem` 分配新切片并对每个元素递归调用 `cloneOwned(Elem, ...)`（循环内配局部计数 `errdefer for (out[0..copied]) |item| freeOwned(Elem, allocator, item); errdefer allocator.free(out);`），在顶层字段循环上同样配已拷字段 `errdefer` 释放链，彻底消除 OOM 泄漏与多层切片悬垂指针。

---

### 2.3 `ir/fingerprint` 二次方字节拼接与 IR 表稀疏列膨胀

- **代码实证**：
    - [ir/fingerprint/block.zx](../packages/core/src/ir/fingerprint/block.zx#L29-L161)、[function_table/root.zig](../packages/core/src/function_table/root.zig#L12-L22)、[function_table/storage.zig](../packages/core/src/function_table/storage.zig#L44-L65)、[control_table/storage.zig](../packages/core/src/control_table/storage.zig#L7-L78)、[assume.zx](../packages/compiler/src/zx/ir/canonical/refinement/assume.zx#L69-L74)。
- **机制与危害**：`ir/fingerprint` 每个标量分配 8B 切片并层层递归 `bytes.join`（深 $D$ 时 $O(D^2)$ 拷贝）；`FunctionTable` 22 列中 11 列为极稀疏的 FFI 字段；空 Store/空契约仍逐函数堆分配；死代码 `core/src/refinement.zig` 残留，现役 `assume.zx` 逐 1 元素 `.push(0)` 空转 $2 \times \text{SymbolId}$ 轮。

#### 最优最佳实践根治蓝图（对标 Zig `InternPool` 冷热侧表分离 + 零分配流式哈希状态机）

1. **零堆分配单趟流式 IR 指纹计算（Streaming Pre-Order Hasher）**
    - **目标文件**：重构 `packages/core/src/ir/fingerprint/**`。
    - **算法与编码协议**：
        - 维护栈上/工作区复用的固定 4,096 字节缓冲 `buf: [4096]u8`、`pos: usize = 0` 与滚动 `std.crypto.hash.Blake3`（或 `Wyhash`）状态机；提供内联 `writeTag(u8)`、`writeU32Le(u32)`、`writeU64Le(u64)`、`writeLengthPrefixedBytes([]const u8)`（总是先写 `u64` 长度再写内容，从编码构造上杜绝边界歧义碰撞！）。
        - 用单个显式迭代工作栈 `stack: ArrayList(VisitItem)` 按前序遍历 `ControlBlock` 与 `ExpressionTable`：遇到每个节点直接写入 `(node_kind, child_count, immediate_scalars...)` 并把子节点逆序压栈——**0 次中间 `u8[]` 堆分配，0 次 `bytes.join` 拷贝，时间复杂度严格 $O(N_{\text{nodes}})$**。

2. **`FunctionTable` / `SignatureTable` 冷热分表与空表静态单例**
    - **目标文件**：`packages/core/src/function_table/{root,storage}.zig`、`packages/core/src/control_table/storage.zig`、`packages/core/IR契约.md`。
    - **精确列拆分设计**：
        - 主表 `FunctionTable` 仅保留所有函数高频访问的 11 列热数据（`names`, `inputs`, `outputs`, `errors`, `bodies`, `visibilities`, `io`, `process`, `concurrent`, `pure`, `external_index: []const u32`），其中普通 ZX/RX 函数的 `external_index[fn_id] = std.math.maxInt(u32)`；
        - 新增紧凑侧表 `ExternalFunctionTable`（仅存储那 <5% 的 `.d.zx` 外部声明行的 `module_name`, `symbol_name`, `header_path`, `link_lib`, `calling_convention` 等 11 列），主表体积立减 **~65%**，遍历全程序函数签名时 L1/L2 Cache 命中率翻倍！
    - **消除空描述符堆分配与死代码**：
        - 在 `function_table/storage.zig:44-65` 中定义模块级编译期常量 `const empty_store_table: StoreTable = .{}; const empty_contract_table: ContractTable = .{};`，当函数 `stores.count() == 0` 或 `contracts.count() == 0` 时直接借用静态常量切片，不调 `allocator.alloc`；
        - 在 `control_table/storage.zig` 的 `reserveBlock` 中加 `if (req == 0) continue;`；
        - `git rm packages/core/src/refinement.zig`；将 `compiler/src/zx/ir/canonical/refinement/assume.zx:69-74` 的逐元素 `.push(0)` 改为 `const pad = bytes.zeros(allocator, needed_len); state.known.concat(pad)` 一步到位。

---

### 2.4 唯一性（Perceus/MVS）求解器的 `page_allocator` TLB 风暴、`packed struct(u3)` 原子 UB 与全局重启

- **代码实证**：
    - [memo.zig](../packages/genz/src/zx/uniqueness/memo.zig#L60-L64)、[work.zig](../packages/genz/src/zx/uniqueness/work.zig#L30-L45)、[summaries.zig](../packages/genz/src/zx/uniqueness/summaries.zig#L27-L34) 及 [L126-L168](../packages/genz/src/zx/uniqueness/summaries.zig#L126-L168)、[ahead.zig](../packages/genz/src/zx/uniqueness/ahead.zig#L145-L177)、[cycle.rx](../packages/genz/src/analysis/uniqueness/program/driver/cycle.rx#L20-L31)、[store_interference.zx](../packages/genz/src/analysis/uniqueness/order/store_interference.zx#L23-L56)。
- **机制与危害**：`Memo.init` 等 25+ 处忽略传入分配器硬编码 `page_allocator`，多线程频繁 `mmap`/`munmap` 触发全核 TLB Shootdown；`packed struct(u3)` 裸字节 `*u8` 原子写若超 7 触发 LLVM `i3` UB 且 `.monotonic` 在 ARM64 下无 happen-before 保障；`Ahead.Pool.Ring` 重复塞入陈旧索引；单点扩容重启全图 `Settle -> Demand`；`store_interference.zx` $O(S \cdot E)$ 扫描；同结构体不相交切片字段互相污染降级。

#### 最优最佳实践根治蓝图（对标 Lean 4 / Koka 模块化拓扑 Perceus + 分离字段所有权 + 前缀和索引）

1. **修复并发内存序、原子类型安全与线程局部持久 Arena**
    - **目标文件**：`packages/genz/src/zx/uniqueness/{memo,work,summaries,ahead,bodies,program}.zig`。
    - **具体修复项**：
        - `memo.zig:60`：删除 `_ = backing;`，改为 `ArenaAllocator.init(backing)`（上游统一传入 `std.heap.smp_allocator`）；全局清查 `packages/genz/src/zx/` 下所有 `std.heap.page_allocator` 调用，Worker 线程启动时各自创建 1 个线程局部 `worker_scratch: zx.Arena = .init(std.heap.smp_allocator)`，每分析完一个函数执行 `worker_scratch.rewindRetainingCapacity(top)`——**整个唯一性求解阶段 `mmap`/`munmap` 次数降为常数 $O(\text{Workers})$**！
        - `summaries.zig:27-34`：将 `Level` 改为普通字节对齐枚举 `pub const Level = enum(u8) { unvisited = 0, settling = 1, settled = 2, ... }`，读取摘要状态使用 `@atomicLoad(Level, ptr, .acquire)`，写入摘要数据完毕后再 `@atomicStore(Level, ptr, .release)`，严格建立 ARM64 跨线程可见性屏障；
        - `ahead.zig:145-177`：在 `Pool` 中维护原子去重位图 `in_ring: std.atomic.Value(u64)`（64 槽位恰好 1 个 `u64` 字！）：入队前执行 `if ((in_ring.fetchOr(@as(u64, 1) << slot, .acq_rel) & (@as(u64, 1) << slot)) != 0) return;`，出队时 `fetchAnd(~(@as(u64, 1) << slot), .acquire)`，彻底根绝重复陈旧槽位占满队列。

2. **利用 zray 跨文件严格 DAG 性质：单趟自底向上参数化唯一性摘要（消灭全图重启）**
    - **目标文件**：`packages/genz/src/analysis/uniqueness/program/driver/`、`packages/genz/src/zx/uniqueness/summaries.zig`。
    - **核心理论突破**：zray 语言在设计上保证**跨文件调用图是严格有向无环图（DAG）**，仅允许单文件函数内部的直接自递归！当前求解器之所以需要 `Outcome.Grew` 全局循环重启（且跨入口构建时 `reentry` 清表重算），是因为它把“调用方传入实参是否独占（Demand）”混入了被调函数的分析状态中。
    - **参数化关系摘要（Relational Uniqueness Summary）模型**：
        - 对有 $P$ 个聚合/切片输入槽位的函数 $f$，一次性计算与调用方无关的纯函数属性 `Summary(f)`：
            - `borrows_only_mask: u64`：哪些输入参数槽在 $f$ 内仅做只读访问且从不逃逸到返回值或 `<Store>`（因此调用方传入时即便后续还要用，也可安全借用而不丧失调用方自身的独占权）；
            - `consumes_in_place_mask: u64`：若调用方以独占所有权（Unique）传入参数 $p$，$f$ 能否直接原地复用/扩容 $p$ 的底层缓冲作为输出；
            - `output_aliases_input_mask: [OutSlots]u64`：返回值槽 $q$ 可能借用自哪些输入参数槽 $p$。
        - **求解流程**：对单函数内部自递归用最多 3 轮局部不动点迭代收敛 `Summary(f)`；跨函数沿 DAG 逆拓扑序（叶子 → 根）并行**只算一遍**即可得出全程序 100% 精确解！并且 `Summary(f)` 只依赖 $f$ 及其下游被调函数的摘要，可直接写入 3.4 节的二进制语义缓存跨构建永久复用！

3. **结构体分离字段路径追踪（Split-Field Ownership）与 $O(1)$ 前缀和干扰查询**
    - **分离字段投影**（`packages/genz/src/analysis/uniqueness/state/`）：将所有权追踪单元从粗粒度 `(SymbolId)` 细化为一层投影键 `PlaceKey = packed struct(u64) { symbol: u32, field_idx: u16, kind: u16 }`（`field_idx = 0xFFFF` 代表整对象）。当代码执行 `const view = state.items; const next = state.statements.push(stmt);` 时，`state.items` 被标为 `.shared`，而兄弟字段 `(state, statements_idx)` 保持 `.exclusive`，直接触发原地 `push`，消除编译器自举代码中最常见的隐式 $O(N^2)$ 数组克隆！
    - **$O(1)$ 前缀和消除 `store_interference.zx` 二次方扫描**：
        - 在单函数求值序编号 `0..T` 确定后，按 Store 槽位 $s$ 预扫描一遍构造 `write_prefix[s][0 .. T + 1]: u32[]`（记录时间点 $t$ 之前对 Store $s$ 发生 `store_set` 或可能写 $s$ 的子调用累计次数）；
        - 此后检查任意借用区间 `[first_step, last_step]` 是否被 Store 写入干扰，直接计算 `write_prefix[s][last_step] - write_prefix[s][first_step] != 0`——**单次减法 $O(1)$ 完成**！

---

## 第三章：前端词法/语法、ZX 类型系统、RX 合一求解与模块缓存

### 3.1 `TypeTable` 零哈希索引（$O(T^2)$ 全表线扫）与 `.splice(..., [])[1]` 隐式全列克隆

- **代码实证**：
    - [type_table/root.zig](../packages/core/src/type_table/root.zig#L6-L13)、[semantic/types/find.zx](../packages/compiler/src/zx/analysis/semantic/types/find.zx#L15-L49)、[scan.zx](../packages/compiler/src/zx/analysis/semantic/types/scan.zx#L17-L97)、[nominal/find.zx](../packages/compiler/src/zx/analysis/semantic/types/nominal/find.zx#L20-L72)、[merging/candidate.zx](../packages/compiler/src/zx/analysis/semantic/merging/candidate.zx#L40-L60)、[splice_removed.zx](../packages/genz/src/analysis/expressions/read/splice_removed.zx#L16-L54)、[objects/conform.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/objects/conform.zx#L61-L86)。
- **机制与危害**：`TypeTable`、`NominalOrigins`、`NameCache` 均无哈希索引，每次构造或跨模块合并类型都执行 $O(T^2 \cdot \bar{F})$ 全表线扫与逐字段字符串比对；`merging/candidate.zx` 用 `.splice(first, count, [])[1]` 截取子数组时，`genz` 未消除无用的 `[0]` 克隆，每合并一个对象类型就把整张 `field_names` 列全量克隆一遍！

#### 最优最佳实践根治蓝图（对标 Zig `InternPool` Hash-Consing + 全局字符串驻留 + 零拷贝子切片降级）

1. **全编译器标识符/路径符号驻留池（`StringInterner` → `StringId: u32`）**
    - **目标文件**：`packages/core/src/bytes/intern.zig`（基于 2.1 节优化表封装）、`packages/compiler/src/zx/frontend/`、`packages/core/src/type_table/root.zig`。
    - **设计**：词法扫描器识别出标识符或类型名时立即驻留为 `StringId: u32`（同时预驻留全部内置关键字与原语类型固定小 ID）。`TypeTable` 的 `field_names`、`names`、`labels` 同步提供 `u32[]` 驻留列——此后全编译器所有字段名等价判断从 16B 切片 `memcmp` 降为 **1 周期 `u32 == u32`**，排序比较通过驻留时附带的字典序秩或单次查表完成。

2. **为 `TypeStorage` 与 `NominalOrigins` 增设确定性开放寻址哈希桶**
    - **目标文件**：`packages/compiler/src/zx/analysis/semantic/types/`、`packages/compiler/src/zx/analysis/semantic/merging/`。
    - **数据结构与哈希公式**：
        ```ts
        // 附加在 TypeStorage / MergeState 上的索引结构（不影响输出 IR TypeColumns 二进制契约）
        type TypeHashIndex = {
            buckets: u32[] // 长度 2^k，空桶存 0xFFFFFFFF，非空存桶首 TypeId
            next_in_bucket: u32[] // 与 TypeTable 行等长，存同桶下一个冲突 TypeId
            hashes: u64[] // 缓存每行类型的 64-bit 规范哈希，扩容与跨表合并直接复用无需重算！
        }
        ```
        - **结构类型哈希**：`hash = wyhash(kind, first_or_arity, child_type_ids_slice, field_name_ids_slice)`；
        - **名义类型哈希**（`Enumeration` / `TaggedUnion` / `NativeReference`）：`hash = wyhash(nominal_owner_module_id, member_name_id, label_id)`；
        - **100% 确定性保证**：哈希桶仅加速“该类型是否已存在”的查找；新类型首次出现时仍按原顺序追加在 `kinds.len` 末尾分配单调递增的 `TypeId`，因此生成的 IR 与下游代码 **逐字节 100% 不变**，而复杂度从 $O(T^2 \cdot \bar{F})$ 一步降至均摊 **$O(1)$**！

3. **`genz` 自动消除只读 `[1]` 的 `.splice` 克隆 + 双指针 $O(F)$ 对象一致性校验**
    - **修改 `packages/genz/src/analysis/expressions/read/splice_removed.zx`**：增加模式识别——当 `list.splice(start, count, empty_literal)` 的返回值仅被读取元组第 `1` 槽（`TupleRead(..., 1)`）而第 `0` 槽未被任何下游节点引用时，完全跳过 `allocate` 与前缀/后缀 `@memcpy`，直接发射零拷贝子切片视图：
        ```zig
        // 零堆分配降级结果（带边界检查与 cap = 0 借用标记）
        ZxSlice(Elem){ .ptr = src.ptr + start_idx, .len = clamped_count, .cap = 0 }
        ```
    - **修改 `packages/compiler/src/zx/analysis/analyzer/expressions/objects/{conform,finish}.zx`**：将对象字面量的 $F$ 个字段构建临时小索引对 `(name_id: u32, expr_idx: u32)`（$\le 32$ 字段在栈缓冲插入排序，$> 32$ 字段归并排序），随后与 `TypeTable` 中已排序的目标字段列表用**单趟双指针归并扫描**同时完成：重复字段报错、未知多余字段报错、必填缺失字段报错以及字段类型匹配检查——复杂度从 $O(F^2 \cdot L_{\text{str}})$ 降至 **$O(F \log F)$**。

---

### 3.2 类型系统一刀切封禁所有递归/互递归数据类型（含切片间接递归）

- **代码实证**：
    - [resolving/name.zx](../packages/compiler/src/zx/analysis/semantic/resolving/name.zx#L79-L92) 及 [L138-L223](../packages/compiler/src/zx/analysis/semantic/resolving/name.zx#L138-L223)、[validation/children.zx](../packages/compiler/src/zx/analysis/semantic/types/validation/children.zx#L40-L41)。
- **机制与危害**：`children.zx:40` 硬卡 `child < current.owner`，导致即使经过切片 `T[]` 间接隔离、物理大小完全有限的名义递归类型（如 `JsonValue`、AST、UI 组件树、目录树）也无法声明。

#### 最优最佳实践根治蓝图（对标 Zig `InternPool` 两阶段名义预留 + Rust `rustc` 值包含环判定）

1. **两阶段名义类型注册协议（Two-Phase Nominal Type Resolution）**
    - **目标文件**：`packages/compiler/src/zx/analysis/semantic/resolving/name.zx`、`packages/compiler/src/zx/analysis/semantic/types/validation/children.zx`、`packages/genz/src/zx/types.zig`。
    - **阶段 1（壳预留 Pre-Registration）**：遍历模块内所有顶层 `enum`（含带载荷 `TaggedUnion`）与具名 `type Name = { ... }` 声明，在 `TypeStorage` 中预先写入行头 `(kind, first = 0, second = 0, label = Name)` 获得确定的 `TypeId`，并写入模块名义类型符号表（仅拦截未过 `TypeId` 边界的纯别名死环 `type A = B; type B = A`）。
    - **阶段 2（体填充 Body Lowering）**：顺序解析各名义类型的字段与变体载荷类型；在 `validation/children.zx` 中将 `child < current.owner` 替换为 `child < table.count()`。由于 `TypeTable` 改用固定索引或预统计偏移写入 `field_types`/`field_names`，引用同模块靠后声明的兄弟名义类型天然合法。

2. **线性 Tarjan 强连通分量（SCC）无限大小值环检查（Infinite-Size Check）**
    - **新增文件**：`packages/compiler/src/zx/analysis/semantic/types/validation/value_cycles.zx`。
    - **有向图边分类**：
        - **值内联边（Value-Inline Edge，计入大小依赖）**：`Object -> FieldType`、`Tuple -> ElemType`、`Optional -> PayloadType`、`TaggedUnion -> VariantPayloadType`；
        - **间接截断边（Indirection Edge，不计入大小依赖）**：`List(ElemType)`（因为 `ZxSlice(Elem)` 恒为固定 24 字节 `{ ptr: [*]Elem, len: usize, cap: usize }`，在 Zig 中完全合法支持 `struct Node { children: ZxSlice(Node) }`！）。
    - **判定与代码生成规则**：
        - 仅沿 **值内联边** 运行一遍 $O(V + E)$ Tarjan SCC 算法：
            - 若某 `Object` / `Tuple` / `Optional` 落在非平凡内联环（或自环，如 `type Bad = { next: Bad }`）上：报告清晰的语义诊断 `RecursiveTypeHasInfiniteSize`（提示用户改为 `Bad[]` 或变体拆分）；
            - 若环路全部经过至少一条 `List(T)` 边（如 `export enum JsonValue { Null, Bool(bool), Number(f64), String(string), Array(JsonValue[]), Object(JsonField[]) }`，其中 `type JsonField = { key: string, value: JsonValue }`）：**值大小完全有限**，`genz` 直接发射平铺原生 Zig `union(enum)` 与 `struct`，零指针装箱、零额外堆分配！
            - **进阶可选扩展（单节点递归 ADT 自动装箱）**：若名义 `TaggedUnion` 的某个变体存在纯内联递归回边（如 `Binary({ left: Expr, right: Expr })`），可在语义允许模式下由 `genz` 仅将该 SCC 回边变体的载荷自动降级为 Arena 分配的只读指针 `*const BinaryPayload`，从而在保持用户语法 100% 无指针的同时原生支持完整函数式代数数据类型！

---

### 3.3 `<Store>` 与 `<Parallel>` 无条件毒化有限错误集（`error_effects.zig`）

- **代码实证**：
    - [error_effects.zig](../packages/core/src/error_effects.zig#L31) 及 [L147-L188](../packages/core/src/error_effects.zig#L147-L188)、[capture.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/capture.zx#L25-L45)。
- **机制与危害**：触及 `<Store>` 或 `<Parallel>` 即强制设置 `unknown = true`（`anyerror`）并沿调用图向上传染，导致所有上层调用者无法对其使用 `try` 捕获错误。

#### 最优最佳实践根治蓝图（对标 Zig 编译期精确有限错误集格推导）

- **目标文件**：`packages/core/src/error_effects.zig`、`packages/compiler/src/zx/analysis/analyzer/expressions/capture.zx`。
- **精确数据流转移方程（基于 `ErrorInternBitset` 格求并）**：
    1. 删除 `error_effects.zig:31` 中因 `function.stores.count() != 0` 直接令 `unknown = true` 的逻辑，以及 L170-L188 中 `.store_set`、`.parallel` 置 `unknown = true` 的分支；
    2. 为每类原语赋予精确的有限错误生成集（仅当调用了未声明具体错误集的裸未知外部 Zig 函数时才置 `unknown = true`）：
        $$ \begin{aligned}
        \mathcal{E}(\texttt{store\_get}(s)) &= \emptyset \\
        \mathcal{E}(\texttt{store\_set}(s, e)) &= \mathcal{E}(e) \cup (\text{hasDynamicSlices}(\text{type}(s)) \ ? \ \{\texttt{OutOfMemory}\} : \emptyset) \\
        \mathcal{E}(\texttt{parallel}(t_1, \dots, t_k)) &= \bigcup_{i=1}^{k} \mathcal{E}(t_i) \cup \{\texttt{ConcurrencyUnavailable}\} \cup (\text{hasReturnPayload} \ ? \ \{\texttt{OutOfMemory}\} : \emptyset)
        \end{aligned}$$
        $$
    3. 沿调用图 DAG 自底向上合并被调函数的 `ErrorBitset`（单函数内自递归做单调并集不动点），使 `try` 表达式在含 `<Store>` 与 `<Parallel>` 的全业务链路上 100% 静态可推导且生成精确的 Zig 具名 `error{...}` 联合类型。

---

### 3.4 语义缓存（`semantic_cache`）采用 ASCII JSON 序列化，且引入任意编译库即静默全局关闭

- **代码实证**：
    - [semantic_cache/codec.zig](../packages/compiler/src/zx/modules/semantic_cache/codec.zig#L20-L106)、[project.zig](../packages/compiler/src/zx/modules/project.zig#L482-L511)、[entry.zig](../packages/compiler/src/zx/modules/project/execution/entry.zig#L89-L123)。
- **机制与危害**：密集数值列序列化为十进制 ASCII JSON 膨胀 3–6 倍且反序列化逐元素分配；`compiled_libraries.len != 0` 时直接关闭整个工程语义缓存；函数体局部类型混入全局 `project.types` 导致提取呈 $O(M \cdot T_{\text{project}})$。

#### 最优最佳实践根治蓝图（对标 Zig `.zoir` / Rust `.rmeta` 8B 对齐零拷贝二进制列映射）

1. **定义 8 字节对齐零拷贝二进制容器格式 `ZXCM`（替代 `semantic_cache/codec.zig` JSON）**
    - **目标文件**：重写 `packages/compiler/src/zx/modules/semantic_cache/codec.zig`。
    - **精确二进制头与段表布局（固定 64B Header + 定长 Section Directory）**：
        ```zig
        pub const ZxcmHeader = extern struct {
            magic: [4]u8 = "ZXCM".*,
            ir_version: u32,               // 严格绑定 zx.ir.version（如 37）
            endian_and_arch: u32,          // 校验本机小端与指针位宽
            section_count: u32,
            payload_bytes: u64,
            interface_digest: [32]u8,      // 模块公开接口 Blake3 摘要（供 3.5 红绿早期截断直接读取头部 64B！）
            body_checksum: [8]u8,          // Wyhash64 快速完整性校验，防磁盘位翻转
        };
        pub const SectionEntry = extern struct {
            tag: u16,                      // 如 TypeKinds, TypeFirst, ExprOps, StringBlob, StringOffsets...
            elem_align: u16,               // 1, 2, 4, 8
            elem_count: u32,
            byte_offset: u64,              // 强制 8 字节对齐（std.mem.alignForward(usize, off, 8)）
            byte_len: u64,
        };
        ```
    - **零拷贝加载流程**：
        - 写入时：所有 `u32[]`/`u64[]`/`u8[]` 列直接 `writer.writeAll(std.mem.sliceAsBytes(col))`，中间补 `0..7` 个对齐零字节；字符串列写成一块连续 `string_blob: []u8` + `offsets: []u32`（长度 `N + 1`）；写入同目录临时文件后 `rename` 原子落盘；
        - 读取时：单次 `allocAligned(.@"8", file_size)` 读入整块字节并挂在缓存 Arena 上，校验 `ZxcmHeader` 与 `SectionEntry` 偏移合法性后，所有数值列直接通过 `std.mem.bytesAsSlice(u32, buf[off..][0..len])` **零拷贝原地切片映射**（0 次逐元素循环转换，反序列化速度提升 20–50 倍）！

2. **打通 `compiled_libraries` 语义缓存与模块局部类型表物理隔离**
    - **修改 `packages/compiler/src/zx/modules/project.zig:482-511`**：计算工程级缓存根密钥 `context_digest` 时，遍历 `options.compiled_libraries` 按名称排序混入每个编译库的 `(lib_alias, lib_public_signature_sha256)`，随后**删除 `and options.compiled_libraries.len == 0` 限制**，使挂载了 `std` 或业务预编译库的所有项目全面享受增量语义缓存！
    - **修改 `packages/compiler/src/zx/modules/project/execution/entry.zig:89-123`**：每个模块在语义分析期间独立维护自己的局部 `ModuleTypeBuilder`（预载 15 个原语标量类型 + 导入符号引用的外部公开类型），分析结束时该模块的局部类型表天然完备自包含，直接序列化进 `ZXCM`——彻底删除从数万行全局 `project.types` 反向扫描抽取的 $O(M \cdot T)$ 过程！

---

### 3.5 RX 合一求解器（Unification）无路径压缩、$O(2^D)$ Occurs Check 与增量历史对齐悬崖

- **代码实证**：
    - [borrowed_root.zx](../packages/compiler/src/rx/analysis/inference/forest/borrowed_root.zx#L10-L24)、[inference/types.zig](../packages/compiler/src/rx/analysis/inference/types.zig#L196-L212) 及 [L601-L620](../packages/compiler/src/rx/analysis/inference/types.zig#L601-L620)、[occurs/contains.zx](../packages/compiler/src/rx/analysis/inference/unification/occurs/contains.zx#L14-L66)、[constraints.zig](../packages/compiler/src/rx/analysis/project/constraints.zig#L711-L790)、[mixed/reuse.zig](../packages/compiler/src/rx/analysis/project/mixed/reuse.zig#L53-L108)。
- **机制与危害**：并查集无路径压缩/按秩合并（追根跨门面调用）；Occurs Check 无 `visited` 位图在 `$ctx` 链式累积对象上呈 $O(2^D)$ 指数爆炸；每执行 1 个动作就退出门面重绑 8 个视图且不重置 Arena；某模块内部新增 1 个私有局部类型即破坏全局 `Checkpoint` 行号对齐，导致下游所有模块增量缓存雪崩失效。

#### 最优最佳实践根治蓝图（对标 Rust `ena` 快照并查集 + 变量观察队列 Watchlist + Salsa 红绿早期截断）

1. **均摊 $O(\alpha(N))$ 原地路径折半并查集 + $O(V + E)$ 轮次戳环检测**
    - **目标文件**：`packages/compiler/src/rx/analysis/inference/types.zig`、`packages/compiler/src/rx/analysis/inference/unification/occurs/contains.zx`。
    - **节点紧凑布局与路径折半（Path Halving）**：
        ```zig
        pub const UfNode = struct {
            parent: u32,       // 根节点满足 parent == self_id
            rank: u8 = 0,      // 按秩合并树高上界 <= 32
            state: NodeKind,   // .unbound, .concrete, .structured_object, .structured_list, ...
            payload: u32 = 0,  // Concrete TypeId 或结构化表索引
            watch_head: u32 = NO_WATCH, // 侵入式单链表头，指向等待该变量绑定的延迟约束
        };

        pub inline fn findRoot(nodes: []UfNode, start: u32) u32 {
            var cur = start;
            while (nodes[cur].parent != cur) {
                const grand = nodes[nodes[cur].parent].parent;
                nodes[cur].parent = grand; // Tarjan 路径折半：单趟无递归，零栈开销！
                cur = grand;
            }
            return cur;
        }
        ```
    - **消除 Occurs Check $O(2^D)$ 爆炸**：在求解器工作区预分配 `seen_epoch: []u32` 与递增计数器 `visit_epoch: u32`。每次调用 `occursCheck(target_root, candidate_root)` 前将 `visit_epoch += 1`；遍历结构化子节点时先查 `if (seen_epoch[r] == visit_epoch) return false; seen_epoch[r] = visit_epoch;`——使任意复杂度的 `$ctx` 菱形状态流图单次检查严格封顶于 **$O(V_{\text{reachable}} + E_{\text{reachable}})$**！

2. **变量触发式观察表（Per-Variable Watchlist）替代全局轮询**
    - **目标文件**：`packages/compiler/src/rx/analysis/project/constraints.zig`、`step_propagate.rx`。
    - **事件驱动机制**：当延迟约束（如 `FieldAccess(base_var, "foo", out_var)`、`Pick`、`Omit`、`Merge`）发现 `findRoot(base_var)` 仍处于 `.unbound` 时，将其挂入 `nodes[root].watch_head` 链表并休眠（不再留在全局活动列表中空转轮询！）；一旦 `unify(u, v)` 将某个 `.unbound` 根绑定为具体/结构化类型，立即将其 `watch_head` 链表拼接进 `ready_worklist`（若合并两个 `.unbound` 根，则将从属根的 `watch_head` O(1) 拼接到新根上）。整个连通分量在单次循环内跑完所有连锁唤醒的约束，轮次间对临时工作区调用 `arena.rewindRetainingCapacity(mark)`。

3. **基于接口摘要的红绿早期截断增量复用（Early-Cutoff Red-Green Incremental）**
    - **目标文件**：重构 `packages/compiler/src/rx/analysis/project/mixed/reuse.zig`。
    - **根除全局行号对齐依赖**：
        - 每个模块独立产出自己的 `ZxcmHeader.interface_digest`（仅由导出函数签名、`Input`/`Output` 类型规范结构、触达的 `<Store>` 契约决定，**完全不包含函数体内部局部变量与匿名中间类型**）；
        - 增量重编时按 DAG 拓扑序推进：若模块 $M$ 自身源码未改，且其直接依赖模块的 `interface_digest` 均未变，直接判定 $M$ 为 **Green（全复用）**；即使某上游依赖 $D$ 修改了内部实现代码（Red），重编 $D$ 后若发现其新的 `interface_digest` 与上次相同，立即触发 **Early Cutoff**，下游所有依赖 $D$ 的模块无需重跑语义分析与 RX 合一！
        - 最终汇总生成全程序 `ir.Program` 时，对各缓存模块的局部 `TypeId` / `FunctionId` 通过一张紧凑映射表 `local_to_global_type: []u32` 做一次线性重定位（Rebasing），耗时仅百微秒级。

---

### 3.6 双轨 ZX / XML 解析器滞留、112 字节宽 AST 节点与 RX 属性 2–3 次重解析

- **代码实证**：
    - [zx/frontend/parser.zig](../packages/compiler/src/zx/frontend/parser.zig#L1-L1426) vs [parser/program.rx](../packages/compiler/src/zx/frontend/parser/program.rx)；[expressions/state/model.zx](../packages/compiler/src/zx/frontend/parser/expressions/state/model.zx#L88-L103)；[module_result.zig](../packages/compiler/src/zx/frontend/module_result.zig#L353-L542)；[dsl/src/xml/parser.zig](../packages/dsl/src/xml/parser.zig#L151-L205) vs `compiler/src/rx/syntax/`；[rx/schema.zig](../packages/compiler/src/rx/schema.zig#L71-L121)。
- **机制与危害**：同时维护手写与自举两套 ZX 解析器及两套 XML 解析器；`ExprNode` 重达 ~112B/节点，且额外跑反向 `Hint[]` 遍与链表反转遍；逐节点跨门面投影；RX 非 `<Call in>` 花括号属性被重复解析 2–3 次；`dsl` XML 解析无条件拷贝无转义属性切片。

#### 最优最佳实践根治蓝图（对标 Zig 16B 定长三数组 `Ast` + 单次属性解析缓存）

1. **对标 Zig `std.zig.Ast` 的 16 字节定长节点 + `extra_data: u32[]` 扁平 AST**
    - **目标文件**：`packages/compiler/src/zx/frontend/parser/**`、`packages/compiler/src/zx/frontend/module_result.zig`（补齐 `.d.zx` 入口后 `git rm packages/compiler/src/zx/frontend/parser.zig`）。
    - **精确 16 字节节点布局（单条 64B Cache Line 可装 4 个 AST 节点，体积缩减 85%！）**：
        ```ts
        // 单文件源码大小静态限制 <= 4 GiB，所有源码偏移与子节点索引统一用 u32
        export type CompactNode = {
            tag: u8 // ExprKind / StmtKind / TypeAstKind 统一编码
            sub_op: u8 // 二元/一元运算符或修饰符标志位
            flags: u16 // 短元信息（如是否加括号、是否简写属性、小参数个数 <= 65535）
            main_token: u32 // 主 Token 下标（起止行列跨度按需从 Token 表 O(1) 推导，不在热节点存 32B Span！）
            lhs: u32 // 左子节点 ID 或 extra_data 起始下标
            rhs: u32 // 右子节点 ID 或 extra_data 结束下标 / 字面量驻留 StringId
        }
        ```
    - **消除 `Hint[]` 反向遍与 `SyntaxOrder` 反转遍**：
        - 解析器在遇到 `<`、`[`、`(` 时直接通过 `tokens[cursor + 1]` / 轻量括号配对索引做确定性前瞻，物理删除词法后的整文件反向 `Hint[]` 分配与扫描；
        - 解析变长参数列表（如函数实参、数组元素、对象字段、`condition` 项）时，将临时子节点 ID 压入解析器复用的 `scratch_children: u32[]` 栈，归约完成时一次性切片追加进 `extra_data` 记录 `(start, len)`，天然保持源码正序，彻底删除 `previous` 链表与事后反转遍！

2. **统一 XML 解析器零拷贝借用 + RX 全属性单次解析表与整树批量 Schema 校验**
    - **目标文件**：`packages/dsl/src/xml/parser.zig`、`packages/compiler/src/rx/schema.zig`、`packages/compiler/src/rx/analysis/project/prepare.zig`。
    - **零拷贝属性切片**：XML 扫描器扫描属性值或文本段 `[start..end]` 时维护布尔位 `needs_unescape = has_amp or has_cr`；当 `!needs_unescape`（占 RX 源码 99.9% 以上！）时，直接返回原源码子切片 `source[start..end]`，**0 字节堆分配**；
    - **RX 花括号属性单次解析复用**：在 `prepare.zig` 首次扫描 RX 元素树时，按全局属性 ID 建立紧凑表 `ParsedRxAttrs`：
        - 对占 80% 的纯路径/组装表达式（如 `{$in.user}`、`{$ctx.items}`、`{[$store.app.state]}`），直接用微型专用识别器一步生成轻量路径描述符（免去跑完整 ZX 模块级词法语法流水线）；
        - 其余复杂 `{...}` 表达式仅解析 **1 次** 存入 `ParsedRxAttrs[attr_id]`，后续 Schema 校验、类型合一约束提取与 `flow_compile` IR 生成全部通过 `attr_id` 直接读取同一棵 `CompactNode` 子树；
    - **整树单次 Schema 校验**：将 `rx/schema.zig` 从“每元素跨门面往返 5–7 次”改为传入整棵扁平 XML 元素/属性列一次性跑完全部标签父子合法性、必填属性与 `<Switch>/<Case>` 分支值哈希去重（$O(C)$ 替代 $O(C^2)$）。

---

## 第四章：`genz` 代码生成、中端 IR、AST/Printer 与分片编译架构

### 4.1 “50+ 字段巨型 Optional 门面结构体”与“重解析 Zig 文本切分 `24,192` 个微类型文件”

- **代码实证**：
    - [zx/modules/facade/facade.rx](../packages/compiler/src/zx/modules/facade/facade.rx#L1-L150)、[core/src/facade.zig](../packages/core/src/facade.zig#L25-L57)、[growth.zig](../packages/genz/src/zx/growth.zig#L82-L96)、[output.zig](../packages/compiler/src/backends/zig/output.zig#L60-L123)、[type_shards/source/parse.zx](../packages/compiler/src/backends/zig/output/type_shards/source/parse.zx#L17-L127)、[modules.zig](../packages/compiler/src/backends/zig/modules.zig#L668-L723)。
- **机制与危害**：子系统门面拼装 50+ 个可空字段的巨型 `Request`/`Response` 拖慢微查询；`output.zig` 先生成 3.6 MB 单体 `types.zig` 字符串，再用词法器重扫文本切出 `24,192` 个 150B 微文件（占 ~100 MB 4KB 磁盘块并撑爆 Zig 文件表），同时顶层 `types.zig` 仍全量重导出所有 24,192 个分片导致增量编译一改全碎；`completeRegularCalls` 同样通过扫描生成文本修补缺失函数。

#### 最优最佳实践根治蓝图（对标 Zig 原生多符号导出模块 + 64 桶内容寻址类型分片）

1. **原生多导出函数模块生成（Multi-Symbol Barrel Codegen，终结 `facade.rx` 上帝结构体）**
    - **目标文件**：`packages/compiler/src/backends/zig/library.zig`（`planPublication` / `publishEntries`）、`packages/genz/src/zx/modules.zig`、各子系统的 `facade.rx` 与 `core/src/facade.zig`。
    - **精确机制**：
        - 当 `entries.zig` 中的构建入口指向一个聚合导出模块 `index.zx`（例如 `export { scalarType } from "./scalar"; export { expressionGrowth } from "./growth";`）时，`library.zig` 直接在同一个生成的入口 `.zig` 文件中并列发射每个导出成员对应的独立强类型公开函数：
            ```zig
            pub fn scalarType(kind: u8) ScalarLayout { ... }
            pub fn expressionGrowth(allocator: std.mem.Allocator, in: GrowthInput) !GrowthOutput { ... }
            ```
        - **彻底物理删除**：所有人工手写的分发器 `facade.rx`、`Operation` 标签枚举、50+ 可空字段的 `Request`/`Response` 联合打包以及 `core/src/facade.zig` 拆包辅助器。高频 2 行纯函数调用直接被 Zig/LLVM 跨模块内联为几条寄存器指令！

2. **结构布局规范去重 + 固定 64 桶 AST 直出分片 + 彻底废除全局 `types.zig` 总表**
    - **目标文件**：`packages/genz/src/zx/types.zig`、`packages/compiler/src/backends/zig/{output,modules}.zig`，物理删除 `packages/compiler/src/backends/zig/output/type_shards/source/`。
    - **四步根治流水线**：
        1. **Canonical Layout 去重**：在 `genz` 类型命名与发射阶段，对非名义结构类型按其物理字段 `(field_name_id, canonical_child_layout_id)` 计算 64-bit 布局指纹 `layout_hash`——全程序数百个同构的 `[State, void]`、`{ start: u64, end: u64 }` 只生成 **唯一 1 个** `zx_struct_<hash>` 定义（将类型声明总数先砍掉 60–75%！）；
        2. **AST 层直接按高 6 位分入 64 个固定桶（0 次文本重解析）**：取 `bucket_id: u6 = @truncate(layout_hash >> 58)`，直接在 `genz` AST 层构建 64 个 `Generated` 模块 `types/abi_00.zig` .. `types/abi_3f.zig`（若某类型引用另一桶的类型，仅需无环或按桶引用导入对应 `abi_YY.zig`，在 Zig 中顶层 `pub const` 声明是惰性求值的，甚至天然容忍跨桶类型互引！）；每个桶独立按桶内类型哈希集合命中 `GenerationCache`；
        3. **按需精确导入并物理删除顶层 `types.zig`**：`genz` 在发射每个业务函数模块 `zxc_module_<hash>.zig` 时，已知该函数签名与函数体触达的 `TypeId` 集合，仅为其发射实际用到的那几个桶导入（通常 1–4 行 `const abi_0a = @import("types/abi_0a.zig");`），**彻底停止生成 48,380 行的 `types.zig` 全量重导出总表**！
        4. **用 IR 静态可达图替代 `completeRegularCalls` 字符串扫描**：在 `modules.zig:668-723` 中直接遍历 `references.Graph` 的 IR 函数调用边补齐传递闭包，彻底删除在生成的 Zig 源码字符串里搜索 `"zxc_module_"` 子串的脆弱逻辑。
    - **量化收益**：生成文件数从 `24,192` 恒定收敛至 **`64`**（减少 99.7% 文件系统 `open`/`stat` 系统调用），单处业务类型修改最多重编 1/64 类型桶与直接引用它的模块！

---

### 4.2 缺省中端 Place/CFG 优化层：`loop.next` 二次方整包拷贝与单函数 229 KB 膨胀

- **生成物实证**：`zxc_module_a293809151d06485.zig`（4,050 行 / 229 KB，嵌套至 `block_621`）。
- **机制与危害**：`loop.next` 内分 $K$ 步更新 $M$ 字段状态会生成 $K+1$ 次全量 $M$ 字段结构体字面量搬运（$O(K \cdot M)$）；单次调用的小辅助文件无法跨模块在 IR 级消除包装元组；充斥单 `break` 空块。

#### 最优最佳实践根治蓝图（对标 Rust MIR / Zig ZIR→AIR 三趟线性中端优化管线）

在 `packages/genz/src/zx/prepare.zig`（`zx.ir.Program` 进入 `Builder` 降级之前）串联三趟严格 $O(N)$ 的轻量 IR 优化 Pass：

1. **Pass 1：全程序 DAG 单点/微型函数内联 + 聚合标量替换（Whole-DAG Inlining & SROA）**
    - **内联准入条件**：统计全程序每个 `FunctionId` 的静态被调次数 `call_sites[fn_id]`。由于跨文件无环，按拓扑序自底向上扫描：凡满足 **`(call_sites[fn_id] == 1 and !is_public_root)`**（即纯粹因 `.zx <= 240` 行规范拆出去的私有步骤文件！）或 **`(expr_count <= 24 and !is_self_recursive)`** 的函数，直接将其 `ControlBlock` 与 `ExpressionTable` 重映射符号 ID 后内联嵌入调用点；
    - **紧随 SROA（Scalar Replacement of Aggregates）**：扫描函数内所有局部绑定 `const s = StructConstruct(f0: e0, ..., fk: ek)` 与 `const t = TupleConstruct(a, b)`：若 `s` 或 `t` 的所有使用点均为静态 `FieldRead(s, i)` / `TupleRead(t, i)`（未整体逃逸为参数或返回值），直接将每个读取点重连至对应的 `ei` 符号并删除该临时结构体/元组构造节点——彻底消灭子函数拆分带来的参数打包对象与 `[next_state, res]` 元组拆装箱开销！

2. **Pass 2：独占循环状态的 Place 原地字段写回（Loop State In-Place Mutation）**
    - **目标文件**：`packages/genz/src/analysis/iteration/`（`loop` 降级器）。
    - **重写机制**：分析 `Iteration(init_expr, step_block)` 中状态符号 `state_sym` 的数据流链：
        - 识别从入口 `state_sym` 出发直至 `loop.next(final_state)` / `loop.done(result)` 的线性结构体覆盖链：`s1 = { ...state_sym, a: e1 }` → `s2 = { ...s1, b: e2 }` → `loop.next(s2)`；
        - 只要沿链每个前驱状态快照（如 `state_sym` 在 `s1` 之后、`s1` 在 `s2` 之后）不再被后续表达式读取，就不再生成局部不可变副本 `const s1 = ...; const s2 = ...; state = s2;`，而是直接在循环顶层可变槽 `var state = init;` 上按序发射原地字段赋值（先将 `e1` 求值到临时常量以防 `e1` 自身读取 `state.a`）：
            ```zig
            // 旧生成代码：每轮拷贝 3 次 18 字段结构体（54 次字段搬运）
            // 新生成代码：精准只写变化的 2 个字段！
            const __next_a = <e1>;
            state.a = __next_a;
            const __next_b = <e2>;
            state.b = __next_b;
            continue;
            ```

3. **Pass 3：`genz.Builder` 块折叠与单次恒等绑定消除（Peephole Simplifier）**
    - 在 `packages/genz/src/node/builder.zig` 的 `block(label, statements, tail_expr)` 中：若 `statements.len == 0` 且内部无对该 `label` 的早退 `break`，直接返回 `tail_expr`（消除 80%+ 的无意义 `block_N: { break :block_N x; }` 嵌套）；
    - 对形如 `const operand_k = other_ident;`（右侧已是不可变局部标识符）的声明，直接在符号环境表中将 `operand_k` 映射为 `other_ident`，省去冗余局部声明。

---

### 4.3 越界检查走普通错误返回通道（`ErrorSet!T`）+ 双重检查，封死 LLVM 自动向量化 + 手写 SIMD 局促

- **代码实证**：
    - 生成物 `zxc_module_a293809151d06485.zig`（L5-L17）；[simd/transform.zx](../packages/genz/src/analysis/simd/transform.zx#L26-L55)、[simd/expression/classify.zx](../packages/genz/src/analysis/simd/expression/classify.zx#L63-L109)、[collect/buffer.zx](../packages/genz/src/analysis/transform/collect/buffer.zx#L14-L60)、[splice/allocate.zx](../packages/genz/src/analysis/collections/splice/allocate.zx#L25-L33)。
- **机制与危害**：`arr[i]` 先显式判 `i >= arr.len` 返回 `error.IndexOutOfBounds`、紧接着切片下标再触发 Zig Debug 二次检查；循环体内带值返回侧出口导致 LLVM `LoopVectorize` 全面罢工，且污染 95% 纯函数返回类型为 16B `ErrorSet!T`；手写 SIMD 仅支持浮点常量 `.map`；`.filter`/`.map`/`.splice` 未贯通独占原地复用。

#### 最优最佳实践根治蓝图（对标 Go SSA `prove` 支配区间越界消除 + Perceus 集合原地算子）

1. **轻量支配区间与归纳变量越界消除（Dominator Range / Induction BCE）**
    - **目标文件**：新增 `packages/genz/src/analysis/bounds/prove.zx`，接入下标读取/写入与错误集重算。
    - **静态证明规则（单趟支配树符号不等式表 `FactTable`）**：
        - 进入条件真分支 `if (idx < arr.length)`（或 `idx + k <= arr.length`）时，在真分支作用域登记事实 `Fact: idx < len(arr) - k`（因索引为 `u64` 无符号，天然满足 $0 \le \text{idx}$）；
        - 进入 `loop` 体时，若继续条件包含 `s.i < s.arr.length`（且 `s.arr` 在该次下标访问前未被缩容修改），登记 `Fact: s.i < len(s.arr)`；
        - 在 `arr.map` / `arr.filter` / `arr.reduce` 展开循环内部，迭代游标 `idx` 天然携带已证 `idx < len(arr)`；
        - 定长数组构造字面量 `const a = [x, y, z]` 登记精确常量长度 `len(a) == 3`。
    - **差异化代码发射与签名纯净度恢复**：
        - **已证安全访问（Proven In-Bounds）**：**不生成 `if` 分支，不抛出 `error.IndexOutOfBounds`**，直接发射局部免检指针读取：`blk: { @setRuntimeSafety(false); break :blk arr.ptr[@intCast(idx)]; }`（仅包裹这一条指针解引用，绝不关闭后续算术的溢出安全检查！）；
        - **动态未证访问（Unproven Access）**：发射**唯一一次**带冷分支提示的检查 + 免二次检查读取：
            ```zig
            if (idx >= arr.len) {
                @branchHint(.cold);
                return error.IndexOutOfBounds;
            }
            const elem = blk: { @setRuntimeSafety(false); break :blk arr.ptr[@intCast(idx)]; };
            ```
        - **剥离虚假错误联合返回**：当函数内所有 `IndexRead` / `NarrowCast` 均被 `prove.zx` 静态证明安全且无其他错误源时，`genz` 将内部实现函数的 Zig 返回类型从 `ErrorSet!Output` 降级为裸 `Output`——既让小返回值重回单寄存器，又彻底清空循环内侧出口，**一次性解锁 LLVM 原生 `LoopVectorize` 与 `SLPVectorizer` 自动向量化**！

2. **扩展 `zx/simd` 与集合 `.filter` / `.map` / `.splice` 的 Perceus 原地复用**
    - **`packages/genz/src/analysis/simd/`**：
        - 放开元素类型至 `i8/u8/i16/u16/i32/u32/i64/u64/f32/f64`（整数加减乘采用带溢出语义匹配的向量指令或位运算 `& | ^ << >>`）；
        - 在 `classify.zx:65-79` 中放行循环外词法不可变标量符号 `outer_const`，降级为 `@as(@Vector(W, T), @splat(outer_const))`；
        - 新增对纯归约 `arr.reduce(0, (acc, x) => acc + x)`（浮点或无溢出位或/最值）的向量累加器 + 尾部 `@Reduce(.Add/.Max/.Min, vec_acc)` 降级。
    - **集合算子原地化（`packages/genz/src/analysis/{transform,collections}/`）**：
        - **独占 `.filter(pred)` 原地紧缩（0 字节分配！）**：当源切片满足 `src.cap > 0`（唯一性证明独占）时，生成单趟读写双指针循环：
            ```zig
            var write_idx: usize = 0;
            for (0..src.len) |read_idx| {
                const item = src.ptr[read_idx];
                if (try predicate(item)) {
                    if (write_idx != read_idx) src.ptr[write_idx] = item;
                    write_idx += 1;
                }
            }
            return .{ .ptr = src.ptr, .len = write_idx, .cap = src.cap }; // 保留原 cap，后续 push 仍零分配！
            ```
        - **非独占 `.filter` 省去二次拷贝**：预分配初始缓冲（例如 `@min(src.len, 64)` 指数扩容）并在结束时直接返回 `{ .ptr = buf.ptr, .len = write_idx, .cap = buf.cap }`，删除 `toOwnedSlice` 尾部的整块收缩重拷！
        - **独占同尺寸 `.map(fn)`**：当 `@sizeOf(InElem) == @sizeOf(OutElem)` 且 `@alignOf(InElem) == @alignOf(OutElem)` 且 `src.cap > 0` 时，直接在原缓冲区逐槽覆写 `out_ptr[i] = mapped`（0 分配）；
        - **独占 `.splice(start, del_count, ins)`**：当 `src.cap > 0` 且 `src.len - del_count + ins.len <= src.cap` 时，直接调用 `std.mem.copyForwards`（缩小）或 `std.mem.copyBackwards`（扩大）原地平移尾部元素并拷入 `ins`，仅在仅需返回被删片段 `[1]` 时按需为其小片段分配（若 `[1]` 未使用则 **0 分配**！）。

---

### 4.4 `genz` AST `Storage.append` 逐节点建 Arena 跨门面、`ExpressionMap` 稠密 ID 套哈希表与 `Printer` 漏转义 Bug

- **代码实证**：
    - [node/storage.zig](../packages/genz/src/node/storage.zig#L24-L97)、[zx/expression_map.zig](../packages/genz/src/zx/expression_map.zig#L20-L225)、[zx/modules.zig](../packages/genz/src/zx/modules.zig#L129-L141)、[printer/chunks.zx](../packages/genz/src/printer/chunks.zx#L28-L161)、[printer/text/identifier/keyword.zx](../packages/genz/src/printer/text/identifier/keyword.zx#L29) 及 [L76-L151](../packages/genz/src/printer/text/identifier/keyword.zx#L76-L151)。
- **机制与危害**：`Storage.append` 每追加 1 个表达式都建 `ArenaAllocator` 调门面；`ExpressionMap` 对 `0..N` 稠密 `ExprId` 套开放寻址哈希表与 9 路门面；`Printer` 构造巨型 `u8[][]` 跑三趟，且 `keyword.zx` 漏转义 `anytype`/`unreachable`/`true`/`false`/`null`/`undefined` 及全部原语类型名（用户定义同名字段如 `{ type: string, null: bool, u32: u64 }` 会直接生成语法非法的 Zig 代码！）。

#### 最优最佳实践根治蓝图（对标 Zig `Ast.render` 单缓冲流式打印与 $O(1)$ 稠密世代数组）

1. **`Storage.append` 5 指令直连追加 + 扁平操作数池**
    - **目标文件**：`packages/genz/src/node/storage.zig`、`packages/genz/src/zx/modules.zig:130`（将 `ArenaAllocator.init(page_allocator)` 改为复用 `backing`）。
    - **精确改法**：`Storage.append(allocator, expr)` 直接执行：
        ```zig
        const id: ExpressionId = @enumFromInt(@as(u32, @intCast(self.expressions.items.len)));
        try self.expressions.append(allocator, expr);
        return id;
        ```
        同时在 `Storage` 中增设共享连续数组 `expression_spans: std.ArrayList(ExpressionId)`，`Builder` 构造 `call`/`builtin`/`tuple`/`array` 时直接 `appendSlice` 到 `expression_spans` 并存 `{ start: u32, len: u32 }`，消除成千上万次 2–4 元素微切片分配。

2. **定长世代数组 `DenseExprMap` 替代 `ExpressionMap` 哈希门面**
    - **目标文件**：重写 `packages/genz/src/zx/expression_map.zig`。
    - **精确实现（0 哈希、0 门面、$O(1)$ `clear`）**：
        ```zig
        pub const DenseExprMap = struct {
            const Slot = struct { gen: u32 = 0, val: node.ExpressionId = undefined };
            slots: []Slot = &.{},
            current_gen: u32 = 1,

            pub fn ensureCapacityForFunction(self: *DenseExprMap, allocator: std.mem.Allocator, ir_expr_count: usize) !void {
                if (ir_expr_count > self.slots.len) {
                    // 在持久工作区扩容并零初始化 gen = 0
                    const next = try allocator.alloc(Slot, @max(ir_expr_count, self.slots.len * 2));
                    @memset(next, .{});
                    self.slots = next;
                    self.current_gen = 1;
                } else {
                    self.clear();
                }
            }
            pub inline fn clear(self: *DenseExprMap) void {
                if (self.current_gen == std.math.maxInt(u32)) {
                    @memset(self.slots, .{});
                    self.current_gen = 1;
                } else {
                    self.current_gen += 1; // 1 条加法指令清空整张表！
                }
            }
            pub inline fn get(self: *const DenseExprMap, key: zx.ir.ExprId) ?node.ExpressionId {
                const slot = self.slots[@intFromEnum(key)];
                return if (slot.gen == self.current_gen) slot.val else null;
            }
            pub inline fn put(self: *DenseExprMap, key: zx.ir.ExprId, val: node.ExpressionId) void {
                self.slots[@intFromEnum(key)] = .{ .gen = self.current_gen, .val = val };
            }
        };
        ```

3. **单缓冲流式 `Printer` 与完备 Zig 关键字/原语类型转义器**
    - **目标文件**：`packages/genz/src/printer/**`（重点 `chunks.zx`、`keyword.zx`、`generated.zig`）。
    - **流式单缓冲写入**：用单个预估容量（`declarations.len * 128`）的独占 `u8[]` 输出缓冲与单张复用的迭代栈 `Frame[]` 取代 `u8[][]` 切片列表（彻底消灭三趟遍历与百万级 16B 切片头）；字符串字面量打印前先用 SIMD/字长扫描检查是否全为 `0x20..0x7E` 且不含 `"` 与 `\`——若是（占 98% 标识符/消息串），直接写 `"` + 单次 `@memcpy` + `"`；整数字面量在 24B 栈数组格式化后直接拷入输出缓冲；在 `Generated.write` 中复用与 `Module.write` 一致的 256 声明分批刷新释放临时内存。
    - **完备 `keyword.zx` 规则（对齐 `std.zig.Token.keywords` + `std.zig.isPrimitive`）**：
        - 凡满足以下任一条件的标识符，必须输出 `@"..."` 转义语法：
            1. 空串、首字符非 `[A-Za-z_]`，或含非 `[A-Za-z0-9_]` 字符；
            2. 命中全部 **51 个 Zig 词法保留字**（在现有列表上补齐缺失的 `anytype`、`unreachable`、`addrspace`、`allowzero`、`callconv`、`linksection`、`noalias`、`noinline`、`nosuspend`、`opaque`、`resume`、`suspend`、`threadlocal` 等，按长度 `2..12` `match name.length` 分桶做零分配 `bytes.equals` 判定）；
            3. 命中 Zig **内置原语字面量与类型名**：`true`、`false`、`null`、`undefined`、`type`、`void`、`bool`、`noreturn`、`anyerror`、`anyopaque`、`anyframe`、`comptime_int`、`comptime_float`、`isize`、`usize`、`f16`、`f32`、`f64`、`f80`、`f128`、`c_char`、`c_short`、`c_ushort`、`c_int`、`c_uint`、`c_long`、`c_ulong`、`c_longlong`、`c_ulonglong`、`c_longdouble`；
            4. 任意形如 `(name[0] == 'i' || name[0] == 'u')` 且 `name[1..]` 为非空十进制数字（无前导零，如 `i0`, `u1`..`u65535`，这正是 `std.zig.isPrimitive` 的任意位宽整数判定规则！），以及保留单下划线 `"_"`。

---

## 第五章：多目标运行时宿主生成（HTTP Gateway / JSON / CLI / WASM / N-API）

### 5.1 HTTP Gateway 生成服务端：1 连接 Slowloris 全服死锁、瞬态错误崩溃、零 Keep-Alive 与内存放大

- **代码实证**：
    - [gateway/host/accept.zx](../packages/genz/src/analysis/gateway/host/accept.zx#L22-L86)、[receive.zx](../packages/genz/src/analysis/gateway/host/receive.zx#L8-L24)、[failure.zx](../packages/genz/src/analysis/gateway/host/failure.zx#L28-L69)、[http/respond.zx](../packages/genz/src/analysis/gateway/http/respond.zx#L35-L40)、[http/read_content.zx](../packages/genz/src/analysis/gateway/http/read_content.zx#L39-L47)、[response/encoded.zx](../packages/genz/src/analysis/gateway/invoke/response/encoded.zx#L62-L176)。
- **机制与危害**：单线程同步 `accept -> handle` 循环且无任何套接字超时（1 个发送半截 Header 的 TCP 连接即可永久冻死整台服务器）；`accept` 瞬态错误或单请求 OOM 直接退出服务进程；写死 `keep_alive = false`；按客户端声明的 `Content-Length` 一次性分配巨块内存；响应经 `gpa` 双缓冲且路由 $O(R)$ 线扫丢弃 URL 查询串。

#### 最优最佳实践根治蓝图（对标 Go `net/http` + Rust `hyper` 生产级高并发连接状态机）

1. **有界并发连接调度器 + 瞬态错误自愈 + 四段式硬超时（`gateway/host/`）**
    - **目标文件**：`packages/genz/src/analysis/gateway/host/{accept,receive,failure}.zx`、`packages/genz/src/analysis/gateway/http/{respond,read_content}.zx`。
    - **生成的主循环与连接工作协程/线程架构（经 `genz.Builder` 结构化发射）**：
        ```zig
        // 1) 主监听循环：绝不因单客户端异常退出进程
        var conn_permits = Semaphore.init(config.max_connections); // 默认 4096，防止突发流量打爆内存
        while (!shutdown_flag.load(.acquire)) {
            conn_permits.acquire(io);
            const stream = server.accept(io) catch |err| {
                conn_permits.release();
                switch (err) {
                    // 客户端握手半途重置：直接忽略进入下一次 accept
                    error.ConnectionAborted, error.ConnectionResetByPeer, error.NetworkSubsystemFailed => continue,
                    // 进程/系统 FD 耗尽：短暂退避 10ms 等待活跃连接排空，绝不崩溃！
                    error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.SystemResources => {
                        io.sleep(.fromMilliseconds(10));
                        continue;
                    },
                    else => return err,
                }
            };
            // 派发至 std.Io 工作池并发执行，主线程立即返回继续 accept
            io.spawn(serveConnection, .{ stream, &conn_permits }) catch {
                stream.close(io);
                conn_permits.release();
            };
        }
        ```
    - **单连接 Keep-Alive 复用循环与四段式超时 + 单请求 OOM 隔离**：
        ```zig
        fn serveConnection(stream: net.Stream, permits: *Semaphore) void {
            defer {
                stream.close(io);
                permits.release();
            }
            // 获取工作线程复用的 8 KiB head_buf 与带单请求配额上限的 QuotaArena（如上限 32 MiB）
            var head_buf: [8192]u8 = undefined;
            var quota_backing = LimitedAllocator.init(std.heap.smp_allocator, config.max_request_memory);
            var req_arena = zx.Arena.init(quota_backing.allocator());
            defer req_arena.deinit();

            // 进入 1.3 节无锁 Store 纪元保护
            var http_server = std.http.Server.init(stream, &head_buf);
            var requests_served: u32 = 0;

            while (requests_served < config.max_requests_per_conn) : (requests_served += 1) {
                defer req_arena.reset(256 << 10); // 每处理完 1 个请求立即 O(1) 归零 Arena！

                // 超时 1：首请求用 header_read_timeout (10s，防 Slowloris)，后续复用请求用 keep_alive_idle_timeout (60s)
                stream.setReadDeadline(io, if (requests_served == 0) 10_000 else 60_000);
                var req = http_server.receiveHead() catch break; // 空闲超时或对端正常关闭直接退出循环

                // 超时 2：Body 读取截止时间 (30s)
                stream.setReadDeadline(io, 30_000);
                const keep_alive = req.head.keep_alive and (requests_served + 1 < config.max_requests_per_conn);

                const outcome = dispatchRoute(req_arena.allocator(), &req);
                // 超时 3：响应写出截止时间 (30s)
                stream.setWriteDeadline(io, 30_000);
                if (outcome) |resp| {
                    writeStreamingResponse(&req, resp, keep_alive) catch break;
                } else |err| switch (err) {
                    // 单请求内存超配额或 OOM：返回预编码静态 503 字节串并断开该连接，其余连接毫发无损！
                    error.OutOfMemory => {
                        _ = req.respond(STATIC_503_BODY, .{ .status = .service_unavailable, .keep_alive = false }) catch {};
                        break;
                    },
                    error.PayloadTooLarge => {
                        _ = req.respond(STATIC_413_BODY, .{ .status = .payload_too_large, .keep_alive = false }) catch {};
                        break;
                    },
                    else => break,
                }
                if (!keep_alive) break;
            }
        }
        ```

2. **渐进式有界 Body 读取、零缓冲直写与编译期静态 Radix Trie 路由生成**
    - **防御 `Content-Length` 内存放大攻击（`http/read_content.zx`）**：
        - 首先检查 `if (content_len > config.max_body_bytes) return error.PayloadTooLarge;`（拒绝超限声明）；
        - 若 `content_len <= 8192`，单次按声明分配读满；若 `content_len > 8192`（例如客户端声称 `10 MiB` 但实际只发 10 字节就卡住），初始仅分配 `8192` 字节，仅当真实从内核 socket 读满当前缓冲时才按 $1.5\times$ 渐进 `remap` 扩容至 `min(cap * 3 / 2, content_len)`！
    - **零 `gpa` 中转流式响应写出（`invoke/response/encoded.zx`）**：删除 `validHead` 二次扫描（`std.http.Server.receiveHead` 已完成 RFC 9112 校验），直接通过 `req.respondStreaming` 向栈上 4 KiB 缓冲包裹的 `StreamWriter` 边序列化 JSON 边刷入内核 TCP 发送队列，省掉整份响应字符串在 `gpa` 上的分配与拷贝。
    - **编译期静态压缩前缀树（Radix Trie）路由代码生成（`gateway/routing/`）**：
        - 先按 `req.head.target` 中的 `'?'` 切分出零拷贝 `raw_path` 与 `raw_query`（保留查询参数供处理器使用！）；
        - 编译期将所有 `<Route method="..." path="...">` 先按 HTTP `Method` 生成顶层 `switch (req.head.method)`，再对同一 Method 下的路径构建压缩前缀树（对固定前缀超过 4–8B 的段直接生成 `@as(u64, @bitCast(path[off..][0..8].*)) == COMPTIME_TAG` 字长整数一步比对；对 `:id` 动态参数直接切片捕获 `const param_id = seg;`），时间复杂度 **$O(\text{path\_len})$、0 堆分配**，完全不受路由总数 $R$ 增长影响！

---

### 5.2 JSON 编解码、CLI `ARG_MAX` 瓶颈与 WASM 线性内存翻倍

- **代码实证**：
    - [parse_input.zx](../packages/genz/src/analysis/gateway/invoke/input/parse_input.zx#L14-L27)、[json_output/check.zx](../packages/genz/src/analysis/host/json_output/check.zx#L18-L144)、[cli/input/json.zx](../packages/genz/src/analysis/host/cli/input/json.zx#L46-L101)、[wasm/input_parse.zx](../packages/genz/src/analysis/host/wasm/input_parse.zx#L44-L88)、[wasm/allocation_begin.zx](../packages/genz/src/analysis/host/wasm/allocation_begin.zx#L69-L109)。
- **机制与危害**：默认拒绝未知 JSON 字段；WASM 使用 `.alloc_always` 迫使不可收缩的 32 位线性内存翻倍，且依赖 `BrkAllocator.big_frees` 私有字段反射；输出先跑整树有限性遍历再跑第二遍序列化；CLI 只读 `args[1]` 受制于系统 `ARG_MAX`（macOS 1 MiB / Linux 128 KiB）。

#### 最优最佳实践根治蓝图（对标 Rust `serde_derive` 编译期按 `TypeId` 静态生成单趟零拷贝 Codec）

1. **在 `genz/src/analysis/host/json_codec/` 为入口类型静态生成单趟零拷贝读写器**
    - **输入解码器 `decodeJson_<TypeId>(arena: Allocator, scanner: *JsonScanner) !T`**：
        - **零拷贝字符串借用（Zero-Copy Unescaped Slice）**：由于 Gateway 的 `request_body`、CLI 的 `input_buf` 以及 WASM 宿主写入的 `input_ptr[0..input_len]` 在整个业务函数调用期内均保持不可变存活，当 `JsonScanner` 扫描 `"..."` 字符串字面量未遇到反斜杠 `\` 时，直接校验 UTF-8 后返回指向原输入缓冲区的借用切片 `{ .ptr = raw.ptr, .len = raw.len, .cap = 0 }`（仅当含 `\n`/`\uXXXX` 转义时才在 `arena` 分配反转义缓冲）——**WASM 与 Gateway 输入字符串分配骤降 ~99%，WASM 线性内存峰值立减一半**！
        - **前向兼容未知字段跳过**：对象解码循环中按字段名长度 + 首尾字节完美分派匹配已知字段（维护 `seen_mask: u64` 校验必填字段），遇到未识别的扩展字段名默认调用高速 `scanner.skipValue()`（可通过宿主配置切换 `strict_fields`），天然支持 API 平滑演进。
    - **单趟融合输出编码器 `encodeJson_<TypeId>(writer: anytype, value: T) !void`**：
        - 彻底物理删除 `packages/genz/src/analysis/host/json_output/check.zx` 独立预扫描遍；
        - 在生成结构体写出代码时，将静态标点与键名合并为**单条编译期常量写出**（如第 1 个字段写 `"{\"id\":"`，第 2 个字段写 `",\"name\":"`）；
        - 遇到 `f32`/`f64` 字段时内联 `if (!std.math.isFinite(val)) return error.NonFiniteFloat;` 紧接着格式化数值；遇到 `Scalar.String` 用 16B SIMD 查找需转义的 `"` / `\` / `< 0x20` 控制字符批量直拷无转义区间；遇到 `List(u8)` 明确按数值数组 `[b0,b1,...]` 输出。

2. **CLI 管道流式输入与 WASM 规范页预算检查**
    - **修改 `packages/genz/src/analysis/host/cli/input/`**：当命令行参数为空（`args.len == 1`）或 `args[1]` 为 `"-"` 时，自动从 `stdin` 流式读取完整输入缓冲（支持 `cat huge.json | ./my_app` 任意大小载荷，彻底突破操作系统 `ARG_MAX` 限制）。
    - **修改 `packages/genz/src/analysis/host/wasm/allocation_begin.zx:69-109`**：删除对 `std.heap.BrkAllocator.big_frees` 的 `@typeInfo` 内部私有结构反射；改为直接用 WebAssembly 内置指令 `@wasmMemorySize(0) * 65536` 与可配置软上限（如 `max_wasm_bytes = 0x8000_0000`）校验 `length` 合理性，保证 Zig 标准库升级永不破坏 WASM 后端。

---

### 5.3 Node N-API 宿主：`tagged_union => unreachable` 崩溃、每次调用 `mmap`/`munmap` 与 FFI 往返风暴

- **代码实证**：
    - [napi/src/declarations.zig](../packages/napi/src/declarations.zig#L51-L63)、[storage_value.zx](../packages/genz/src/analysis/host/node/runner/storage_value.zx#L28-L53)、[enqueue/allocate.zx](../packages/genz/src/analysis/host/node/enqueue/allocate.zx#L39-L103)、[napi/src/read.zig](../packages/napi/src/read.zig#L17-L83)、[write_property.zx](../packages/genz/src/analysis/host/node/napi/codec/write_property.zx#L143-L160)。
- **机制与危害**：`tagged_union` 触发编译器 `unreachable` 崩溃；每次调用 `page_allocator` 反复 `mmap`/`munmap`；同步调用盲拷 `Uint8Array`；$F$ 字段对象调 $F$ 次 `napi_define_properties` 使 V8 对象每次属性插入都发生 Hidden Class（Map）迁移甚至退化为慢速字典模式；`i32`/`u32` 绕道 `f64`；`read.zig:17` 泄漏枚举名切片。

#### 最优最佳实践根治蓝图（对标 Rust `napi-rs` 零拷贝内存桥与 V8 Hidden-Class 友好协议）

1. **补齐 `tagged_union` 完整映射并收口单一代码生成源**
    - **目标文件**：`packages/napi/src/declarations.zig`、`packages/genz/src/analysis/host/node/napi/codec/`（逐步退役运行时反射版 `packages/napi/src/{read,write}.zig`，统一走 `genz` 编译期特化生成的静态 N-API 编解码器；过渡期立即在 `read.zig:17` 补上 `defer allocator.free(name);`）。
    - **`tagged_union` TypeScript `.d.ts` 与 N-API 双向契约**：
        - `.d.ts` 生成标准可区分联合（Discriminated Union）：
            ```ts
            export type Shape =
                | { readonly tag: 'Point' }
                | { readonly tag: 'Circle'; readonly value: number }
                | { readonly tag: 'Rect'; readonly value: { readonly w: number; readonly h: number } }
            ```
        - **JS → ZX 读取**：调用 `napi_get_named_property(env, js_obj, "tag", &tag_val)` 读入 64B 栈缓冲匹配变体枚举；若该变体有载荷，再读 `"value"` 属性递归解码；
        - **ZX → JS 写出**：`switch (val)` 分支内用预缓存的变体名字符串 `napi_ref` 与 `value` 描述符单次创建 `{ tag, value }` 对象；对 `.task` 类型在编译期返回明确诊断 `error.TaskTypeNotExportableToNode`。

2. **Addon 实例级常驻 Arena + 异步单块控制头分配（消灭 `mmap`/`munmap`）**
    - **目标文件**：`packages/genz/src/analysis/host/node/{context,runner,enqueue}/`。
    - 在 `napi_set_instance_data` 绑定的模块级 `AddonContext` 中初始化：
        - `sync_arena: zx.Arena = .init(std.heap.c_allocator)`（Node 主线程单线程串行执行 JS 同步调用，天然无竞争；每次同步 `execute()` 返回前调 `ctx.sync_arena.reset(128 << 10)`，**稳态系统调用次数 = 0**！）；
        - 预创建的静态属性名与标签名持久化 `napi_ref` 表（避免每次返回对象都重新把 UTF-8 C 字符串驻留成 V8 internalized string）；
        - 预创建的异步资源名 `async_resource_name: napi_ref`（避免每次异步调用重建 `"zxc"` 字符串）。
    - 异步任务 `AsyncJob` 改用 `std.heap.c_allocator`（libuv 原生分配器，带线程局部 magazine 池），并把 `AsyncJob` 结构体本身作为首块嵌入 `job_arena: zx.Arena` 初始化中，完成回调末尾一次释放。

3. **同步/异步全链路 `Uint8Array` 零拷贝借用 + 批量对象属性创建 + 原生 `napi_deferred`**
    - **零拷贝字节输入**：
        - **同步函数**：`napi_get_typedarray_info` 取得 `data_ptr` 与 `byte_len` 后，直接构造借用切片 `ZxSlice(u8){ .ptr = @ptrCast(data_ptr), .len = byte_len, .cap = 0 }` 传入 ZX（同步 C 回调栈帧期间 V8 绝不移动 Backing Store，**1 GB Buffer 传入耗时从数百毫秒降至 5 纳秒**！）；
        - **异步函数**：`napi_get_typedarray_info` 额外取出底层 `arraybuffer: napi_value`，调用 `napi_create_reference(env, arraybuffer, 1, &job.input_pin_ref)` 将该 `ArrayBuffer` 在 libuv 后台线程执行期间钉住保活，在主线程 `complete` 回调中调用 `napi_delete_reference` 释放引用——同样实现 **0 字节内存拷贝**！
    - **单次 N-API 调用构造完整结构对象**：对 $F$ 字段结构体，在栈上声明 `var descs: [F]napi_property_descriptor = ...;`（填入已预缓存的 `name: napi_value` 与计算好的 `value: napi_value`，`attributes = napi_enumerable`），调用 **1 次** `napi_define_properties(env, obj, F, &descs)`（若目标 Node $\ge 18.18$ / N-API v9，直接调用 `napi_create_object_with_properties(env, null, F, &names, &values, &obj)`，让 V8 直接以最终 Shape 分配快属性对象！）。
    - **整数直通与原生 Promise**：对 `i8/i16/i32` 使用 `napi_get_value_int32` / `napi_create_int32`（对 `i8/i16` 补精确区间校验），对 `u8/u16/u32` 使用 `napi_get_value_uint32` / `napi_create_uint32`；短字符串读取先向栈上 `buf: [256]u8` 调 1 次 `napi_get_value_string_utf8`，仅当 `written == 255` 可能截断时才回退为查长度堆分配；异步入口直接使用 `napi_create_promise(env, &job.deferred, &promise)` 并在 `complete` 中调用 `napi_resolve_deferred` / `napi_reject_deferred`，彻底删除外层 JS `new Promise` 闭包包装！

---

## 第六章：形式化验证（SMT/Z3）可靠性漏洞与硬件（Hardware / Verilog）后端断层

### 6.1 形式化验证的两处可靠性漏洞（Soundness Bugs）与单次 3–4 进程 Z3 风暴

- **代码实证**：
    - [verification/scalar/divide.zx](../packages/compiler/src/verification/scalar/divide.zx#L20-L31)、[walk_body.rx](../packages/compiler/src/verification/execution/program/walk_body.rx#L158-L170)、[solver/check.rx](../packages/compiler/src/verification/solver/check.rx#L16-L89)、[counterexample.rx](../packages/compiler/src/verification/solver/counterexample.rx#L14-L30)、[verification/root.zig](../packages/compiler/src/verification/root.zig#L90-L112) 及 [L587-L608](../packages/compiler/src/verification/root.zig#L587-L608)。
- **机制与危害**：
    1. **可靠性漏洞 #1**：`divide.zx:20` 写有 `if (!in.signed || !in.quotient) return safe`，跳过有符号取余 `INT_MIN % -1` 的溢出检查（Zig/LLVM 与硬件中 `INT_MIN % -1` 与 `INT_MIN / -1` 同样触发算术溢出陷阱/UB）。
    2. **可靠性漏洞 #2**：`walk_body.rx:158-169` 对非 `void` 函数在控制流落空（`walk.path != null`）时既不证明落空路径不可达，也不校验 `ensures`。
    3. **进程与 I/O 风暴**：校验 1 个函数连拉 3–4 个独立 `z3` 子进程（发现反例时 `counterexample.rx` 竟启动第 4 个 `z3` 从头重解 NP-hard 公式以执行 `(get-model)`！）、写 7–9 个原子临时文件、无超时保护，且 `root.zig:110` 无论是否需要都先把整份 `Program` 序列化为缩进 JSON 字符串。

#### 最优最佳实践根治蓝图（对标 Dafny / Viper 模块化契约验证 + 常驻增量管道求解器）

1. **立即闭合两处形式化可靠性漏洞**
    - **`packages/compiler/src/verification/scalar/divide.zx:20`**：删除 `|| !in.quotient`，改为：
        ```ts
        if (!in.signed) return non_zero_divisor
        // 对所有有符号 '/' 与 '%' 统一施加 !(lhs == INT_MIN && rhs == -1) 安全义务！
        ```
    - **`packages/compiler/src/verification/execution/program/walk_body.rx:158-170`**：当 `!returns_unit` 且遍历完入口块后剩余继续路径条件 `walk.path != null` 时，必须向安全证明义务列表追加不可达断言 `(assert (not <walk.path>))`（若 Z3 找到令 `walk.path` 为真的输入，立即报 `ControlFlowFallthrough` 反例）。

2. **单进程双向管道增量会话（Persistent Pipe `z3 -in -smt2` + `(push)`/`(pop)`）**
    - **目标文件**：`packages/compiler/src/verification/solver/`、`packages/compiler/src/verification/root.zig`。
    - **增量会话交互协议（0 临时文件、1 个常驻进程验证整个工程）**：
        ```smt2
        ;; 进程初始化一次发送：
        (set-option :print-success true)
        (set-option :produce-models true)
        (set-option :timeout 10000)       ;; 10s 软超时，防非线性位向量挂死构建！
        (set-option :memory_max_size 2048)

        ;; 对每个待验证函数 f（先查验证条件 AST 的 Blake3 缓存，命中直接跳过！）：
        (reset)                           ;; 清空上一函数上下文，无需重启 OS 进程！
        ;; 写入 f 的输入符号声明、公共 let 绑定与 requires 假设
        (declare-const in_x (_ BitVec 64))
        (assert <requires_pred>)

        ;; 阶段 A：空洞前提检查（Vacuity Check）
        (push 1)
        (check-sat)                       ;; 若返回 unsat -> 报告 VacuousRequires
        (pop 1)

        ;; 阶段 B：除零/溢出/越界/契约后置条件违例检查
        (push 1)
        (assert (or <safety_violation_1> ... (not <ensures_pred>)))
        (check-sat)
        ;; 若返回 sat -> 无需重解！直接在同一管道紧接着写入：
        (get-value (in_x ...))
        (pop 1)
        ```
    - **惰性证据序列化**：在 `verification/root.zig:109-112` 中，仅当调用方显式请求导出证明工件包（`options.emit_evidence_bundle == true`）时才序列化 JSON，日常 `zxc verify` 省去 100% 巨型 JSON 拼接内存。

3. **模块化 Hoare 调用契约推理（消灭指数级函数体内联）与完整 IR 覆盖**
    - **模块化调用点翻译（`verification/execution/calls/`）**：
        - 当调用目标 `g(arg_expr)` 声明了契约（`g.contracts.count() > 0`）时：**不再展开 `g` 的函数体**，而是：① 生成调用点前置义务 `obligation: g_requires[param := arg_val]`；② 声明新鲜 Skolem 符号 `(declare-const __call_ret_k <Sort>)`；③ 在当前路径假设集注入 `assume: g_ensures[param := arg_val, result := __call_ret_k]`！这不仅将全程序验证复杂度从调用深度指数级 $O(B^D)$ 降为单函数模块化线性之和 $\sum_f O(|f|)$，还**原生解锁了自递归函数的归纳契约证明**！
    - **补齐核心 IR 语义编码**：
        - `Scope`：按语句顺序扩展局部 SSA 符号映射环境并累积块内安全义务；
        - `Optional(T)` 与 `TaggedUnion`：直接映射为 Z3 原生代数数据类型 `(declare-datatype Opt_T ((None) (Some (val T))))`；
        - `Iteration`：支持读取循环状态契约不变式（Havoc 循环状态变量 → 检验初始态满足 Invariant → 假设 Invariant 与继续条件检验单步保持性 → 假设 Invariant 与终止条件继续后续路径）；对无显式不变式的短定长循环提供有界模型检验（BMC $K$ 步展开 + 展开深度提示）。

---

### 6.2 硬件 / Verilog 后端：“先打印 SMT 文本再重解析”架构断层与 RTL 综合缺陷

- **代码实证**：
    - [hardware/root.zig](../packages/compiler/src/backends/hardware/root.zig#L49-L55)、[terms/parse/walk.zx](../packages/compiler/src/backends/hardware/terms/parse/walk.zx#L12-L104)、[verilog/node/binary.zx](../packages/compiler/src/backends/verilog/node/binary.zx#L34-L58)、[verilog/layout/registers.zx](../packages/compiler/src/backends/verilog/layout/registers.zx#L48-L64)、[verilog/layout/const.zx](../packages/compiler/src/backends/verilog/layout/const.zx#L1-L3)、[always.tpl](../packages/compiler/src/backends/verilog/layout/templates/always.tpl#L4)。
- **机制与危害**：先把 `zx.ir` 打印成 ASCII SMT-LIB2 文本再词法解析回硬件节点；除零周期把 `'bx` 锁存进输出数据寄存器污染下游逻辑；$(W+1)$ 位有符号取余赋给 $W$ 位线网触发综合器/Verilator `WIDTHTRUNC` 告警；`>64` 位常量截断；硬编码 `zxc_core`/`zxc_kernel` 无法多模块同工程综合；组合 `ready` 直通环与大位宽单拍组合除法时序违例。

#### 最优最佳实践根治蓝图（对标 MLIR CIRCT `hw`/`comb`/`seq` 结构化硬件图 + AXI4-Stream 时序收敛）

1. **类型化结构驻留硬件图构建器 `HardwareGraphBuilder`（彻底废除 SMT 文本中转）**
    - **目标文件**：重构 `packages/compiler/src/backends/hardware/`，物理删除 `packages/compiler/src/backends/hardware/terms/parse/`。
    - **直接 IR → 硬件 DAG 降级与 CSE**：
        - 定义规范硬件节点键 `HwNodeKey = { op: HwOp, width: u16, signed: bool, lhs: NodeId, rhs: NodeId, aux: u32 }`（其中位向量常量使用驻留多字数组 `limbs: u64[]`，无损表示 `1..256` 位宽任意常量！）；
        - 直接递归遍历 `zx.ir` 表达式调用 `builder.intern(key)`：在插入时自动完成常量折叠（Constant Folding）、代数恒等化简（`x + 0 -> x`、`x & all_ones -> x`、2 的幂乘除转逻辑/算术移位）与哈希驻留公共子表达式消除（Hash-Consed CSE），速度提升一个数量级且 100% 类型精确。

2. **工业级可综合 RTL 生成规范（零 `'bx` 传播、Verilator `-Wall` 洁净、参数化命名与 Skid Buffer）**
    - **目标文件**：`packages/compiler/src/backends/verilog/{node,layout}/`。
    - **阻断 4 态 `'bx` 传播与消除位宽截断告警**：
        ```verilog
        // 1) 除法/取余安全除数钳位（杜绝仿真与门级网表 'bx 扩散，fault 信号已独立精确上报告警）
        wire [63:0] n_7_safe_rhs = (|n_6) ? n_6 : 64'd1;
        // 2) 有符号 INT_MIN / -1 与取余显式位宽切片（100% 通过 Verilator -Wall / Synopsys DC Lint）
        wire signed [64:0] n_8_wide_rem = $signed({n_5[63], n_5}) % $signed({n_7_safe_rhs[63], n_7_safe_rhs});
        wire [63:0] n_8 = n_8_wide_rem[63:0];

        // 3) 输出寄存器仅在有效且无故障周期使能翻转（既阻断故障脏值写出，又启用 ASIC 时钟门控 Clock Gating 省功耗！）
        always @(posedge clk) begin
          if (!rst_n) begin
            out_valid <= 1'b0;
            out_fault <= 1'b0;
            out_data  <= {OUT_W{1'b0}};
          end else if (step_enable) begin
            out_valid <= in_valid;
            out_fault <= in_valid & core_fault;
            if (in_valid && !core_fault) begin
              out_data <= core_result;
            end
          end
        end
        ```
    - **模块名按入口符号命名空间化**：将硬编码 `zxc_core` / `zxc_kernel` 改为 `<sanitized_module_name>_core` 与 `<sanitized_module_name>`，允许多个 zray 硬件加速核在同一 FPGA/ASIC 顶层网表中并存例化。
    - **标准双槽 AXI4-Stream Skid Buffer 切断组合反压环 + 多拍时序状态机**：
        - 在核外围生成标准 2 寄存器弹性缓冲（Skid Buffer）：`in_ready <= !skid_valid;`（纯寄存器输出，**0 组合反压逻辑级数**！当下游 `out_ready == 0` 突然反压的那一拍，上游已在途的数据存入 `skid_data` 寄存器并拉低 `in_ready`，下游恢复后优先吐出 `skid_data`），彻底消除多级模块级联的组合时序环与建立时间违例；
        - 对 64 位整数除法/取余或有界 `loop` 迭代，生成基于基-4 恢复余数状态机（或可配置流水线级数 `PIPELINE_STAGES`）的多周期 `IDLE -> BUSY(cnt) -> DONE` 有限状态机，使主频轻松收敛至 300–500 MHz+。

---

## 第七章：构建流水线、`--serve` 常驻守护、CLI、`lint/fmt` 与包管理生态

### 7.1 `--serve` 常驻守护进程僵尸泄漏与竞态的完整根因链

- **代码实证**：
    - [resident/service.zig](../packages/compiler/build/resident/service.zig#L44-L165)、[resident/watch.zig](../packages/compiler/build/resident/watch.zig#L25-L92)、[resident/modules.zig](../packages/compiler/build/resident/modules.zig#L21-L55)。
- **机制与危害**：`spawn` 守护进程设 `.stdin = .ignore`（`/dev/null` 立即读到 0 字节 EOF），使 `startParentWatch` 当场退出失效；服务端接受的连接无 `SO_RCVTIMEO`，且 `Watch` 线程在 `state == active` 时直接 `continue` 跳过超时检查，客户端半途被杀即制造**永久存活僵尸进程**；冷启动 5 路构建并发 `deleteFile("generator.sock")` 互相踩踏拉起 5 个守护进程；`Watch.shutdown` 在后台线程与主线程并发写 `Cache` 引发数据竞争；单槽 `Batch` 缓存频繁抖动。

#### 最优最佳实践根治蓝图（对标 Bazel Server / `rust-analyzer` 单实例文件锁与双模态看门狗）

1. **内核级 `flock` 单实例选举协议（彻底消灭 5 进程并发踩踏）**
    - **目标文件**：`packages/compiler/build/resident/service.zig`。
    - **启动握手时序**：
        1. 守护进程进入 `serve(sock_path)` 第一步，先打开同目录锁文件 `<sock_path>.lock`，执行非阻塞排他锁 `std.posix.flock(lock_fd, std.posix.LOCK.EX | std.posix.LOCK.NB)`；
        2. 若返回 `error.WouldBlock`：说明已有兄弟守护进程正在启动或运行，当前进程**不动 `generator.sock`，直接 `exit(0)`**；客户端连接侧若遇 `ConnectionRefused`/`FileNotFound` 执行 `5ms -> 15ms -> 40ms` 退避重连，自动汇合到唯一获锁的守护进程上！
        3. 获锁进程安全清理残留 `generator.sock`，绑定监听套接字（先 `bind` 到 `<sock_path>.tmp.<pid>` 再原子 `rename` 到 `generator.sock`，客户端看到的监听文件 100% 已 `listen` 就绪！），并在进程全生命周期保持 `lock_fd` 打开（若进程 `SIGKILL` 崩溃，内核自动释放 `flock`！）。

2. **全套套接字超时 + 64 位编码时间戳双态看门狗 + 零跨线程竞态关停**
    - **目标文件**：`packages/compiler/build/resident/{service,watch,modules}.zig`。
    - **服务端流超时**：在 `serve()` 中对每次 `server.accept()` 返回的 `client_stream.handle` 立即调用 `setsockopt(SO_RCVTIMEO = 30s, SO_SNDTIMEO = 60s)`，杜绝半死连接永久阻塞 `readRequest`；
    - **64 位原子状态字消除 `active` 盲区**：
        ```zig
        // bit 63: 1 = 正在处理请求 (active), 0 = 空闲等待 accept (idle)
        // bits 0..62: 当前状态起始单调时钟纳秒戳 (monotonic_ns)
        state_word: std.atomic.Value(u64),
        stopping: std.atomic.Value(bool) = .init(false),
        ```
        `Watch` 线程每 5s 唤醒读取一次 `word = state_word.load(.acquire)`：
        - 若 `is_active == 0` 且 `now_ns - ts > idle_timeout_ns (180s)`：触发正常空闲退役；
        - 若 `is_active == 1` 且 **`now_ns - ts > max_active_request_ns (300s)`**（或检测到 `stat(sock_path).ino != my_sock_ino`）：判定卡死或已被隔离，触发保护性退役！
    - **主线程串行持久化关停（根除 `Cache` 竞态）**：`Watch` 触发退役时**绝不在后台线程直接调用 `resident.persist()`**，而是仅执行 `stopping.store(true, .release); _ = std.posix.shutdown(listen_fd, .both);` 唤醒阻塞在 `accept()` 的主线程；由主线程跳出监听循环后在单线程无竞争状态下执行 `resident.persist()`、删除 `generator.sock` 并干净退出！
    - **8 槽 LRU 多根缓存**：将 `resident/modules.zig` 的单槽 `current: ?Entry` 改为固定 `[8]?Entry` LRU 环，使一次构建中交替请求的 `compiler`、`genz`、`cli`、`lint`、`pkgs` 5 个生成集全部热驻留，切换命中耗时 $< 2\text{ms}$。

---

### 7.2 分区编译缓存写竞争、4 线程硬上限、Apple Silicon 禁 `-fno-llvm` 与 C-ABI 隔断墙

- **代码实证**：
    - [backends/zig/cache.zig](../packages/compiler/src/backends/zig/cache.zig#L451-L605)、[backends/zig/modules.zig](../packages/compiler/src/backends/zig/modules.zig#L437)、[build/parser.zig](../packages/compiler/build/parser.zig#L309)、[partition/bridge.zig](../packages/compiler/build/partition/bridge.zig#L6-L219)。
- **机制与危害**：`cache.zig` 用 `createFile` 原地截断已有缓存文件导致并发读进程读到 0 字节残片，且 5 个生成集共用单一路径 `zxc.uniqueness.memo` 互相覆写；代码生成硬卡 4 线程；`aarch64-macos` Debug 禁用 Zig 自托管快速后端；跨分区 `callconv(.c)` 指针桥限死 6 参数且隔断 Release 跨分区优化。

#### 最优最佳实践根治蓝图（对标 Go `$GOCACHE` 原子 CAS + Rust 目录聚类 CGU + ThinLTO）

1. **256 子目录扇出 + 写临时文件原子 `rename` + 函数级摘要存储**
    - **目标文件**：`packages/compiler/src/backends/zig/cache.zig`、`packages/compiler/src/backends/zig/modules.zig:437`。
    - **原子无锁写盘协议**：路径改为 `functions/<hex[0..2]>/<hex[2..64]>.zig`（消除单目录数万文件APFS/ext4 目录锁竞争）；`put()` 先判断目标文件是否已存在（内容寻址下同名即同内容，已存在直接跳过写盘！），不存在则写入同目录临时文件 `.<hex[2..16]>.tmp.<pid>.<tid>`，写完调用 `std.fs.Dir.rename` 原子替换——并发读进程永远只看到完整文件！
    - **隔离 Memo 并放开多核扩展**：配合 2.4 节参数化唯一性摘要，按清单指纹 `<manifest_hash>.uniqueness.memo` 独立命名（或直接合入函数级缓存）；将 `modules.zig:437` 的 `@min(..., 4)` 调优为 `@min(zx.parallel.width(), 16)`。

2. **源码目录跳跃一致性哈希（Jump Consistent Hash）分区 + Debug `-fno-llvm` / Release ThinLTO**
    - **目标文件**：`packages/compiler/build/partition/{plan,bridge}.zig`、`packages/compiler/build/parser.zig:309`。
    - **高内聚增量分区算法**：
        - 以每个函数所属源码的包内二级目录前缀（如 `zx/analysis/semantic`、`rx/analysis/inference`）计算 64 位哈希，通过 7 行无状态 `jumpConsistentHash(dir_hash, num_partitions)` 映射到目标分区 $0 \dots P-1$（当单目录过大超均衡水位 $1.25 \times \text{Avg}$ 时按子目录二次分流）；
        - 同一子系统的紧密调用链 95% 落在同一编译分区 `.o` 内（天然跨函数内联），日常修改单个目录仅重编 **1 个分区 `.o`**！
    - **双档编译后端提速**：
        - **Debug 开发/快验档**：在 `parser.zig:309` 放开 `aarch64-macos` 与 `x86_64-linux` 的 Zig 自托管后端 `-fno-llvm`（配合 macOS 系统 `ld` / Linux `mold`），将单分区 `.o` 生成与链接从数秒压至百毫秒级；
        - **Release 发布/里程碑档**：升级 `partition/bridge.zig` 使用规范按值 ABI 直接传递结构体签名（彻底废除 6 参数上限与逐参取地址包装），并在 Release 构建开启 LLVM **`-flto=thin`**——各分区并行生成带摘要索引的轻量化 Bitcode，链接期多线程并行执行跨分区内联、死代码消除与常量传播！

---

### 7.3 CLI 单次编译线程安全违规、用户 `zxc build` 全量重编、`--watch` 缓存每轮销毁与 `check-rx` $O(F \times M)$ 重分析

- **代码实证**：
    - [cli/src/main.zig](../packages/cli/src/main.zig#L149)、[cli/build/native.zig](../packages/cli/src/cli/build/native.zig#L183)、[backend/target.zx](../packages/cli/src/cli/rx/execution/backend/target.zx#L15)、[watch/driver/storage.zig](../packages/cli/src/cli/watch/driver/storage.zig#L42-L56) 及 [L148-L157](../packages/cli/src/cli/watch/driver/storage.zig#L148-L157)、[cli/rx/load.zig](../packages/cli/src/cli/rx/load.zig#L240-L380)。
- **机制与危害**：`main.zig` 把非线程安全的 `ArenaAllocator` 传给并发分析导致堆破坏风险；用户 `zxc build` 全模块单次重编且将全部生成源码转义为巨型 JSON 算哈希，`wasm32-wasi` 误判为普通 CLI；`--watch` 500ms 全目录 `stat` 轮询且每轮结束 `deinit` 销毁全部内存缓存；`check-rx --entry` 每检查 1 个函数重读重析全工程（$O(F \times M)$）。

#### 最优最佳实践根治蓝图（对标 Go Action Graph 增量构建与系统事件驱动热重编）

1. **立即修复并发分配器竞态与目标三元组识别**
    - **`packages/cli/src/main.zig:149`**：将传给 `compileWithOptions(..., .{ .concurrent_analysis = true })` 的并发底座分配器改为 `std.heap.smp_allocator`（仅单线程结果汇总缓冲用外层 Arena）。
    - **`packages/cli/src/cli/rx/execution/backend/target.zx:15`**：改为按前缀匹配 `startsWith(triple, "wasm32")` 或 `startsWith(triple, "wasm64")`，区分 `freestanding`（Reactor 库模式，精确传递 `--export=zxc_alloc --export=zxc_free --export=<entry>`，移除暴露全部内部符号的 `-rdynamic`）与 `wasi`（命令/Reactor 模式）。

2. **用户态 `zxc build` 流式指纹、增量分区 `.o` 缓存与 LRU 磁盘清理**
    - **`packages/cli/src/cli/build/native.zig:183`**：废除 `json(scratch, bundle.modules)`，直接向 `Blake3` 流式写入每个生成模块的 `(name.len, name, content_digest_32B)`（耗时从几十毫秒降至几十微秒，0 内存分配！）；
    - 当用户工程模块数 $> 32$ 时，复用 7.2 节的分区 `.o` 编译缓存与 `.zxc/cache/semantic` 二进制缓存；在 `.zxc/build` 下维护轻量 `lru_manifest.bin`，自动淘汰超过最近 16 个活跃构建指纹的陈旧产物目录。

3. **事件驱动常驻 `--watch` 与 $O(M + F)$ 项目级 `check-rx`**
    - **`packages/cli/src/cli/watch/driver/storage.zig`**：将 `SemanticCache`、`GenerationCache`（设 `keeps_memo = true`）及 `ParseCache` 提升为 `WatchSession` 持久字段跨轮次保留；用 OS 内核目录事件通知（macOS `kqueue` 监听目录 FD / FSEvents，Linux `inotify_add_watch`）+ `30ms` 合并去抖窗口取代 500ms 全盘 `stat` 轮询——收到具体变更文件路径后直接定向失效对应模块的 `ParseCache` 与 `SemanticCache` 条目，热增量重编压缩至 **50–150ms**！
    - **`packages/cli/src/cli/rx/load.zig:240-380`**：在 `check-rx` 命令顶层先构建一次共享 `WorkspaceSnapshot`（包含只读加载一遍的源码映射表、共享 `ParseCache` 与全项目 RX/ZX 推导上下文），随后遍历待检入口列表直接查询已推导图，消除 $F$ 倍重复磁盘 I/O 与前端重跑。

---

### 7.4 `zxc lint` / `zxc fmt` 单文件 2–3 次重解析、单路径 CLI 限制与 $O(T^2)$ 排版扫描

- **代码实证**：
    - [cli/lint/source.zig](../packages/cli/src/cli/lint/source.zig#L90-L106)、[order/document.rx](../packages/compiler/src/zx/frontend/syntax/program/order/document.rx#L50-L87)、[arguments/scan.zx](../packages/cli/src/arguments/scan.zx#L139-L140)、[lint/src/layout/breaks.zx](../packages/lint/src/layout/breaks.zx#L81-L88)、[opening_at_end.zx](../packages/lint/src/layout/opening_at_end.zx#L48-L80)。
- **机制与危害**：`zxc lint` 对同一文件连续执行 `formatModule`（内部解析 2 次）+ `parseModule`（第 3 次解析）；CLI 拒绝多文件路径参数；排版器缺括号配对索引导致 $O(T^2)$ 重复向后扫描。

#### 最优最佳实践根治蓝图（对标 `zig fmt` / `biome` 单趟 Wadler–Lindig 布局引擎与多核批处理）

1. **单次解析贯穿 Lint + Format 全链路**
    - **目标文件**：`packages/cli/src/cli/lint/source.zig`、`packages/compiler/src/zx/frontend/syntax/program/order/document.rx`、`packages/lint/src/layout/`。
    - **统一流水线**：无论 `zxc fmt` 还是 `zxc lint`，每个文件**只调用 1 次** `parseModuleWithTrivia(source)` 产出紧凑 `Ast` + `Tokens` + `Comments`：
        - `zxc lint` 直接在该 `Ast` 上运行语义/行数/规范检查，同时运行单趟排版生成规范字节流 `formatted`，与原始 `source` 做一次 `std.mem.eql(u8, source, formatted)` 即可精确判定格式合规性；
        - 在 `document.rx` 中直接依据首遍 `Ast` 顶层声明类别与相邻注释行号一步计算标准空行数，**彻底物理删除编辑后再调 `parseProgram` 的二次重解析（L75）及 XML 二次重解析（`xml/render.rx:15`）**！

2. **$O(T)$ 括号配对预索引表与后缀宽度单调预计算**
    - 在进入 `lint/src/layout/` 之前，用 15 行单趟栈扫描预填数组 `matching_delim: u32[]`（对每个 `(`, `[`, `{` 记录对应闭括号下标，反之亦然，耗时 $O(T)$）：
        - `opening_at_end.zx` 查找匹配的开括号直接读取 `matching_delim[close_tok]`（从 $O(T)$ 扫描降为 **$O(1)$ 数组索引**）；
        - `breaks.zx` 自右向左逆序累加每条表达式链无换行时的平面列宽 `flat_width_suffix: u32[]`，$O(1)$ 判定是否超过 90 列换行阈值。

3. **多路径/目录递归发现与进程内工作线程池**
    - 修改 `packages/cli/src/arguments/scan.zx:139`，允许 `zxc fmt [paths...]` 与 `zxc lint [paths...]` 接收 0 个（默认当前工作区）或任意多个文件/目录参数；自动并行遍历目录树（内置跳过 `.git`、`.zig-cache`、`.zxc`、`zig-out`、`node_modules` 及规则约定的 `docs/`），在单进程 `smp_allocator` + 工作线程池（每线程复用 1 个 `zx.Arena`）中批处理全仓数千个文件，全仓格式化/检查总耗时压入 **100–200ms**！

---

### 7.5 `pkgs` 菱形依赖版本分裂、图校验 $O(E \cdot V)$ `.splice`、`translib` 死锁与 `test` 53 万缓存文件风暴

- **代码实证**：
    - [install/fresh/advance.rx](../packages/cli/src/package/install/fresh/advance.rx#L9-L26)、[pkgs/src/graph/walk.zx](../packages/pkgs/src/graph/walk.zx#L50-L111)、[admit_path.zx](../packages/cli/src/package/archive/extract/admit_path.zx#L12-L28)；[translib/scripts/processes.ts](../packages/translib/scripts/processes.ts#L30-L47)、[json/parse.ts](../packages/translib/scripts/json/parse.ts#L13-L73)、[evidence.ts](../packages/translib/scripts/evidence.ts#L35-L76)；[test/build/runtime.zig](../packages/test/build/runtime.zig#L119-L205)、[test/build.zig](../packages/test/build.zig#L1113-L1244)。
- **机制与危害**：`pkgs` 菱形兼容依赖不求交导致同一大版本分裂出两个包实例（破坏跨包共享名义类型兼容），锁图校验用 `.splice` 呈 $O(E \cdot V)$；`translib` 进程意外终止后 `execution.lock` 永久死锁、`json/parse.ts` 每次 `text.slice(offset)` 呈 $O(N^2)$、重复哈希 100 MB `bun` 可执行文件 $2U+3$ 次；`packages/test` 链接 ~700+ 个独立测试二进制、启动 >650 次冷 `node` 进程且 `has_side_effects = true` 废掉构建缓存。

#### 最优最佳实践根治蓝图（对标 Cargo SemVer 合一求解与聚合测试运行器）

1. **`pkgs` 同主版本轨迹区间求交合一 + $O(V + E)$ 图遍历**
    - **目标文件**：`packages/cli/src/package/install/fresh/`、`packages/pkgs/src/graph/walk.zx`、`packages/cli/src/package/archive/extract/`。
    - **菱形依赖合一算法**：维护激活约束表 `ActiveTrack = Map<(PackageName, CompatTrack), SemverRange>`（其中 `0.0.z` 补丁号独立成轨，`0.y.z` 次版本号成轨，$\ge 1.0.0$ 主版本号成轨，对齐 Cargo 语义）：
        - 新入边声明依赖 `foo: ^1.2.0` 时，若 `(foo, v1)` 轨已有激活区间 `^1.0.0`，调用已有的 `version/range/intersection.zx` 合并为交集 `^1.2.0`；若已选版本 `1.5.0` 仍满足交集则直接共享同一包节点 ID；若交集非空但当前选定版本不满足则回溯重选最高兼容版；唯独交集为空时报错提示冲突链；
    - **`graph/walk.zx` 线性化**：将所有 `state.states.splice(idx, 1, [next])[0]` 替换为独占数组单点赋值（配合 `ZxSlice` 原地写，`O(V + E)` 零分配）；归档解压用 `BytesInternTable` 做规范化小写路径 $O(1)$ 碰撞检测，解压完成后原子写入 `.verified_sha256` 印记并将缓存包目录置为 `0o555` 只读，后续安装热命中仅需 1 次 `stat(".verified_sha256")`。

2. **`translib` 自愈进程锁、粘性正则 $O(N)$ 扫描与哈希记忆化**
    - **`packages/translib/scripts/processes.ts`**：`mkdir("execution.lock")` 捕获 `EEXIST` 时读取锁内 `owner.json`（含 `{ pid, started_at }`），调用 `try { process.kill(pid, 0); } catch (e)`——若返回 `ESRCH`（进程已不存在），原子重命名回收旧锁目录并重新获取，彻底根除孤儿死锁；
    - **`packages/translib/scripts/json/parse.ts`**：将数字/字符串词法正则统一加上 `/y`（sticky）标志，直接设置 `NUMBER_RE.lastIndex = offset; const m = NUMBER_RE.exec(text);`，**删除 `text.slice(offset)` 整串后缀拷贝**，大 JSON 解析从 $O(N^2)$ 恢复严格 $O(N)$；
    - **`packages/translib/scripts/{evidence,parity}.ts`**：增加模块级 `const fileDigestCache = new Map<string, string>()`，工具链指纹改取 `Bun.version + ":" + Bun.revision`（省去反复读取哈希百兆 `bun` 二进制），`parity.ts` 改为并发度 `os.availableParallelism()` 的工作池并行执行 `Promise.all([runOracle(), runCandidate()])`。

3. **`packages/test` 二进制合流与单进程 Node 批量运行器**
    - **目标文件**：`packages/test/build.zig`、`packages/test/build/runtime.zig`。
    - **测试二进制合流（700+ → ~15）**：为每个包/子系统自动生成一个聚合入口（在 `comptime` 引用该组所有 `*_test.zig` 文件），使同组百余个测试文件共享 **1 次** Zig 标准库与被测包编译链接（链接耗时与 `.zig-cache` 53 万碎片文件同步下降 95%+）；
    - **一致性用例批处理与 Node 常驻运行器**：将 `runtime.zig` 的 ~500 个用例仿照 `frontend.zig` 合并进单次 `zxc-bootstrap` 批量代码生成调用；编写 40 行轻量脚本 `packages/test/scripts/batch_node_runner.mjs`，在 **1 个** Node 进程内通过 `vm.compileFunction`（替代 170 次 `node --check`）与并发 Worker 批量跑完 JS/WASM/N-API 套件；移除所有纯确定性校验步骤上的 `step.has_side_effects = true`（改为输出 `.ok` 印记文件接入 Zig 增量构建图）。

---

## 第八章：标准库（`packages/std`）协议缺陷、分配器抖动与核心原语缺口

### 8.1 `std:http`、`std:child_process`、`std:url`、`std:fs`、`std:path`、`std:zlib`、`std:crypto` 工程级修复蓝图

- **代码实证**：
    - [http/root.zig](../packages/std/src/http/root.zig#L17-L62)、[http/options.zig](../packages/std/src/http/options.zig#L8-L14)、[child_process/batch.zig](../packages/std/src/child_process/batch.zig#L5-L128)、[url/host/root.zig](../packages/std/src/url/host/root.zig#L49-L60)、[path/resolve.zig](../packages/std/src/path/resolve.zig#L16-L68)、[url/api/root.zig](../packages/std/src/url/api/root.zig#L35-L44)、[url/search_params/sort.zig](../packages/std/src/url/search_params/sort.zig#L5-L26)、[zlib/decompress.zig](../packages/std/src/zlib/decompress.zig#L12-L47)、[crypto/blake3.zig](../packages/std/src/crypto/blake3.zig#L95-L118)。

#### 分模块详细根治方案（100% 严守 `std:*` 零 `mutable_opaque` 句柄红线）

1. **`std:http`：透明进程级证书库缓存 + Keep-Alive 连接池 + 超时与重定向（对标 Go `http.DefaultTransport`）**
    - **目标文件**：`packages/std/interfaces/http.d.zx`、`packages/std/src/http/{root,options}.zig`。
    - **为什么无需暴露可变句柄即可实现连接池**：ZX 函数签名保持纯值 `request(allocator, io, options): Response ! HttpError`。在 `packages/std/src/http/transport.zig` 内部维护由 `std.Once` 惰性初始化的进程级只读 `RootCaBundle`（整个进程生命周期只扫描解析 1 次 macOS Keychain / `/etc/ssl/certs`，消除每次 HTTPS 请求 10–30ms 的 PEM 解析与 RSA/ECDSA 公钥提取开销！）以及带互斥保护的空闲连接池 `ConnectionPool`（默认开启 `keep_alive = true`，按 `(scheme, host, port)` 缓存最多 64 条空闲 TLS/TCP 流，空闲超 60s 自动淘汰）。
    - **接口与内存加固**：
        - 在 `http.d.zx` 的 `HttpError` 中补齐 `TlsDisabled`、`Timeout`、`TooManyRedirects`；在 `RequestOptions` 中新增 `timeout_ms?: u64`（默认 `30_000`）与 `max_redirects?: u8`（默认 `0` 保向后兼容，设 `>0` 时自动跟随 `301/302/303/307/308` 并在跨域跳转时自动剥离 `Authorization`/`Cookie` 敏感头！）；
        - 将响应头缓冲区从盲目按 `max_header_bytes`（上限 16 MiB）预分配改为固定栈上 `8 KiB` 起步，仅在遇到超大响应头时按需扩容至 `max_header_bytes`。

2. **`std:child_process`：修复 `spawnBatchSync` 50KB 假死、静态/堆混装释放 UB 与超时控制**
    - **目标文件**：`packages/std/interfaces/child_process.d.zx`、`packages/std/src/child_process/{root,batch}.zig`。
    - **精确修复**：
        - 在 `SpawnOptions` 与 `BatchOptions` 中新增 `timeout_ms?: u64`：启用时通过 `std.Io` 计时器监控子进程，超时先发 `SIGTERM` 宽限 200ms 后发 `SIGKILL` 并回收僵尸 PID，返回 `error.Timeout`；
        - 在 `batch.zig` 中：① 删除内部私建的 `page_allocator` GPA，统一使用传入的 `allocator`；② 由于 `BatchEntryResult` 接口契约本来就不返回 `stdout`/`stderr`，将 `std.process.run` 替换为显式设置 `.stdout_behavior = .Ignore, .stderr_behavior = .Ignore` 的 `Child.spawn` + `wait`（子进程无论打印 50 KB 还是 50 GB 日志都直接进内核 `/dev/null`，0 内存缓冲、彻底根除 `StreamTooLong` 误报！）；③ 将失败原因改为纯枚举 `SpawnFailureKind`（或所有分支字符串统一经 `allocator.dupe` 分配），彻底消除静态常量段与堆指针混装导致的释放 UB。

3. **`std:url` 与 `std:querystring`：修复 `xn--` Punycode 校验绕过 + 单缓冲 1 次分配 `Url`（对标 Servo `rust-url`）**
    - **目标文件**：`packages/std/src/url/{host/root,api/root,search_params/sort}.zig`、`packages/std/src/querystring/percent.zig`。
    - **封堵 UTS #46 Punycode 漏洞（`url/host/root.zig:49-60`）**：增加辅助检测 `containsXnDashLabel(input)`（检查开头或紧跟 `.` 后是否出现大小写不敏感的 `"xn--"`）。只要 `!is_pure_ascii or containsXnDashLabel(input)` 为真，强制进入 `idna.toAscii` 执行完整 Punycode 解码、NFC 归一化与双向字符/连字符合法性校验！
    - **单缓冲 `Url` 内存布局（15+ 次堆分配 → 1 次堆分配）**：
        - 解析过程在栈上 `512B` `SmallBuffer` 组装规范化 `href` 字符串，同步记录 `scheme_end: u32, username_end: u32, password_end: u32, host_start: u32, host_end: u32, port_end: u32, path_start: u32, query_start: u32, fragment_start: u32`；
        - 解析成功末尾仅调用 **1 次** `allocator.dupe(u8, normalized_href)`，返回的 `Url` 结构体中所有 `protocol`/`hostname`/`pathname`/`search`/`hash` 字段全部取该 `href` 缓冲区的零拷贝子切片 `{ .ptr = href.ptr + off, .len = len, .cap = 0 }`！
        - `url.canParse(input, base)` 直接运行同一套状态机的 `NoopSink` 实例（不写任何堆内存），实现真正的 **0 字节堆分配布尔校验**！
    - **零堆分配 UTF-16 码元序比较器（`url/search_params/sort.zig`）**：删除为每个键分配 `[]u16` 的预处理循环，直接在排序比较函数 `lessThanUtf16CodeUnits(a: []const u8, b: []const u8)` 中用双 `Utf8Iterator` 同步解码码点 `cp_a != cp_b`：注意当一个码点落在增补平面 `>= 0x10000`（UTF-16 拆为高代理 `0xD800..0xDBFF`）而另一个落在 `0xE000..0xFFFF` 时，只需对 `>= 0x10000` 减去偏移、对 `0xE000..0xFFFF` 加上 `0x2000` 再做整数比较，即与真实 UTF-16 码元序 **100% 数学等价，且堆分配 = 0**！
    - **`querystring` 快路径**：`percent.decode` 先用 `std.mem.indexOfAny(u8, input, "%+")` 扫描，若返回 `null` 直接零拷贝借用原输入切片返回。

4. **`std:path`、`std:zlib`、`std:crypto` 单趟零碎片化升级**
    - **`packages/std/src/path/resolve.zig`**：删除循环内反复 `allocPrint("{s}/{s}")` + `free` 的 $O(N^2)$ 实现；改为在栈上维护段切片数组 `segments: [64][]const u8`（超 64 段才溢出到堆），正向扫描输入路径压入普通段、遇 `"."` 跳过、遇 `".."` 弹出栈顶，最后精确算出总字节数调用 **1 次** `allocator.alloc` 拼装返回。
    - **`packages/std/src/zlib/` & `zstd`**：解压输出流包裹一层 `ChecksumWriter(InnerWriter, Crc32/Adler32)`，在解压写出字节的同时在线更新校验和寄存器，省去事后对数十 MB 解压结果重扫第二遍内存带宽；对小帧（如 gzip/zlib 头部窗口指数 `wbits < 15` 或总输入 `< 32 KiB`）在栈上或按实际窗口尺寸分配历史缓冲，不再一刀切堆分配 64 KiB。
    - **`packages/std/src/crypto/blake3.zig`**：将 `Blake3State` 中的 `cv_stack: u8[]` 按实际树深 `stack_depth * 32` 切片保存（输入 `< 1 KiB` 时 `stack_depth == 0`，状态快照从固定 1,835B 骤降至 **~96B**！），并在 `std:crypto` 增补单趟免状态快照的 `blake3(allocator, bytes: u8[]): u8[]`（固定仅分配 32B 结果切片）。

---

## 第九章：不破现有语言宪法的高杠杆新增特性完整规格与分阶段根治路线图

### 9.1 严守“无指针、纯 `const`、无用户泛型、零运行时、零可变句柄”的 6 项新增特性规格书

#### 特性 1：语言内建不可变键值表 `Map<K, V>` 与集合 `Set<K>`（对标 Go 内建 `map[K]V` + Rust `hashbrown`）

- **设计定位**：与现有内建 `Array<T>`（`T[]`）完全同级——由编译器内置识别 `Map<K, V>` 与 `Set<K>` 两个类型构造器（**不开放用户自定义泛型类型或泛型函数**），彻底终结业务代码与自举编译器被迫用 $O(N)$ 数组线扫或手搓平行 `states/keys/values` 三切片的历史。
- **键类型静态约束**：编译期限制 `K` 为可确定性哈希且可按值判等的类型：整数（`i8..i64`, `u8..u64`）、`bool`、`string`、`u8[]`、纯无载荷 `enum`，以及仅由上述类型构成的定长元组/平铺结构体（严禁含 `f32`/`f64` `NaN` 歧义键或嵌套 `Map`）。
- **纯函数消费式 API 契约（100% 对齐 `Array` 风格）**：
    ```ts
    const m0: Map<string, u64> = Map.empty() // 或字面量简写 #{"a": 1, "b": 2}
    const val: u64? = m0.get('a') // O(1) 查找，返回可空 T?
    const exists: bool = m0.has('a') // O(1) 存在性判定
    const count: u64 = m0.size // 存活键值对数量
    const [m1, prev]: [Map<string, u64>, u64?] = m0.set('a', 42) // 消费式更新：m0 若独占则原地覆写/扩容！
    const [m2, removed]: [Map<string, u64>, u64?] = m1.delete('b') // 无墓碑后移删除
    ```
- **`genz` 静态降级与唯一性集成**：底层编译为 2.1 节平铺的 `ZxMap(K, V)`（含 `cap == 0` 共享保护位、1B H2 控制字节数组与连续 `{ key: K, val: V }` 平铺槽数组）；当唯一性分析证明 `m0` 处于 `.exclusive` 时，`.set` / `.delete` 直接原地修改（0 拷贝），若被多分支共享则首次修改时 COW 克隆底层桶数组并设旧视图 `cap = 0`；遍历顺序通过维护紧凑插入序数组（类似 Python `dict` / Rust `IndexMap`）保证 **100% 确定性遍历顺序**！

#### 特性 2：受切片（或编译器受控回边）保护的名义递归数据类型（对标 Rust ADT）

- **语法与语义规则**：无需新增任何指针关键字，直接放开顶层具名 `enum`（`TaggedUnion`）与 `type`（`Object`）的自引用及同模块互引用（如 3.2 节 `JsonValue`、`AstNode`、`Tree`），由编译器 Tarjan 值环检查静态拦截无限大小直接内联环，配合穷尽 `match` 与自递归函数构成完整的树/图处理能力。

#### 特性 3：零拷贝子视图 `array.slice(start, end)` / `string.slice(start, end)` 与循环字符串拼接融合

- **API 与边界契约**：
    - `arr.slice(start: u64, end: u64): T[]`：若 `start <= end <= arr.length`，返回 `{ .ptr = arr.ptr + start, .len = end - start, .cap = 0 }`（$O(1)$ **0 字节堆分配**，越界抛出 `IndexOutOfBounds`）；同时在唯一性分析中建立 `view borrows arr` 别名边，若 `arr` 随后在同一作用域被原地修改，唯一性求解器自动为 `arr` 触发写时复制，**100% 内存安全**！
    - `str.slice(startByte: u64, endByte: u64): string`：额外对 `startByte` 与 `endByte` 执行 2 指令 `isCharBoundary` 校验（非码点边界返回 `InvalidUtf8Boundary` 错误），同样 $O(1)$ 零拷贝返回合法 `string`！
- **循环内独占字符串追加自动融合**：在 `genz` 中识别 `loop` 状态字段 `` s.acc = `${s.acc}${piece}` ``：当 `s.acc` 在循环步内独占时，自动将其内部表示升级为带 `cap` 的 `ZxSlice(u8)` 并在尾部原地 `zxReserveExclusive` 追加 `piece`（复杂度从 $O(N^2)$ 重复拼接直降至线性 **$O(N)$**！）。

#### 特性 4：循环内隐式拷贝退化静态诊断（`zxc check --warn-loop-copy` / `zxc lint` 规则）

- **机制**：在唯一性求解完成后扫描所有 `Iteration` 体内的 `.push`、`.concat`、`.splice`、`list_update`、`Map.set` 站点：凡未能获得 `.exclusive` 原地复用许可而回退至深拷贝的站点，输出精准的源码行列诊断与借用冲突证据链（例如：`warning[perf-loop-copy]: list 'state.items' is cloned on every loop iteration because 'alias_view' at line 42 borrows it across line 48`）。

#### 特性 5：标准库核心无句柄纯值模块补齐（`std:json`、`std:time`、`std:crypto` CSPRNG、`std:string`、`std:math`）

- **`std:json`**（依托特性 2 递归 `JsonValue`）：
    ```ts
    export enum JsonValue {
      Null,
      Bool(bool),
      Number(f64),
      String(string),
      Array(JsonValue[]),
      Object(JsonMember[]),
    }
    export type JsonMember = { key: string, value: JsonValue }
    export declare function parse(allocator: Allocator, text: string): JsonValue ! JsonError
    export declare function stringify(allocator: Allocator, value: JsonValue): string ! JsonError
    ```
- **`std:time`**（显式注入 `io` 能力保持纯度边界）：`monotonicNs(io): u64`、`nowUnixNs(io): i128`、`sleepMs(io, ms: u64): void`。
- **`std:crypto` 补齐 CSPRNG**：`randomBytes(allocator, io, length: u64): u8[]`、`randomUuidV4(allocator, io): string`（底层直连操作系统 CSPRNG `arc4random_buf` / `getrandom`，彻底告别加密 Nonce/Salt 无标准随机源的隐患）。
- **`std:string` & `std:math` & `std:fs` 补齐**：零拷贝 `trim` / `trimStart` / `trimEnd` / `startsWith` / `endsWith` / `indexOf` / `split` / `lines`；`f64` 数学函数族（`sqrt`, `abs`, `floor`, `ceil`, `round`, `min`, `max`, `ln`, `exp`, `pow`, `sin`, `cos`）；`fs.readRange(allocator, io, path, offset, length)`、`fs.chmod`、`fs.mkdtemp`。

#### 特性 6：RX `<Parallel>` 并发 I/O 与无锁只读 `<Store>` 放行 + Chase-Lev 工作窃取池

- **编译期校验升级**：在 `compiler/src/rx/analysis/` 中，允许 `<Parallel>` 分支调用满足 `external.concurrent == true` 的纯值 I/O 函数（如并发读取多个文件、并发 `http.request`、并发计算文件哈希）及只读引用 `$store.*` 快照（配合 1.3 节无锁原子读快照，严禁在 `<Parallel>` 内部携带 `setter={[$store.*]}` 写操作，100% 杜绝数据竞争！）。
- **执行底座升级（`packages/core/src/parallel.zig`）**：将当前的单全局互斥锁队列升级为每个工作线程私有的 **无锁 Chase-Lev 环形双端队列（Work-Stealing Deque）**——本地生成的子任务无锁推入/弹出本地队尾（LIFO 热缓存），空闲线程从其他线程队头窃取大粒度任务（FIFO），消除多核锁争用。

---

### 9.2 全仓优先级根治矩阵（P0 → P2）

| 优先级                           | 领域                     | 急需解决的核心病灶                                                                                                                                                                                                                                          | 最优最佳实践根治动作                                                                                                                                                                                                                             |
| :------------------------------- | :----------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **P0**<br>_(正确性与生死线)_     | **服务端与宿主安全**     | **Gateway 1 连接 Slowloris 死锁 + 瞬态错误杀进程**；**`<Store>` `...state` 结构共享永久关闭内存回收**；**N-API `tagged_union` 崩溃**                                                                                                                        | Gateway 接入 `std.Io` 有界并发池 + 四段式超时 + Keep-Alive + 单请求配额隔离；`<Store>` 落地隔离 `request_scratch` + Commit 期零拷贝增量晋升 + 3 纪元无锁双缓冲压缩；补齐 N-API `tagged_union` 编解码与零拷贝 `Buffer`                            |
| **P0**<br>_(正确性与可靠性)_     | **底座、验证与契约**     | **`core/integer/map` 缺墓碑计数永久退化 $O(N)$**；**SMT 验证漏检 `INT_MIN % -1` 与落空分支**；**`Printer` 漏转义 `anytype`/`unreachable`/原语类型**；**`string` UTF-8 穿透漏洞**；**`cli/main.zig` 非线程安全 Arena 竞态**；**`std:url` ASCII `xn--` 绕过** | 收敛为无墓碑后移删除 Robin-Hood / H2 表；修复 `divide.zx` 与 `walk_body.rx`；补齐 Zig 全保留字/原语类型静态转义；建立构造期 SIMD UTF-8 唯一防线并删除消费端重复全扫；修复 `main.zig` `smp_allocator` 与 `url` Punycode 分支                      |
| **P0**<br>_(编译与构建止血)_     | **ABI 分片与守护进程**   | **50 字段巨型门面结构体**；**重解析文本切 `24,192` 个微类型文件且总表仍全量重导出**；**`--serve` 僵尸泄漏与 5 进程踩踏**；**`semantic_cache` 遇库即关**                                                                                                     | `library.zig` 原生发射多符号 `pub fn` 导出；Canonical Layout 去重 + 64 桶 AST 直出按需导入（删全局 `types.zig` 与文本重解析）；`--serve` 加 `flock` 单例锁、套接字超时与 64 位双态看门狗；落地 8B 对齐零拷贝 `ZXCM` 二进制语义缓存并放开带库缓存 |
| **P1**<br>_(运行期吞吐质变)_     | **值布局与中端优化**     | **`T[]` 指针数组装箱**；**三套类型宇宙与 `zx_origin` + 重复展开 Bug**；**`zxAllocate` 丢弃旧块浪费 2.5–3× Arena**；**`loop.next` 二次方整包拷贝**；**`ErrorSet!T` 阻断 LLVM 向量化**                                                                        | 非递归 `T[]` 平铺为连续 `ZxSlice(T)` + 字段对齐重排；依托 Zig PRO + `sret` 合一为单套规范按值 `struct`；切换为 `cap == 0` 哨兵三字长切片 + Arena `remap` 原地延展；补齐 `genz` DAG 单点内联、SROA、循环原地字段写回与区间静态越界消除（BCE）     |
| **P1**<br>_(编译器自身提速)_     | **前端、合一与求解器**   | **`TypeTable` 无哈希索引 $O(T^2)$**；**`.splice(..., [])[1]` 全列克隆**；**RX 并查集无压缩 + $O(2^D)$ Occurs Check**；**增量 `Checkpoint` 对齐悬崖**；**`uniqueness` 25+ 处 `page_allocator` 与 `Storage.append` 逐节点建 Arena**；**Z3 4 进程重解**        | 标识符驻留 `StringId` + `TypeTable` 哈希桶；只读 `[1]` splice 直降零拷贝切片；路径折半并查集 + 轮次戳环检测 + Watchlist + 红绿接口早期截断；单趟 DAG 参数化唯一性摘要 + 分离字段追踪 + 前缀和干扰表；单管道 `z3 -in` `(push)/(pop)` 会话         |
| **P2**<br>_(语言完备与工程生态)_ | **标准库、硬件与工具链** | **缺 `Map`/`Set`、递归类型、`std:json`/`time`/`random`**；**`std:http` 逐请求重解析根证书**；**硬件后端走 SMT 文本重解析**；**`lint/fmt` 3 次重解析与单文件限制**；**`test` 700+ 二进制与 650+ `node` 进程**                                                | 内建 `Map`/`Set`、受切片保护递归类型与 `--warn-loop-copy`；进程级共享 HTTPS 根证书与连接池 + 单缓冲 `Url`；硬件后端直降 Hash-Consed IR + Skid Buffer；`fmt/lint` 单次解析多路径并发；合并 `test` 子系统二进制与单进程 Node 批量运行器            |

---

### 9.3 三阶段自编译安全的分步落地顺序（Execution Dependency Order）

由于 zray 编译器自身使用 ZX/RX 自举编译（任何对生成 ABI 或核心语义的改动都必须保证 `stage0 -> stage1 -> stage2 == stage3` 平滑过渡），推荐严格按以下 **五阶段拓扑顺序** 推进：

1. **阶段 0：零 ABI 破坏的正确性漏洞与构建守护止血（最快 1–2 波见效）**
    - 修复 `core/integer/map` 无墓碑后移删除、`ScratchArena` `.@"16"` 对齐、`column_transfer`/`rows`/`columns.own` UB；
    - 修复 `verification/scalar/divide.zx`（`INT_MIN % -1`）与 `walk_body.rx` 落空断言；修复 `printer/keyword.zx` 全保留字/原语转义；修复 `state_value/conversion` ANF 临时绑定 Bug；
    - 修复 `cli/src/main.zig` `smp_allocator`、`uniqueness` 25+ 处 `page_allocator` + 原子内存序、`--serve` `flock` 单例锁与双态超时看门狗、`backends/zig/cache.zig` 256 目录原子 `rename`；
    - 闭合 `string` 构造端 SIMD UTF-8 校验、`std:url` `xn--` Punycode 分支与 `spawnBatchSync` 管道溢出。
2. **阶段 1：编译流水线去瓶颈（让自举迭代提速 5–10 倍）**
    - 落地 `library.zig` 原生多函数导出（淘汰 `facade.rx` 50 字段大结构体）+ 64 桶 AST 直出类型分片（物理删除顶层 `types.zig` 全量重导出与 `type_shards/source/parse.zx` 文本重解析）；
    - 落地 `Storage.append` 直连、`DenseExprMap` 世代数组、单缓冲流式 `Printer`；
    - 落地 `StringInterner` + `TypeTable` 哈希桶、`.splice(..., [])[1]` 零拷贝消解、RX 路径折半并查集 + 轮次位图 + Watchlist、`ZXCM` 8B 对齐二进制语义缓存与红绿早期截断。
3. **阶段 2：值布局与中端 IR 革命（核心运行期吞吐与内存质变）**
    - 切换列表表示为 24B 无头三字长 `ZxSlice(T)`（`cap == 0` 哨兵 + Arena `remap` 原地延展 + $1.5\times$ 扩容）；
    - 开启非递归聚合列表 `T[]` 100% 内联连续平铺 + 字段对齐重排，并依托 Zig PRO + `sret` 合一为单一规范按值 `CanonicalStruct`（淘汰 `zx_type_*` / `view_value_*` / `zx_origin`）；
    - 接入 `genz` 三趟中端优化（DAG 单点内联 + SROA、`loop` 状态原地写回、支配区间越界消除 BCE 剥离 `ErrorSet!`）及单趟 DAG 参数化唯一性摘要 + 分离字段追踪。
4. **阶段 3：生产级多目标宿主与 `<Store>` 三纪元无锁内存回收**
    - 落地 `<Store>` 隔离 `request_scratch` + Commit 期静态生成增量 `promote_T` + 3 纪元无锁并发读快照与双缓冲压缩；
    - 升级 HTTP Gateway（`std.Io` 有界并发池、四段式超时、Keep-Alive、Radix Trie 路由）、静态特化单趟零拷贝 JSON Codec、N-API `tagged_union` + 实例级 Arena + 零拷贝 `Buffer` + 批量建对象；
    - 升级单管道增量 `z3 -in` 模块化契约验证与直连 Hash-Consed 硬件/Verilog Skid Buffer 后端。
5. **阶段 4：高杠杆新语言原语与生态工具链全面收口**
    - 落地零拷贝 `slice`、受切片保护的名义递归类型、内建 `Map<K, V>` / `Set<K>`、`--warn-loop-copy`、`std:json`/`std:time`/`std:crypto` CSPRNG、升级版 `std:http` 连接池、`<Parallel>` Chase-Lev 工作窃取，最后用新原语反哺简化编译器自举源码并合流 `packages/test` 与多路径 `zxc fmt/lint`。
