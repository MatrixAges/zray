# zray 无指针底层系统与内核级能力设计及执行方案（`SYS-0..8`）

> **状态**：已确认方向并定稿规划（2026-12-25；**后置排期，放后面**——排在全栈自举 `FS-5`、可变值语义 `MVS-0..7`、构建提速与内存削峰 `RSS-1..2` / `BS-1..6` 以及空间数据场 `FD-0..4` 基础稳定之后推进，绝不打断当前在途主线）
> **核心目标**：zray 编译目标本身就是静态 Zig——**Zig 能写的一切底层系统软件（操作系统内核、裸机固件、硬件驱动、底层内存分配器 `malloc`/`Slab`/`Buddy`/`Arena`、`io_uring`/`kqueue`/`epoll`/`IOCP` 内核事件反应堆），zray 都必须能在不引入裸指针、不引入 `unsafe {}` 逃生块、不破坏现有设计理念的前提下达到 100% 同等表达力与同等机器码性能**，最终消除一切“永远只能留给手写 Zig 宿主”的人为禁区。
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)（`SYS-0..8` 后置底层系统与内核能力专项）
> **关联文档**：[根目录 SKILL.md](../SKILL.md) · [FS-2 系统级内存/C-ABI 方案](zx_fs2_system_cabi_plan.md) · [ZX `mut` 可变值语义方案](zx_mut_mutable_value_semantics_plan.md) · [一等索引域数据场与 `for` 内核方案](zx_indexed_field_and_for_kernel_plan.md) · [Blood as Teacher](blood_as_teacher.md) · [The Zero Way](the_zero_way.md)

> [!CAUTION]
> **全局最高级别使用警告（Low-Level API 红线与强制子包物理隔离）**
>
> 1. **严禁用于常规业务场景**：本文档定义的全部特性（`Region`、`layout(packed | extern)`、`sys:mmio`、`sys:dma`、`sys:arch`、`sys:syscall`、`extern` 导入与中断入口、`<Provider capability="allocator">`、`target_providers`、`--freestanding`）均属于 **Low-Level 底层系统级 API**。它们**不适用于一般业务开发（Web 服务、数据处理、AI 编排、常规应用与普通游戏业务逻辑），常规业务代码绝对不应该、也不被允许使用**。
> 2. **仅限直接对接硬件/内核/底层内存时谨慎使用**：只有在确需亲自实现内存分配器、操作系统内核、硬件寄存器/DMA 驱动、内核异步 I/O 反应堆或外部原生二进制协议边界时，才可在充分评估后谨慎启用。
> 3. **强制独立子包物理隔离原则**：当工程确实需要编写较多 Low-Level 代码时，**严禁把 Low-Level 代码与非 Low-Level 业务代码混写在同一个包内**！必须单独拆分出专用的底层子包（在独立子包的 `pkg.yaml` 中显式开启 `low_level: true` 并由根工程显式授权最小能力集），将所有底层布局、内存切分与硬件操作 100% 封闭在该独立子包内部，对外仅向普通业务包导出纯净的高层值类型与标准能力接口（编译器与 `zxc lint` 将对混写与底层类型外泄直接报错阻断）。

---

## 1. 第一性原理破题：剥离裸指针，还原系统编程的五项正交物理能力

### 1.1 为什么 C / Zig 依赖裸指针，而 zray 完全不需要？

C、Zig 与 Rust `unsafe` 之所以能编写操作系统内核、硬件驱动、分配器与内核反应堆，表面上看依赖的是**裸指针 `*T` / `[*]u8` 与任意整数地址强转 `@ptrFromInt` / `@ptrCast`**。

但从第一性原理审视，“裸内存指针”其实是一把粗糙的万能锤——它把 **5 件完全正交的底层物理操作**混在了一个不受控的整数地址里，顺带放进了悬垂指针、重叠别名踩内存、伪造任意地址、驱动无法单测与跨平台 `#ifdef` 泥潭。

只要将这 5 项物理能力正交拆开，用 zray 既有的**“线性/独占值所有权 + 位级数据契约 + 显式 Capability + RX `<Provider>` 编译期静态单态化”**心智模型重新建模，**一行裸指针和 `unsafe` 都不用加，就能由 `genz` 1:1 生成与手写 Zig 完全相同的底层机器码**：

| 底层系统真实物理需求                                                                      | Zig 的传统写法（依赖裸指针与强转）                                                     | zray 无指针心智模型的等价特性（全静态校验）                                                       | `genz` 生成的目标普通 Zig                                                   |
| :---------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------- |
| **1. 原始内存切块、对齐、赋予类型与回收合并**（写 `malloc` / `Slab` / `Buddy` / `Arena`） | `[*]u8` 算偏移 + `@ptrCast` 强转 + 侵入式裸指针空闲链表                                | **线性字节域 `Region`**（借鉴形式化证明微内核 seL4 的 `Untyped` 线性内存能力，切分静态不重叠）    | 零开销切片算术 + `@alignCast` + `@ptrCast`（编译期已证明绝不重叠）          |
| **2. 精确到比特的硬件/协议二进制排布**（页表项、设备寄存器、`io_uring_sqe`）              | `packed struct(u64)` + `u1..u63` 位宽 + `extern struct` + `align(N)`                   | **精确位级布局声明 `layout(packed, BackingUInt)` 与 `layout(extern, align = N)`**                 | 1:1 直出 Zig `packed struct(u64)` 与 `extern struct`                        |
| **3. 物理设备寄存器、DMA 传输与 CPU 特权指令**（写硬件驱动、中断与页表切换）              | `@ptrFromInt(0xFE20_0000)` 变 `*volatile T` + 内联 `asm volatile` 字符串               | **受控硬件能力模块 `Mmio<T>`、线性 `DmaTicket` 扣留凭证与 `sys:arch`**                            | `*volatile T` 字段级单指令读写、硬件屏障与结构化特权内建指令                |
| **4. 操作系统调用、硬件中断入口与内核回调透传**（写 `io_uring` / `kqueue` / 内核陷阱）    | `@intFromPtr(conn)` 塞入 `user_data` 再 `@ptrFromInt` 强转回来；`callconv`             | **代际句柄 `Id<T>.bits`（`u64` 纯值）透传** + **受控 `extern` 导入与硬件入口约定**                | `extern fn` / `export fn ... callconv(...)` + `O(1)` 槽位代际安全校验寻址   |
| **5. 裸机无 OS 启动、自定义分配器接管与跨平台底层实现**                                   | `freestanding` + 运行时 `std.mem.Allocator` 虚表 + 源码内 `if (builtin.os.tag == ...)` | **RX `<Provider capability="allocator">` 编译期静态注入分配器** + **`pkg.yaml` 目标平台静态挂载** | `freestanding` 零 OS 依赖代码，分配器静态单态化内联（消除虚表间接调用开销） |

