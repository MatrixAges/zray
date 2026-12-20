# `FS-2` 系统级内存/原子、C-ABI 导出与类型化 Zig 标准库绑定设计方案

> 状态：设计定稿，`FS-2a`、`FS-2b`、`FS-2c`、`FS-2d` 全部完成并晋升 `stage0`（解锁 `FS-3` 与 `FS-5`）。
> 目标：在不引入 `genz` 1:1 透传、模板拼接、`RawCode` 或越界逃生口的前提下，将剩余阻断 `FS-1` / `FS-3` / `FS-4` / `FS-5` 的原语收口为 zray 正式语言特性与最小受控绑定，并在每阶段完成三阶段不动点晋升新 `stage0`。

## 分期总览与解锁目标

| 子阶段  | 正式能力                                                                                                                               | 依赖                | 解锁目标                                                                                  |
| ------- | -------------------------------------------------------------------------------------------------------------------------------------- | ------------------- | ----------------------------------------------------------------------------------------- |
| `FS-2a` | 纯值级原语：`u32.toF32Bits`、`u64.toF64Bits`、`std/src/` 限定 `u8[].unsafeUtf8String`、`string`/`u8[]` `.sameStorage(b)`               | `S2/S3`、`SJ-1..3`  | `FS-1` 100% 清零（`float.zig` / `integer.zig` / `string.zig` / `bytes` / `encoding.zig`） |
| `FS-2b` | 系统级内存与原子语言特性：`Atomic<T>`、`MemoryOrder`、`AlignedSlice<T, A>` / `PageRegion`、`spinLoopHint`                              | `FS-2a`             | `FS-4` 轨 1（`packages/core/src/{utf8,memory/arena,parallel}.zig`）                       |
| `FS-2c` | C-ABI 导出声明：`export extern "c"` 语法、C-ABI 布局/类型校验与 `ref` 句柄契约                                                         | `FS-2a`、`S3` `ref` | `FS-4` 轨 2（`packages/napi/src/*.zig`）                                                  |
| `FS-2d` | 特权类型化 Zig 标准库绑定（`std.Io` / `std.posix` / `std.http` / `std.crypto` / `std.compress` / `std.process`）+ Tier-2 `stage0` 晋升 | `FS-2b`、`FS-2c`    | `FS-3`（`packages/std` OS/IO/HTTP/Crypto）与 `FS-5`（构建自举）                           |

## 架构红线

- 全部新语义必须走完整链路：前端语法/投影 -> 类型与能力校验 -> 规范化 IR（`expression_table` / `type_table` / `error_effects` / `ownership`）-> `genz` 结构化 AST/原语输出（零 `RawCode`、零模板拼接）。
- 严格区分**纯值原语**、**受限内部原语**与**系统能力绑定**：面向应用开发者的 `packages/std` 仍严禁导出 `mutable_opaque` 或原子并发原语。
- `FS-2b`–`FS-2d` 与 `FS-2a` 一致：每期配齐正反例测试套件，独立隔离测确认冷态耗时/峰值 RSS/体积无回退，经三阶段不动点晋升新 `stage0`。

---

## `FS-2a`：纯值级原语（解锁 `FS-1`）

### 1. 位级浮点重解释：`u32.toF32Bits: f32` / `u64.toF64Bits: f64`

- **语义**：与既有 `f32.bits: u32` / `f64.bits: u64`（`UnaryOperator.FloatBits`）对称的纯值、无分配、无副作用、不抛出错误操作。
- **类型校验**：
    - `toF32Bits` 仅接受 `u32`，返回 `f32`；其余标量（含 `bool`/`u8`/`u16`/`u64`/`i32`/`i64`/`f32`/`f64`）报 `type_mismatch`。
    - `toF64Bits` 仅接受 `u64`，返回 `f64`；其余标量报 `type_mismatch`。
- **IR**：`UnaryOperator.IntBitsToFloat`（编码值 `42`），规范化规则校验 `4 -> 8` 与 `5 -> 9`。
- **后端**：`genz` 结构化生成 `@bitCast` 目标浮点类型。

### 2. 受限 UTF-8 视图转换：`u8[].unsafeUtf8String: string`