### 1.2 相比手写 Zig / C / Rust `unsafe` 的三项降维优势

1. **驱动与内核子系统可在普通电脑上零硬件确定性单测**：`sys:mmio`、`sys:dma`、`sys:syscall` 都是标准 zray 能力模块；测试 `.rx` 用一行 `<Provider capability="mmio" with="./fake_nvme_chip" />` 即可在不启动 QEMU、无物理开发板的情况下，对真实驱动源码执行断电故障注入与并发压测。
2. **内存分配器与内核页表可直接形式化证明**：页表项是纯值 `layout(packed, u64)`，物理页帧是线性不重叠的 `Region`，可直接喂给 `zxc verify`（Z3 位向量 / `.px` 伴随证明）静态证明“用户态页表隔离、分配器切块绝不重叠”。
3. **彻底根除反应堆迟到事件（Late CQE）与 DMA 并发踩内存两类最难查的底层崩溃**：内核 `user_data` 传代际句柄 `Id<Conn>.bits` 免疫连接关闭后的悬垂回调；DMA 提交在线性类型层面消费掉 CPU 侧 `Region` 变量，编译期根除硬件传输期的 CPU 误读写。

---

## 2. 强制子包物理隔离架构与编译器防火墙执行细节（前置底座）

在开放任何一项底层原语之前，必须在包管理（`packages/pkgs`）、编译器准入（`packages/compiler`）与代码检查（`packages/lint`）三层同时落地**物理隔离防火墙**，确保底层能力绝不外溢污染业务代码。

### 2.1 推荐的工作区子包物理隔离结构

凡是需要编写较多底层代码的工程，必须拆分为**“纯底层隔离包（`*_sys`） + 纯净高层业务包”**双层结构：

```text
workspace/
├── pkg.yaml                        # 根工程：集中审计并经 grants 显式授予底层子包最小能力
├── packages/
│   ├── order_app/                  # 常规业务包（默认 low_level: false）
│   │   ├── pkg.yaml                # 100% 禁用一切 Low-Level 语法与 sys:* 模块
│   │   └── src/
│   │       ├── checkout.rx
│   │       └── pricing.zx
│   └── storage_engine_sys/         # 独立隔离的底层子包（显式声明 low_level: true）
│       ├── pkg.yaml                # 封闭全部 Region / layout / uring 细节
│       └── src/
│           ├── index.zx            # 仅允许对外导出纯净高层值类型与 capability 接口！
│           ├── slab_allocator.zx
│           └── uring_ring.zx
```

**底层隔离子包 `packages/storage_engine_sys/pkg.yaml` 声明规范：**

```yaml
name: storage_engine_sys
version: 0.1.0
low_level: true
low_level_caps:
    - region
    - layout
    - syscall
exports:
    '.': ./src/index.zx
```

**根工程 `pkg.yaml` 显式授权规范（衔接 `BT-5` 供应链防火墙）：**

```yaml
name: my_workspace
workspace:
    - packages/*
grants:
    - via: [storage_engine_sys]
      low_level_caps: [region, layout, syscall]
```

### 2.2 编译器与 `zxc lint` 四条硬拦截规则（执行细节）

1. **普通包零可见性拦截（`error[low-level-forbidden]`）**：
    - 位置：`packages/compiler/src/zx/modules/` 与前端解析/类型检查器；
    - 规则：当源文件所属包的 `low_level != true`（或未获根工程 `grants` 对应细项授权）时，一旦出现 `Region`、`layout(...)`、`import ... from "sys:*"`、`import extern`、`export extern "interrupt"|"naked"` 或 `target_providers`，立即在编译期报错：
      `low-level feature '...' is forbidden in normal business packages; isolate low-level code in a dedicated 'low_level: true' sub-package`。
2. **公开导出边界防泄漏拦截（`error[low-level-export-leak]`）**：
    - 位置：`packages/compiler/src/zx/analysis/analyzer/module/` 与 `packages/lint/src/policy/`；
    - 规则：`low_level: true` 子包对非 `low_level` 包公开的 `exports` 接口（`Input`、`Output`、公开类型别名、公开 `capability` 参数与返回值）中，**严禁包含 `Region`、`Mmio<T>`、`DmaTicket`、`SharedRegion` 或 `layout(packed | extern)` 硬件结构体**。底层子包必须在边界处将其封装为安全的纯值、不透明 `ref` 资源句柄或高层 `export declare capability` 操作。
3. **禁止同包混写高层业务编排（`error[low-level-mixed-business]`）**：
    - 位置：`packages/lint/src/policy/`；
    - 规则：`low_level: true` 的底层子包内**禁止放置 `*.gateway.rx` 对外业务网关或业务领域 `*.state.zx`**，强制保证底层子包职责单一、短小可审计，与常规业务层物理隔离。
4. **用法文档处强制警示规范（仅限文档处写清警告，不在合法底层代码调用处刷编译 `warning`）**：
    - **明确区分“用法文档警示”与“代码调用点行为”**：在已合法声明 `low_level: true` 并获授权的独立底层子包内部，开发者正常调用上述 Low-Level API 时，**编译器绝不在代码调用处刷任何烦人的 `warning` 噪音**（未开启 `low_level: true` 的普通业务包误用则按规则 1 直接编译报错阻断）；
    - **在所有介绍相关用法的文档处写清楚严格警告**：包括本方案第 3 节各特性用法文档章节、后续写入根目录 `SKILL.md`、`docs/zx_design_doc.md` 以及官网 `packages/website/content/` 四语种参考手册的所有相关用法说明处，均必须醒目写出警告——**明确告知这是 Low-Level 底层系统 API，不适用于一般业务场景（普通业务也不应该使用），仅当确需直接对接底层时谨慎使用；若工程需要编写较多 Low-Level 代码，必须拆出独立的子包与非 Low-Level 常规业务代码进行物理隔离**。

---

## 3. 五大核心底层特性规范、用法警示与编译器执行细节

---

### 3.1 特性一：线性字节域 `Region`（支撑无指针实现 `malloc` / `Slab` / `Buddy` / `Arena`）

> [!WARNING]
> **Low-Level API 严格警告（`Region` 线性原始内存域）**
> `Region` 直接操纵未初始化的底层物理/虚拟连续字节区间，**完全不适用于常规业务开发，一般业务代码严禁使用**（常规集合与缓冲请使用安全的 `T[]`、`Array.withCapacity`、`FixedArray<T, N>` 或 `T[Domain]`）。仅在实现自定义底层内存分配器、零拷贝内核缓冲池或裸机物理页帧管理器时谨慎使用；如需编写此类代码，**必须将其单独放入独立的 `low_level: true` 子包中，与非 Low-Level 业务代码严格物理隔离**。

#### （1）语言语义与完整 API

将现有的只读 `PageRegion` 升级并泛化为**严格线性类型（Linear Type）`Region`**：

- **严格线性所有权（比仿射类型更严格）**：
    - `Region` 不可 `copy(r)`，不可赋给多个变量，也**不可在作用域结束或 `throw` 错误早退路径上被静默丢弃**（若未消费直接离开作用域，编译器报 `error[linear-region-leak]: linear memory region '...' must be consumed, merged, returned, or explicitly released`）。
- **核心操作签名**：
    - **获取与释放根内存**：经 `sys:page` 能力模块 `page.alloc(byte_len)` -> `Region`（页对齐）、`page.free(region)` -> `void`；裸机模式下由引导信息提供物理内存 `Region`；
    - **无重叠线性切分**：`const [left, right] = region.split(offset)` —— 消费 `region`（要求 `offset <= region.byte_length`），返回两块在物理地址上**静态保证 100% 不重叠**的新 `Region`；
    - **硬件对齐切分**：`const [prefix_pad, aligned] = region.alignTo(align_const)` —— `align_const` 为编译期 2 的幂常量（如 `16`、`64`、`4096`），消费 `region`，切出前导对齐垫片与满足对齐保证的 `aligned: Region`；
    - **紧邻合并（Buddy / 空闲链表合并核心）**：`const res = Region.tryMerge(first, second)` —— 消费两块 `Region`，返回标签联合 `MergeResult.Merged(combined_region) | Disjoint([first, second])`（底层仅校验 `first.base + first.len == second.base`，地址紧邻则无损合成为单块大 `Region`）；若逻辑已静态确定紧邻可调用 `Region.mergeAdjacent(first, second)`（不紧邻则 trap）；
    - **赋予类型（Carve）与回收（Reclaim）**：
        - `const [typed_slice, rest] = region.carve(count)`（目标类型由左侧 `const slice: AlignedSlice<T, A>` 推导）：**静态约束 `T` 必须是纯位安全类型 `BitSafe`**（固定宽度标量、`layout(extern)` 或 `layout(packed)`，**严禁对含 `string`/`T[]`/`Map`/`ref` 的高层托管结构体执行 `carve`**），校验 `region` 对齐度 `>= A` 且字节数 `>= count * T.byte_size`，消费对应区间返回独占可写的 `AlignedSlice<T, A>` 与剩余 `rest: Region`；
        - `const reclaimed: Region = Region.reclaim(typed_slice)`：消费满足唯一所有权（无存活借用视图）的 `AlignedSlice<T, A>`，将其无拷贝还原为原始 `Region` 归还空闲池。

#### （2）代码示例：在底层隔离包中用纯 ZX 编写无指针 Bump / Slab 分配步

```zx
export type BumpPool = {
    free_space: Region,
    wasted_padding: Region[]
}

export type Input = {
    pool: BumpPool,
    word_count: u64
}

export type Output = {
    pool: BumpPool,
    block?: AlignedSlice<u64, 64>
}

export default function (in: Input): Output {
    const [pad, aligned] = in.pool.free_space.alignTo(64)
    const needed = in.word_count * u64.byte_size

    if (aligned.byte_length < needed) {
        const whole = Region.mergeAdjacent(pad, aligned)

        return {
            pool: { ...in.pool, free_space: whole },
            block: null
        }
    }

    const [slice, remain] = aligned.carve(in.word_count)
    const kept_pads = match {
        pad.byte_length.is_zero => {
            pad.discardEmpty()
            return {
                pool: { free_space: remain, wasted_padding: in.pool.wasted_padding },
                block: slice
            }
        },
        _ => in.pool.wasted_padding.push(pad).value
    }

    return {
        pool: { free_space: remain, wasted_padding: kept_pads },
        block: slice
    }
}
```