- **语义**：零拷贝将已由调用方验证为合法 UTF-8 的字节切片视为 `string`，无分配、无错误。
- **访问边界**：复用既有 `std:encoding.trustValidatedUtf8Slice` 相同的 `std/src/` 路径限制策略（路径归一化 `/` 后须以 `std/src/` 开头或包含 `/std/src/`，且不得包含 `/../`）；非 `std/src/` 源码调用一律报 `capability` 错误（`"u8[].unsafeUtf8String is internal to std/src/"`）。
- **类型校验**：仅接受 `u8[]`（`Kind.List` 且元素类型为 `u8`）；其余序列（含 `string` 与非字节列表）报 `type_mismatch`。
- **IR**：`UnaryOperator.BytesToString`（编码值 `43`），规范化规则校验 `Kind.List && elem == u8 -> string`。
- **后端**：`genz` 结构化将 `u8[]` 视图转为 `string`（保留静态长度与 `zx.Slice(u8)` 增长包装兼容性）。

### 3. 存储同源判定：`a.sameStorage(b): bool`

- **语义**：判定两个同类型切片（`string` 与 `string`，或 `u8[]` 与 `u8[]`）是否指向同一底层指针与长度，纯只读、零拷贝、无副作用、不抛出错误。
- **类型校验**：
    - 接收者仅限 `string` 或 `u8[]`。
    - 参数个数必须严格为 `1`，且参数类型必须与接收者精确一致（禁止 `u8[].sameStorage(string)` 隐式强转）。
- **IR**：`BinaryOperator.SameStorage`（编码值 `30`），规范化规则校验 `left == right && (left == string || left == u8[]) && result == bool`。
- **后端**：`genz` 结构化生成 `Mode.SameStorage` 比较（`ptr == other.ptr and len == other.len`）。
- **旁路保护**：`hardware/construction/lower/binary.zx`、`verification/scalar/family.zx` 与 `constants/scalar/binary.zx` 显式拒绝 `SameStorage`，防止落入默认比较或整数折叠分支。

---

## `FS-2b`：系统级内存与原子语言特性（解锁 `FS-4` 轨 1）

目标：替换 `packages/core/src/{utf8,memory/arena,parallel}.zig` 所需的底层原语，并消除存量 `memory.*` 越界写法。

1. **`MemoryOrder` 与 `Atomic<T>` 泛型类型**
    - 语言内置枚举 `MemoryOrder`（`Unordered` / `Monotonic` / `Acquire` / `Release` / `AcqRel` / `SeqCst`）。
    - 受限类型 `Atomic<T>`（`T` 仅限标量整数、`bool` 或定长字节/指针宽整数），支持显式方法：`load(order)`、`store(value, order)`、`fetchAdd/Sub/Or/And/Xor(value, order)`、`compareExchangeWeak/Strong(expected, desired, ok_order, fail_order)`。
    - **语义校验**：禁止在纯函数/reducer/updater 中读写 `Atomic<T>`；`compareExchange` 失败序不得强于成功序且禁止为 `Release`/`AcqRel`；`load` 禁 `Release`/`AcqRel`，`store` 禁 `Acquire`/`AcqRel`。
    - **IR 与后端**：新增 `TypeKind.Atomic` 与结构化原子 IR 节点，`genz` 直降 `@atomicLoad` / `@atomicStore` / `@atomicRmw` / `@cmpxchg*`。
2. **`AlignedSlice<T, Align>` 与 `PageRegion`**
    - 表达编译期对齐保证的借用/自有切片及页对齐内存区（`map` / `commit` / `release` / `len`），对齐值必须为 2 的幂。
    - **所有权与生命周期**：沿用唯一性/affine 规则检查 `PageRegion` 释放时机（防止 use-after-release / 双重释放）。
    - **IR 与后端**：`genz` 结构化降级到对齐指针/切片类型与平台页映射（无通用 `memory.write*` 逃生口）。
3. **`spinLoopHint(): void`**
    - 作为无状态编译器内建，IR 独立操作码，`genz` 直降 `std.atomic.spinLoopHint()`。
4. **验收门禁**：按 `utf8.zig` -> `memory/arena.zig` -> `parallel.zig` 顺序逐文件做 A/B 实测（`test-arena`、`ReleaseSafe`、并发压测与冷态 `main.json` 耗时/RSS 对齐原生 ≤ 6%），全过后物理删除原 `.zig`。

> **注（深度源码核查定案补充）**：后续 `FS-4` 核查确认 `packages/core/src/utf8.zig` 已在纯 ZX 实现两遍且生产未用（可直接清理），`packages/core/src/memory/arena.zig` 保留为 Zig 底层 `std.mem.Allocator` 虚表白名单；本节 `AlignedSlice` 与 `PageRegion` 现行实现为只读切片，待按已确认的 `M2-a`（补独占可写、栈定长数组与缓存行对齐）及 `M2-b`（编译器内建动态数据并行原语替代裸线程/Futex）完善，详见 [zx_missing_features_proposal.md](zx_missing_features_proposal.md)。