#### （3）编译器与 `genz` 执行细节

- **`core` 类型与表达式表**：在 `packages/core/src/type_table/` 新增 `TypeKind.Region`（附编译期已知最小对齐幂次 `min_align_log2: u8`）；在 `expression_table` 新增 `SystemOpKind.RegionSplit`、`RegionAlignTo`、`RegionTryMerge`、`RegionMergeAdjacent`、`RegionCarve`、`RegionReclaim`、`RegionDiscardEmpty`。
- **前端线性流敏感检查器（`packages/compiler/src/zx/ownership/`）**：复用现有 `Task` 单次消费状态机并升级“禁止隐式丢弃”分支——在 `if`/`match`/`loop` 各分支汇合点校验每个 `Region` 绑定状态必须同为 `Consumed`（包括 `try` / `throw` 早退边，若在 `Region` 存活期发生 `throw`，必须先经恢复路径归还或放入持久状态槽，否则编译期直接报泄漏点行号）。
- **`BitSafe` 类型判定谓词**：在 `packages/compiler/src/zx/analysis/` 实现纯递归结构判定 `isBitSafe(type_id)`，拒绝任何含切片、字符串、字典、可选引用指针或非显式布局复合类型的 `carve`。
- **`genz` 降级表示**：`Region` 在生成 Zig 中表示为零堆开销的 `extern struct { ptr: [*]u8, len: usize }`（16 字节，两个寄存器直传！）；`carve` 结构化生成 `@as([*]align(A) T, @ptrCast(@alignCast(r.ptr)))[0..count]`，在 `Debug` / `ReleaseSafe` 且开启 `ZXC_RT_SCRUB=1` 时自动对 `carve` 与 `reclaim` 区间填充 `0xAA`/`0xDD` 毒化字节辅助排错，`ReleaseFast` 下为 **0 条额外开销指令**。

---

### 3.2 特性二：精确位级二进制布局 `layout(packed)` 与 `layout(extern)`

> [!WARNING]
> **Low-Level API 严格警告（`layout(packed | extern)` 二进制硬件布局）**
> `layout(packed)` 与 `layout(extern)` 会锁死结构体的物理字节/比特偏移并禁用编译器的自动字段重排与列式（SoA）优化，**绝不适用于一般业务数据建模，常规业务代码严禁使用**（普通业务请直接使用标准 `export type` 对象与 JSON/二进制编解码标准库）。仅在精确映射硬件寄存器、CPU 页表项、操作系统内核 ABI 结构体或零拷贝线速网络帧头时谨慎使用，且**必须封装在独立的 `low_level: true` 子包内与业务包物理隔离**。

#### （1）语法规范与静态校验

1. **精确位域结构体 `export layout(packed, BackingUInt) type Name = { ... }`**：
    - `BackingUInt` 必须显式指定为 `u8`、`u16`、`u32` 或 `u64`；
    - **局部开放精确比特位宽类型**：**仅在 `layout(packed, ...)` 字段声明位置**允许使用 `u1`..`u63`（及有符号 `i2`..`i63`）与 `bool`（固定占 `1` bit）、或总位宽已知的嵌套 `layout(packed)` / 定长整数枚举；严禁 `u1`..`u63` 泄漏作为普通局部变量或普通结构体字段类型（保持通用 ZX 仅 11 种基础标量的极简心智！）；
    - **总比特数严格守恒校验（零隐式填充）**：所有字段比特宽度之和**必须精确等于 `BackingUInt.bit_width`**。若总和为 `61` bit 而声明为 `u64`，编译器直接报错：
      `packed layout 'PageTableEntry' sums to 61 bits, expected exactly 64 bits for backing type 'u64'; add an explicit 'reserved: u3' field`；
    - **纯值位重解释内建属性**：所有 `layout(packed, U)` 值自动拥有 `.bits`（返回 `U`）及静态构造 `Name.fromBits(raw: U)`（当含枚举字段且枚举未覆盖满全部位模式时提供 `Name.tryFromBits(raw: U) -> Name?`）。
2. **C / 内核固定字节布局 `export layout(extern) type Name = { ... }`（可选 `align = N`）**：
    - 遵循目标平台 C ABI 字节偏移与对齐规则（`align = N` 支持 2 的幂显式对齐，如 `layout(extern, align = 64)` 用于 `io_uring` 缓存行隔离或硬件描述符表）；
    - 字段类型仅限：固定位宽标量（除 `string` 与无显式 backing 的普通 `enum` 外）、`FixedArray<T, N>`、嵌套 `layout(extern)` / `layout(packed)`，以及系统地址描述符 `OpaqueAddr`（64 位架构等同指针宽无符号地址值，不可直接解引用）。

#### （2）代码示例：x86-64 / ARM64 硬件四级页表项定义（零移位魔数）

```zx
export layout(packed, u64) type PageTableEntry = {
    present: bool,
    writable: bool,
    user_accessible: bool,
    write_through: bool,
    cache_disable: bool,
    accessed: bool,
    dirty: bool,
    huge_page: bool,
    global: bool,
    os_meta: u3,
    phys_frame_number: u40,
    reserved_zero: u11,
    no_execute: bool
}

export type Input = {
    raw_pte: u64,
    next_pfn: u64
}

export type Output = u64

export default function (in: Input): Output {
    const pte = PageTableEntry.fromBits(in.raw_pte)

    if (!pte.present) {
        return 0
    }

    const updated: PageTableEntry = {
        ...pte,
        phys_frame_number: in.next_pfn.trunc_u40,
        dirty: false
    }

    return updated.bits
}
```

#### （3）编译器、`genz` 与形式化验证执行细节

- **`core/type_table` 结构化扩展（消除旧字符串标签拼接）**：顺应 `DX-14(3)` 与 `SH-5.1` 规划，在 `TypeTable` 中正式新增结构化列 `layout_kind: LayoutKind`（`Auto` / `Extern` / `Packed`）、`backing_scalar: ScalarKind`、`explicit_align: u16` 与 `field_bit_widths: u8[]`，彻底废弃用标签字符串拼接 `"extern:c:...|align:..."` 的临时做法，并统一馈入 `BT-26` `LayoutAbiTable`。
- **`genz` 1:1 结构化降级**：`layout(packed, u64)` 直接构造 Zig AST `packed struct(u64) { ... }`（按从低有效位 LSB 到高有效位 MSB 的声明顺序输出 `u1`..`u63` 字段），`.bits` 与 `.fromBits` 直降为 `@as(u64, @bitCast(v))` 与 `@as(Pte, @bitCast(raw))`；`layout(extern, align = N)` 构造 `extern struct` 及字段/类型 `align(N)` 修饰符。
- **`zxc verify` SMT 位向量直连**：在 `packages/compiler/src/verification/` 中，将 `layout(packed, u64)` 直接精确编码为 SMT-LIB2 `(_ BitVec 64)` 的 `concat` 与 `((_ extract hi lo) x)`，使页表权限掩码、网络协议头位域与硬件寄存器操作获得 **100% 比特级精确形式化验证能力**。

---

### 3.3 特性三：受控硬件能力模块 `sys:mmio`、`sys:dma` 与 `sys:arch`（支撑硬件驱动与内核特权控制）

> [!WARNING]
> **Low-Level API 严格警告（`sys:mmio` / `sys:dma` / `sys:arch` 硬件与特权指令）**
> 这组能力会直接触发物理总线寄存器读写、DMA 控制器物理内存传输及 CPU 特权控制寄存器变更，写错一个比特就可能导致硬件挂死或系统崩溃——**绝对不适用于任何常规应用与业务开发，普通业务包严禁导入**。仅在编写裸机/内核硬件驱动程序或操作系统体系结构层时谨慎使用，且**必须严格封闭在单独的 `low_level: true` 驱动/内核子包中与上层逻辑物理隔离**。

#### （1）三大硬件能力模块精确设计

1. **`sys:mmio`（字段级 Volatile 内存映射寄存器能力）**：
    - 句柄类型：`Mmio<RegBlock>`（要求 `RegBlock` 必须为 `layout(extern)` 或 `layout(packed)`）；
    - 获取：`mmio.map(phys_base, byte_len)`（仅根内核/驱动初始化入口凭 `mmio` 授权调用，校验 `byte_len >= RegBlock.byte_size` 与自然对齐）；
    - **字段级精准 Volatile 读写（避开硬件 RC/W1C 寄存器误读大坑）**：
        - 很多硬件状态寄存器“读一次就会自动清零中断标志（Read-to-Clear）”，绝不能把整个 `UartRegs` 结构体全读出来改完再写回！
        - 因此提供**静态字段名/数组槽位定向读写**（编译期校验字段名存在且对齐合法，类似现有 `.pick("...")` 静态字符串字面量机制）：
            - `mmio.read(regs, "status")` -> 单指令读取 `&base.status`（`*volatile StatusReg`）；
            - `mmio.write(regs, "data", byte_val)` -> 单指令写入 `&base.data`；
            - `mmio.modify(regs, "control", ctrl => { ...ctrl, tx_enable: true })` -> 仅对 `control` 这一个 32 位寄存器做一次 `volatile` 读、纯函数改位、一次 `volatile` 写！
2. **`sys:dma`（防硬件数据竞争的线性缓冲区扣留协议）**：
    - 提交给硬件：`const ticket: DmaTicket = dma.submitToDevice(buf_region, direction)` —— **在线性类型层面当场消费掉 `buf_region`**，自动插入平台所需的数据缓存刷写/内存屏障（如 `Release` fence），返回包含设备可见物理/IOVA 地址 `.device_addr` 与 `.byte_length` 的线性凭证 `DmaTicket`；
    - **编译期防竞争效果**：在硬件中断确认传输完成之前，CPU 代码手中根本没有 `buf_region` 绑定，从语法和所有权根源上 **100% 杜绝“DMA 传输未完 CPU 就读写同一块缓冲区”**；
    - 硬件完成后收回：`const completed_region: Region = dma.reclaimFromDevice(ticket)` —— 消费 `ticket`，插入 `Acquire` 屏障，把内存完整读写权交还给 ZX。
3. **`sys:arch`（零内联汇编字符串的结构化 CPU 特权原语）**：
    - 严守 `P5`（禁在源码里拼 `asm("...")` 原始文本模板），将操作系统内核必需的体系结构特权动作收敛为强类型能力操作：
        - 内存与指令同步屏障：`arch.memoryBarrier(BarrierKind.DataSync | InstructionSync)`；
        - 地址空间与页表：`arch.readPageTableRoot()`、`arch.writePageTableRoot(phys_addr)`、`arch.invalidateTlbAddress(virt_addr)`、`arch.invalidateTlbAll()`；
        - 中断与处理器休眠：`arch.disableInterrupts(): IrqSavedState`、`arch.restoreInterrupts(saved)`、`arch.waitForInterrupt()`、`arch.halt()`；
        - 处理器特权寄存器与端口（按目标架构编译期静态校验）：x86 `arch.portIn8/16/32(port)`、`arch.portOut8/16/32(port, val)`、`arch.readMsr(id)`/`arch.writeMsr(id, val)`；ARM64 系统寄存器枚举化读写 `arch.readSysReg(ArmSysReg.ElrEl1)`。