---

## `FS-2c`：C-ABI 导出声明（解锁 `FS-4` 轨 2）

目标：完整支持 `packages/napi/src/*.zig` 迁入 RX/ZX。

1. **前端语法与声明模型**
    - `export extern "c" fn name(args...): ReturnType { ... }`（或导出既有 RX/ZX 入口的 `export extern "c"` 声明）。
    - 允许与 `extern "c"` 结构体/枚举布局注解组合（显式 `extern` 布局语义）。
2. **C-ABI 类型与布局校验**
    - 参数与返回类型仅允许 C-ABI 兼容集合：标量整数（ZX 当前仅支持 `u8` / `u16` / `u32` / `u64` / `i32` / `i64`，不支持 `usize` / `isize`）、`f32`/`f64`、`bool`、`void`、明确标注 C 布局的 struct/enum、以及 `S3` `ref` 句柄/只读切片指针描述符。
    - 禁止在 C-ABI 边界直接暴露托管 `string`、`T[]`、optional 泛型聚合、closure 或 error union；跨边界错误须显式映射为错误码或状态枚举。
    - 校验符号名冲突、调用约定与空指针安全契约（配合 `S3` `ref` 生命周期规则，禁止返回栈上局部变量引用）。
3. **IR 与后端**
    - 在模块导出表中记录 `ExportConvention.C` 与符号名、布局签名；`genz` 结构化生成 `export fn ... callconv(.c)`（零字符串模板）。
4. **验收门禁**：正反例语义测试（合法导出、非法托管类型拒绝、非法错误联合拒绝、悬垂 `ref` 拒绝）+ Node N-API 回归测试全过并物理删除 `packages/napi/src/*.zig`。

> **注（深度源码核查定案补充）**：后续 `FS-4` 核查确认 `packages/napi/src/{root,read,write,value}.zig`（336L）为零引用废弃死代码可直接删除、`declarations.zig`（159L）可直接迁纯 ZX，且 `zxc` 已内置半套 `"c:"` + `translate-c` 管线；已确认先走 `M3` 方案 B（清死代码 + 迁 `declarations.zig` + 补 `"c:"` 端到端测试，保留 185L 嵌入式 `api.zig` 胶水），`extern "c"` 导入 / `out` / `CStr` / 静态 C 回调按需后置，详见 [zx_missing_features_proposal.md](zx_missing_features_proposal.md)。

---

## `FS-2d`：特权类型化 Zig 标准库绑定与 `stage0` 晋升（解锁 `FS-3`、`FS-5`）

目标：为 `packages/std` 的 OS/I/O/网络/密码学模块与 `FS-5` 构建系统提供唯一受控的 Zig `std.*` 边界。

1. **绑定范围（白名单，最小正交集）**
    - `std.Io` / `std.posix`（文件描述符、目录遍历、环境变量、管道、时钟、随机数熵源）
    - `std.http`（TLS/TCP 传输与底层 HTTP 协议 IO）
    - `std.crypto`（平台硬件熵源、BLAKE3/SHA-256 底层原语）
    - `std.compress`（仅保留需底层 IO 流对接的桥接，纯帧逻辑已在 `FS-1` 迁至纯 ZX）
    - `std.process`（子进程 spawn、stdio 重定向、信号与退出码）
2. **权限与平台无关约束**
    - 绑定声明仅允许出现在受控系统模块目录（如 `packages/std/src/`、`packages/cli/src/` 构建驱动），应用代码严禁直接 `import "zig:*"`。
    - 所有操作系统差异（POSIX / Windows）在单一绑定边界内部按编译目标自动解析；对外继续严守标准库平台无关原则（无分平台导入路径、无 `Platform` 入参）。
    - 全部绑定走 `export declare capability` Effect Module + 强类型输入/输出签名，自动参与效果推断与 `<Provider>` 静态单态化替换。
3. **Tier-2 `stage0` 晋升**
    - `FS-2b`、`FS-2c`、`FS-2d` 每完成一项，须通过：正反例测试套件、`audit_wave.py` 零新增越界、以及清缓存三阶段自编译 `stage1 -> stage2 -> stage3`（`stage2 == stage3` 逐字节 SHA-256 一致）后晋升新 `stage0`。