#### （2）编译器、`genz` 与无硬件仿真单测执行细节

- **`genz` 降级**：`mmio.read(h, "status")` 直接发射 Zig AST：`@as(*volatile FieldType, &h.ptr.status).*`（单条 `ldr` / `mov` 机器指令，零包装函数开销）；`sys:arch` 映射到 `genz` 内部枚举化的结构化目标内建节点（不做任意用户输入字符串透传）。
- **RX `<Provider>` 硬件替身测试闭环**：因为 `sys:mmio` 与 `sys:dma` 均以 `export declare capability` 建模，测试套件提供 `"std:test/mmio_ram"`，在测试 `.rx` 中通过 `<Provider capability="mmio" with="std:test/mmio_ram" />` 将全部寄存器读写静态单态化重定向到内存模拟芯片状态机，在普通 CI 容器内实现 100% 确定性的硬件驱动回归测试。

---

### 3.4 特性四：受控 `extern` 导入、硬件入口约定与 `Id<T>.bits` 内核令牌（支撑 `io_uring` / `kqueue` 与中断向量）

> [!WARNING]
> **Low-Level API 严格警告（`extern` 原生 ABI 导入/硬件入口与系统调用）**
> 直接调用操作系统内核系统调用、外部无头文件 C 符号或声明硬件中断入口会跨越 zray 编译器对外部二进制代码的静态分析边界，**不适用于一般业务开发，常规业务必须使用跨平台标准库 `std:fs` / `std:http` / `std:process` / `*.gateway.rx`**。仅在封装操作系统原语、构建 `io_uring`/`kqueue` 反应堆或编写内核陷阱/中断向量表时谨慎使用，且**必须隔离在单独的 `low_level: true` 子包内**。

#### （1）完整规范设计

1. **受控 `import extern` 与 `sys:syscall`（落定 `M3` 后置方案 A）**：
    - 在 `low_level: true` 且获 `extern_abi` / `syscall` 授权的子包内，支持声明外部 C / OS ABI 函数导入：
        ```zx
        import extern "c" {
            function kevent64(
                kq: i32,
                changelist: IoSpan<Kevent64>,
                nchanges: i32,
                eventlist: mut IoSpan<Kevent64>,
                nevents: i32,
                flags: u32,
                timeout?: Timespec
            ): i32
        }
        ```
    - **`IoSpan<T>` 只读/可写连续跨界借用描述符**：要求 `T` 为 `BitSafe`，在单次 `extern` 调用期间由编译器唯一性检查器锁定底层切片（禁止调用期间别名重分配）；在 `io_uring` 异步提交场景下，缓冲区必须按 §3.3 的线性 `Region` / `IoTicket` 扣留直至 CQE 完成归还，从编译期封死“异步 `io_uring` 读写未完成时切片已被 `Arena` 回卷复用”的经典灾难！
    - Linux 免 libc 系统调用直通：`sys:syscall` 提供 `syscall0..syscall6(nr: u64, ...)`，直降为 Zig `std.os.linux.syscall*` 寄存器软中断指令。
2. **硬件中断与裸机入口调用约定扩展**：
    - 在既有 `export extern "c"` 基础上，为 `low_level: true` 内核子包扩展入口约定与链接段控制：
        - `export extern "interrupt" fn timerIrq(mut frame: TrapFrame): void`
        - `export extern "sysv" section(".text.boot") fn kernelBoot(boot_info: BootHeader): noreturn`
    - 编译器静态校验签名满足目标架构中断 ABI，由 `genz` 生成对应 `callconv` 与 `linksection("...")` 结构化 Zig 函数声明。
3. **代际句柄 `Id<Tag>.bits` 零指针内核 `user_data` 透传**：
    - 联动 [zx_indexed_field_and_for_kernel_plan.md](zx_indexed_field_and_for_kernel_plan.md) `FD-3` 的 64 位 `Id<Tag>`（`32-bit slot + 32-bit NonZero generation`）：
    - 提供 `id.bits`（`u64`）与 `Id.fromBits(raw: u64)`（`Id<Tag>?`）：向 `io_uring_sqe.user_data`、`epoll_data.u64` 或 `kevent64_s.udata` 写入 `conn_id.bits`；完成队列弹出 CQE 时用 `Id.fromBits(cqe.user_data)` 还原并查 `conns[id]`。若连接已在等待期间因超时被关闭甚至槽位已被新连接复用，代际号校验 `O(1)` 失配并返回 `null` 静默忽略迟到事件，**彻底根除 C/Zig 网络反应堆中最臭名昭著的 Use-After-Free 野指针崩溃**。

---

### 3.5 特性五：`<Provider capability="allocator">` 编译期静态分配器注入、`pkg.yaml` 平台静态挂载与 `--freestanding`

> [!WARNING]
> **Low-Level API 严格警告（自定义底层分配器接管、目标平台底层挂载与裸机编译）**
> 替换子树底层内存分配器、配置操作系统分平台底层实现与开启 `--freestanding` 裸机编译属于系统底座级装配能力，**常规业务开发严禁使用**（普通应用由 `genz` 自动选择最优请求/循环内存池并严格保持全仓平台无关）。仅在内核裸机开发、标准库底层跨平台封装或极端定制内存池隔离包中使用，且**底层实现必须物理隔离在独立的 `low_level: true` 子包内**。

#### （1）三大装配机制执行细节

1. **RX `<Provider capability="allocator" with="./my_allocator" />` 编译期零虚表注入**：
    - 定义标准内置能力契约 `Allocator`（`alloc(size, align) -> Region?`、`resize`、`free(region)`）；
    - 在 RX 中对任意模块子树包裹 `<Provider capability="allocator" with="my_alloc_sys/slab" />` 时，`packages/compiler/src/rx/analysis/context/plan_cap_clones.zx` 克隆该子树的编译实例，并通知 `genz` 将原本传入默认宿主 `std.mem.Allocator` 的内存分配点**直接静态单态化绑定到 `my_alloc_sys/slab`**；
    - **双重收益**：① 在应用/引擎的高频局部子树中消除 `std.mem.Allocator` 函数指针虚表间接调用开销；② 在 `--freestanding` 裸机操作系统内核中，一旦根 `kernel.entry.rx` 挂载了用 `Region` 编写的内核物理页/Slab 分配器，**内核其余纯逻辑模块就能无缝使用 ZX 原生 `T[]`、`string`、`Map`、`State` 与 `T[Domain]`**！
2. **零 `#ifdef` 的 `pkg.yaml` 目标平台编译期静态路由（`target_providers`）**：
    - 为同时满足“对外 `std:*` 与全部 `.zx` 业务源码 100% 禁止平台分支（`P7`）”与“底层反应堆/内核架构层也能 100% 用纯 zray 编写”，把平台差异严格关进 **`low_level: true` 子包的 `pkg.yaml` 静态装配表**：
        ```yaml
        name: reactor_sys
        version: 0.1.0
        low_level: true
        low_level_caps: [region, layout, syscall, extern_abi]
        target_providers:
            poller_backend:
                linux: ./src/uring_poller
                macos: ./src/kqueue_poller
                windows: ./src/iocp_poller
        ```
    - `packages/pkgs` 与 `compiler` 在加载该底层子包时，按当前 `--target` 三元组静态选定唯一匹配的实现模块做编译期绑定（未被选中的平台模块仍可由 `zxc check --all-targets` 一次性做全平台语法与类型静态检查！），**彻底消灭 `.zx` 函数体内的 `#ifdef` / `if (os == ...)` 分支污染**。
3. **`zxc build --freestanding` 裸机/内核构建链路**：
    - `packages/cli/src/arguments/` 与 `packages/compiler/src/backends/zig/` 新增 `--freestanding`、`--linker-script <path.ld>` 与 `--no-entry-wrapper` 选项；
    - 开启后，`genz` 不发射依赖宿主 OS 的 `main` / `std.Io` / POSIX 信号与线程初始化外壳，强制检查所有可达内存分配路径均已由根 `<Provider capability="allocator">` 静态覆盖（若存在未绑定分配器的堆分配且未挂载自定义分配器，编译期直接报错指明调用链），并向底层 Zig 链接器结构化传递 `-freestanding` 与 `-T <path.ld>` 生成裸机内核映像。

---

## 4. 分阶段执行计划（`SYS-0..8`，后置排期、严守隔离与实测验证）

> **排期定位**：整体排在后面（后置于全栈自举 `FS-5`、`MVS-0..7`、编译提速/内存削峰 `RSS-1..2` / `BS-1..6` 主线稳定之后，可与 `FD-0..8` 协同推进——其中 `SYS-5` 的代际句柄内核透传直接复用 `FD-3` 的 8B `Id<Tag>`，`SYS-3` 的位级布局直接复用 `BT-26` `LayoutAbiTable`）。

### `SYS-0`：四大底层场景手写降级原型与手写 Zig 对标验证（零编译器改动）

- **内容**：在隔离实验目录构建 4 个最小闭环原型并与等价手写原生 Zig 逐项隔离实测对比（汇编指令、吞吐延迟、二进制体积）：
    1. 基于线性 `Region` split/merge/carve 的 `Arena` + `Slab` 分配器 vs `packages/core/src/memory/arena.zig`；
    2. 基于 `layout(extern)` + `Atomic` + `Id<Conn>.bits` 的 `kqueue`（macOS）/`io_uring`（Linux）回环反应堆 vs 手写 Zig 反应堆；
    3. 基于 `layout(packed, u64)` + `*volatile` 字段级 `Mmio` 的虚拟串口/NVMe 队列驱动及内存替身测试；
    4. `aarch64-freestanding-none` / `x86_64-freestanding-none` 最小裸机启动 + 四级页表映射内核映像（QEMU 串口打印启动成功验证）。
- **验收标准（Go/No-Go）**：生成的机器码热路径与手写 Zig 对齐（性能误差 `<= 3%`），迟到事件野指针注入与 DMA 并发读写注入在类型/代际层面 100% 拦截。

### `SYS-1`：`low_level: true` 独立子包物理隔离防火墙、根清单 `grants` 与 `zxc lint` 硬阻断

- **涉及包**：`packages/pkgs/src/metadata/`、`packages/compiler/src/zx/modules/`、`packages/lint/src/policy/`、`packages/test/tests/package_manifest/`。
- **执行细节**：解析 `pkg.yaml` `low_level` 与 `low_level_caps` 及根清单 `grants`；落地 `error[low-level-forbidden]`（普通包零可见）、`error[low-level-export-leak]`（禁止向非 `low_level` 包导出底层类型）与 `error[low-level-mixed-business]`（禁止底层子包混写业务网关/业务 State），补齐越权调用与跨包泄漏负向单测。

### `SYS-2`：线性字节域 `Region`、严格防泄漏所有权检查器与 `BitSafe` `carve`/`reclaim`

- **涉及包**：`packages/core/src/{type_table,expression_table}`、`packages/compiler/src/zx/{analysis,ownership}`、`packages/genz/src/analysis/`。
- **执行细节**：落地 `TypeKind.Region`、全路径（含 `throw` 早退边）严格线性必消费检查、`isBitSafe` 递归校验、`split`/`alignTo`/`tryMerge`/`mergeAdjacent`/`carve`/`reclaim` 结构化 Zig AST 降级及 `ZXC_RT_SCRUB=1` 调试投毒校验。

### `SYS-3`：`layout(packed, BackingUInt)`（含内部 `u1..u63` 比特守恒校验）、`layout(extern, align = N)` 与 SMT 位向量验证

- **涉及包**：`packages/core/src/type_table/`、`packages/compiler/src/zx/{frontend,analysis,ir}`、`packages/compiler/src/verification/`、`packages/genz/`、`packages/lint/`。
- **执行细节**：将布局元数据正式结构化进 `TypeTable` 与 `LayoutAbiTable`（彻底清除字符串拼接布局标签）；仅在 `packed` 字段内放行 `u1..u63` 并强制校验总比特数精确等于 `BackingUInt`；直降 Zig `packed struct(U)` / `extern struct`；打通 `zxc verify` SMT-LIB2 `BitVec` 精确位域证明。

### `SYS-4`：受控硬件能力模块 `sys:mmio`（字段级 `*volatile`）、`sys:dma`（线性 `DmaTicket`）与 `sys:arch` + 内存硬件替身

- **涉及包**：`packages/compiler/src/zx/analysis/capability/`、`packages/genz/src/analysis/`、`packages/std/src/test/`。
- **执行细节**：实现字段级单指令 `*volatile` 读写避免 RC 寄存器误清零、线性消费 `Region` 的 `DmaTicket` 硬件屏障协议、结构化零字符串模板的 `sys:arch` 特权原语，并提供 `"std:test/mmio_ram"` / `"std:test/dma_loopback"` 验证无硬件驱动单测闭环。

### `SYS-5`：受控 `import extern`、`sys:syscall`、硬件中断/链接段入口与 `Id<Tag>.bits` 内核令牌 + `stage0` 晋升

- **涉及包**：`packages/compiler/src/zx/{frontend,analysis}`、`packages/genz/src/analysis/host/`、`packages/core/`。
- **执行细节**：落地 `IoSpan<T>` / `mut IoSpan<T>` 跨界借用锁定、`import extern "c"`、`sys:syscall`、`export extern "interrupt"|"sysv"` + `section(...)` 结构化函数属性以及 `Id<Tag>.bits` / `Id.fromBits`；清缓存完成三阶段自编译 `stage0 -> stage1 -> stage2 -> stage3` 逐字节一致验证并晋升新 `stage0`。

### `SYS-6`：`<Provider capability="allocator">` 编译期零虚表注入、`pkg.yaml` `target_providers` 与 `--freestanding` 裸机链路

- **涉及包**：`packages/pkgs/`、`packages/compiler/src/rx/analysis/context/`、`packages/compiler/src/backends/zig/`、`packages/genz/`、`packages/cli/`。
- **执行细节**：打通静态单态化分配器替换（消除 `std.mem.Allocator` 虚表并在 `--freestanding` 下强制校验全路径分配器覆盖）、`low_level: true` 包内 `target_providers` 按编译目标静态挂载与 `zxc check --all-targets` 全平台静态同检、以及 `--freestanding --linker-script` 裸机映像生成。

### `SYS-7`：终局零手写 Zig 实战收割——独立 `low_level` 子包纯 zray 接管 `arena.zig` 与全平台网关内核反应堆

- **涉及包**：新建独立底层隔离子包替代 `packages/core/src/memory/arena.zig` 与 `packages/std/src/gateway/` 剩余 4,272 行 OS 内核反应堆（`kqueue` / `io_uring` / `epoll` / `IOCP`）及 `packages/napi/src/api.zig`。
- **验收标准**：严格遵循独立 `low_level: true` 子包物理隔离规范，对外 `packages/std` 保持 100% 纯净无底层类型泄漏；空载隔离实测分配器与 HTTP/WS/MQTT 网关吞吐、P99 延迟与峰值 RSS 达到原手写 Zig 实现的 **`>= 97%`**（误差 `<= 3%`），随后物理 `git rm` 最后保留的手写 `.zig` 底座文件。

### `SYS-8`：微内核/驱动端到端示范、`zxc verify` 页表隔离证明与全套警示文档同步

- **涉及包**：`packages/test/`（新增 `freestanding` 微内核页表 + VirtIO/串口驱动 QEMU 自动化测试与 `<Provider>` 纯内存驱动故障注入测试）、根目录 `SKILL.md`、`docs/zx_design_doc.md`、`rules/代码规范.md` 与 `packages/website/content/` 四语种文档。
- **用法文档处强制警示验收**：核实 `SKILL.md`、`docs/zx_design_doc.md`、`rules/代码规范.md` 与四语种官网中**每一处介绍相关 Low-Level API 用法的文档位置**均醒目写清警告（告知这是 Low-Level API，不适用于一般业务场景也不应该用于普通业务，仅限直接对接底层时谨慎使用，且编写较多底层代码时必须通过独立 `low_level: true` 子包与非 Low-Level 业务代码物理隔离；同时确保合法底层子包代码调用处零冗余编译 `warning` 噪音），全部文档代码通过 `DX-5` 编译防漂移校验。
