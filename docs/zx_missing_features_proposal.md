# ZX / RX 缺失语言与编译器特性提案（M1..M6）

> 状态：全部已确认（经深度源码核查全面修订后，`M1`、`M2（M2-a + M2-b）`、`M3（先走方案 B、按需后置方案 A）`、`M4-轻`（拒绝 `M4-b`）、`M5（精准零语法修复 M5-1..3）`、`M6-1..5` 均已由用户确认，纳入 [todos_self_hosted.md](todos_self_hosted.md) 正式排期推进）

本提案基于对全仓 **386 份非测试 `.zig` 文件** 与 **1,741 份生成 `cli` Zig 文件** 的深度源码实证核查（完整证据与分项审计见 [迁移阻力诊断报告 §4](zx_migration_friction_diagnosis.md)），剔除旧版提案中的误判前提与危险改动，重新收敛解锁后续自举与减少迁移踩坑的最小正交语言/编译器能力方案。

## 核心架构红线（所有提案均须遵守）

- **Zero runtime 与静态链接**：所有新特性编译为普通 Zig 并静态链接，不引入 zray 专用运行库或解释层。
- **Zero copy 契约**：复合值默认共享或借用已有存储；需要写入时必须基于显式独占所有权证明，不得退回整份复制。
- **结构化 IR 与零模板**：`genz` 与 `compiler` 一律通过结构化原语/AST/IR 构造并由统一 `printer` 输出，严禁 `RawCode`、字符串拼接或源码模板。
- **标准库纯净与平台无关**：`packages/std` 面向应用开发者严禁导出 `mutable_opaque` 或底层原子并发原语；不得按操作系统拆分子路径导入，也不得要求调用方传平台枚举。
- **自举源码零 `zig:*`**：自举 RX/ZX 源码严禁新增 `import ... from "zig:*"`，底层宿主能力统一经 `std:*` / `std:sys/*` 类型化绑定收口。
- **实证依据**：全仓 386 份非测试 `.zig` 文件与 1,741 份生成 `cli` Zig 文件的逐项源码与产码核查记录均归档于 [迁移阻力诊断报告 §4](zx_migration_friction_diagnosis.md)。

---

## M1：补齐源码能力模块配套的 `std:sys/*` 系统绑定闭环（已确认，清单已修正）

- **立即可做的零新特性项（无需等待新绑定）**：
    - `std:random`（37L）与 `std:log`（27L）不缺任何底层系统绑定，今天即可直接迁入纯 RX/ZX；
    - 物理删除重复死绑定 `std:sys/compress`（51L）与 `std:sys/crypto.sha256`；
    - 将 `packages/std/src/sys/*.zig` 从旧 `packages/std/src/{fs,http,child_process,process,time}/*.zig` 解耦，否则旧手写 Zig 实现无法物理删除。
- **精确缺失绑定清单（经源码核查补正）**：
    - **`std:sys/io`**：补齐 12+ 个 `fs` 方法（`stat`、`lstat`、`readdirMetadata`、`readdirMetadataBytes`、`readRange`、`truncate`、`mkdtemp`、`rmdir`、`unlink`、`copyFile`、`readlink`、`readFilePrefix`、`readFileOptional`）；透传细粒度错误码（停止把 30+ 种系统错误压扁为 `Unexpected`）；修复 `readFile` 的 `max_bytes` 与 `max_bytes +| 1` 1 字节差异；
    - **`std:sys/process`**：补齐完整 `spawnSync`（同时捕获 `stdout` + `stderr` + `TerminationKind` + `env` + 原始 `u8[][]` 参数）与 `spawnBatchSync`；
    - **`std:sys/http`**：补齐一次性返回 `{ status, headers, body }`、`max_header_bytes` 上限控制与连接复用；
    - **`request_context` / `std:os` / 流式 `blake3`**：补齐 `request_context` 对应的 3 项能力与钩子（`useRequest`、`useSignal`、`useDeadline`）、`std:os`（架构 / 平台 / 字节序 / CPU 特性探测）以及流式 `blake3UpdateFile`。
    - 所有平台差异（POSIX / Windows）严格收口在底层绑定实现内，对外 `std:*` 保持单一平台无关模块接口。
- **备选方案与取舍**：
    - 备选：维持现有极少绑定，其余能力继续留在 `packages/std/src/*.zig`。
    - 取舍：备选无需补绑定，但会长期卡住系统/IO 标准库收口，且 `std` 内部无法统一走能力抽象与 `<Provider>` 替换。
- **影响面与依赖**：
    - 影响 `packages/std` 系统绑定与 [todos_self_hosted.md](todos_self_hosted.md) 中的 `FS-3` 系统/IO/密码学迁移任务；依赖源码级 `export capability` 语义闭环。
- **当前状态**：
    - **已确认（路径已修正）**——按上述经源码核查修正的零新特性项 + 精确缺失绑定清单推进。

---

## M2：独占可写对齐缓冲与内建动态数据并行原语（已确认：采纳 `M2-a` + `M2-b`）

- **明确剔除旧提案中的误判目标**：
    - **`packages/core/src/utf8.zig`（173L）**：已在纯 ZX 实现两遍（`packages/std/src/utf/validate_utf8.zx`、`packages/compiler/.../lexer/utf8/validate.zx`）且生产未用，零新特性即可直接清理；
    - **`packages/std/src/gateway/` 中 4,272L OS 内核反应堆（`kqueue` / `io_uring` / `epoll` / `RIO` / `IOCP`）**：按平台无关红线应保留作极薄 Zig OS 反应堆内核；其中 **1,994L 纯字节协议编解码器**（`http1_parse`、`ws_codec`、`mqtt_codec`、`h2_hpack`）**无需 `M2` 今天即可迁纯 ZX**；
    - **`packages/core/src/memory/arena.zig`（315L）**：实现 Zig `std.mem.Allocator` 虚表与裸指针运算，强迁 ZX 违背安全红线，应留作 Zig 白名单底层。
- **新推荐方案（聚焦 2 项真实高价值能力：`M2-a` + `M2-b`）**：
    - **`M2-a`（修复 `FS-2b` 半成品缺陷 + 栈定长数组/对齐）**：把目前降级为 100% 只读 `[]align(A) const T` 的 `AlignedSlice<T, A>` 和 `PageRegion` 补齐独占可写能力（纳入现有唯一性校验），按需补栈定长数组 `FixedArray<T, N>` 与结构体字段缓存行对齐；
    - **`M2-b`（替代裸线程/Futex：编译器内建动态数据并行原语）**：RX `<Parallel>` 仅支持编译期固定分支数，无法处理动态切片 `items[]` 批处理（`ahead.zig`、`uniqueness/root.zig`、`backends/zig/modules.zig`、`parse_cache.zig`、`generate_parser.zig`）。直接提供编译器内建的动态数据并行原语（如 `items.parallelMap(...)` / work-stealing 批处理，自动配 per-worker 可复用 scratch arena），无需把危险的全局可变数组、`threadlocal`、`Thread.spawn` 和裸 `Futex` 放进 ZX。
- **备选方案与取舍（旧方案）**：
    - 备选：仍按旧方案在特权包开放 `std:sys/thread` + `Futex` + `threadlocal` + 全局可变数组以试图手写 `parallel.zig`。
    - 取舍：旧方案会显著扩大语言安全面与编译器并发校验复杂度，风险高；新方案聚焦 `M2-a` + `M2-b` 即可在不引入裸并发风险的前提下安全解锁全仓动态批处理与独占对齐写。
- **影响面与依赖**：
    - 涉及 `compiler` 前端类型/唯一性校验、`genz` 结构化降级与 work-stealing 批处理调度；依赖 `stage0` 晋升后供自举源码消费。
- **当前状态**：
    - **已确认**——采纳 **`M2-a`（修复只读 `AlignedSlice`/`PageRegion` + 栈定长数组 `FixedArray<T, N>`/对齐）+ `M2-b`（编译器内建动态数据并行 `parallelMap` + per-worker scratch）**，不在 ZX 开放裸线程/Futex/`threadlocal`/全局可变数组。

---

## M3：C-ABI 互操作瘦身清理与按需后置（已确认：先走方案 B，按需后置方案 A）

- **立即可做的零新特性清理（直接消掉 72% `packages/napi`）**：
    - `git rm` **336 行**零引用的废弃代码 `packages/napi/src/{root,read,write,value}.zig`（早已被纯 ZX/RX 的 `packages/genz/src/analysis/host/node/napi/` 取代）；
    - 将 **159 行**纯 `.d.ts` 渲染器 `packages/napi/src/declarations.zig` 直接迁入纯 ZX。
- **先补齐已有能力测试**：
    - `zxc` **已经内置了半套 `"c:"` 协议 + `zig translate-c` 头文件翻译管线**（目前 0 个端到端运行测试），应先补齐端到端测试验证既有能力，再评估缺口。
- **新推荐方案（先走方案 B，按需后置方案 A）**：
    - 完成上述两步后，整个 `packages/napi` 只剩 **185 行**嵌入式 `.node` 运行胶水 `api.zig`（并非编译器逻辑），没必要仅为这 185 行立刻大改语言；
    - **推荐先走方案 B**：完成 72% 死代码与纯渲染器清理 + 补齐 `"c:"` 端到端测试，保留 185L 嵌入胶水 `api.zig`；
    - **按需后置方案 A**：等后续真有大量对接外部无头文件 C 库需求时，再在特权包启动 `declare`/`import extern "c"` + `out` 输出参数（调用侧返回纯值元组）+ `CStr` + 无捕获静态 C 回调。
- **备选方案与取舍**：
    - 备选：仍立即实施方案 A（在特权包补全 `declare`/`import extern "c"` + `out` + `CStr` + 静态回调）。
    - 取舍：立即实施会为仅剩 185L 嵌入运行胶水承担完整 C FFI 解析/布局/生命周期校验成本；先走方案 B 可立刻收割 72% 减重并把语言演进留给真实需求。
- **影响面与依赖**：
    - 方案 B 零语言语法变更、可立即随 `DX-6` / 清理窗口落地；方案 A 需改动 `compiler` 解析/语义/C-ABI 布局校验、`genz` 降级与 `stage0` 晋升。
- **当前状态**：
    - **已确认**——先走 **方案 B（立即清 336L 废弃 `napi` 死代码 + 迁 159L `declarations.zig` + 补 `"c:"` E2E 测试，保留 185L 嵌入胶水 `api.zig`）**，按需后置 **方案 A**。

---

## M4：静态多态路线纠偏——暂不做全套用户泛型 `<T>`（已确认：采纳 `M4-轻`）

- **实证推翻旧前提**：
    - 对全仓 386 份非测试 `.zig` 逐处审计发现：**73.4% 的 `@typeInfo`（465/634）**、**35.3% 的 `comptime`（381/1,079）** 及绝大多数 `anytype` 全是 Zig↔ZX 过渡桥税（151 文件 1,098 处），另 12–15% 是 Zig-only IR/AST 表包装，真正反射仅占 **2.2%**；
    - 全套用户泛型 `<T>` 对剩余 6.8 万行 `compiler` / `genz` / `cli` / `core` 几乎零杠杆。
- **新推荐方案（`M4-轻`）**：
    - **暂不引入全套用户泛型 `<T>`**（继续明确拒绝 `M4-b` 通用 `comptime` 与 `@typeInfo` / `@field` 反射）；
    - 靠 `M2-b` 动态数据并行 + 端到端吸收 Zig 宿主壳自然消灭 15k+ 行过渡桥税；
    - 若确需静态多态（如协议/存储策略替换），**优先泛化 `compiler` 已经写好的 `<Provider>` 调用图单态化引擎**（放宽 `packages/compiler/src/rx/analysis/context/validate_cap_provider.zx:78-99` 的 17 个硬编码 std 白名单，复用 `plan_cap_clones.zx`），成本只是全套用户泛型的零头。
- **备选方案与取舍（原 `M4-a`）**：
    - 备选：仍坚持引入完整用户级单态化静态泛型 `type Box<T>` / `function f<T>`（以及无捕获静态函数引用 / 静态接口约束）。
    - 取舍：完整用户泛型改动横跨前端解析、类型推导、唯一性、ABI 分片与缓存指纹，实现与编译开销极高，在当前代码库下的收益/成本比低。
- **影响面与依赖**：
    - `M4-轻` 仅在确有静态多态场景时复用并泛化 `packages/compiler/src/rx/analysis/context/` 既有单态化管线，不冲击缓存指纹与冷编译预算。
- **当前状态**：
    - **已确认**——采纳 **`M4-轻`（暂不做全套用户泛型 `<T>`，按需泛化已有 `<Provider>` 调用图单态化引擎 `plan_cap_clones.zx`，继续明确拒绝 `M4-b` 通用 `comptime`/反射）**。

---

## M5：零语法的 `genz` 自动区域回收精准修复（已确认：采纳 `M5-1..3`）

- **明确撤回此前草率改动**：
    - **严禁放开 `packages/genz/src/analysis/uniqueness/order/placement_candidate.zx:53-60` 对非循环非状态函数启用 `zx_scratch_arena`**——深度核查证实，在 bump 父分配器下每次调用会因 `576B` 最小块无法释放造成 **11.7× 内存泄漏**，还会引发调用栈嵌套双层 arena、`program_needs_arena.zx` 编不过，且 `lower_with_plan.rx:146` 会静默关闭 FMV SIMD；
    - 旧 `scratch`/`promote` 显式语法方案继续保持废弃。
- **新推荐方案（3 项经 1,741 份生成代码实证的零语法 `genz` 精准修复：`M5-1..3`）**：
    - **`M5-1`（`zx_abi.zx.Arena` 带上限回卷 + 小栈快路径 + 修正误建）**：为已有的 `zx_abi.zx.Arena` 增加带上限的 `reset(limit)`（移植 `packages/core/src/memory/arena.zig:77-97` 释放突发大块）与可选小栈快路径（如 1–2 KiB，避免小循环一上来就吃 576B 堆块）；同时修复 `placement_call.zx` 仅看 `OutOfMemory` 错误集导致对不分配函数误建 `zx_iteration_arena` 的问题；
    - **`M5-2`（修复 RX `<Loop>` 0% 生效与只读 IO 参数误判逃逸）**：实证 1,741 份生成代码中 **526 个循环仅 24 个命中且全为 ZX `loop`，RX `<Loop>` 命中率为 0%**；需在 `placement_observes.zx:60-71` 区分只读消费字节的外部/IO 调用参数（不再误标 `Use.Escape`），并让 RX `<Loop>` 将循环级 scratch 作为独立参数下传给单步调用体（与 durable 返回槽分离，不套双层 arena）；
    - **`M5-3`（跨请求/驻留缓存归位 `State` 或 worker 池）**：全仓仅 **5 个**真正跨请求/驻留缓存文件（`parse_cache.zig`、`resident/{files,state}.zig`、`generate_parser.zig`、`backends/zig/cache.zig`），复用既有 `State`（`SliceArena` 增量疏散）或 `M2-b` worker 池解决，不搞函数级局部 scratch。
- **备选方案与取舍**：
    - 备选：维持现状不做上述 3 项精准修复。
    - 取舍：新 `M5-1..3` 仍保持 0 语法新增、0 存量改造成本，全部聚焦经生成代码实证的真漏洞，避免旧 `M5-1` 引入 11.7× 泄漏与 FMV SIMD 退化风险。
- **影响面与依赖**：
    - 仅涉及 `packages/genz/src/analysis/{allocator,arena_runtime,iteration,uniqueness/order}/` 与 RX `<Loop>` 降级路径；零语言语法变更、零应用源码迁移成本。
- **当前状态**：
    - **已确认**——采纳精准零语法修复方案 **`M5-1..3`**，正式撤回放开 `placement_candidate.zx:53-60` 的旧 `M5-1` 及显式 `scratch`/`promote` 语法方案。

---

## M6：高频迁移人体工学小特性（保持已确认，修正精确实现路径）

以下 5 项均维持已确认并按深度源码核查修正了精确实现路径，每项可独立实现、测试与晋升，互不阻塞：

| 编号   | 特性                                           | 修正后的精确实现路径与收益                                                                                                                                                           | 备选与取舍                                      |
| :----- | :--------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------- |
| `M6-1` | `loop` / `walk` 内支持表达式级 `Throw`         | 仅对 `loop` / `walk` 新增表达式级 `Throw`（`noreturn` 类型），直接复用已有 Zig `return error.*` + `guard/failure.zx`，**不需要**伪造循环错误状态变量；明确不混入 `cursor`            | 维持禁用（零编译器改动，但持续制造绕写样板）    |
| `M6-2` | 放开 0 参数私有纯函数                          | 仅放开 0 参数私有纯函数（去掉 `parse_one.zx:88` 与 `resolve.zx:196` 的 `c_extern` 限制并补齐测试）；声明顺序早已由 `pre_private.zx` + `zxc format` 支持，无需改编译器                | 维持现有限制                                    |
| `M6-3` | 字符串 `\xNN` / `\0` 转义与 `0b` / `0o` 字面量 | 同步双词法器（状态机 + SIMD `compaction` `scan_string.zx` / `scan_literal.zx`）支持 `\xNN` / `\0` / `0b` / `0o`，并显式处理 `analyzer/expressions/string.zx` 的 `InvalidUtf8` 防崩溃 | 维持现状，继续用十进制/十六进制或字符字面量绕行 |
| `M6-4` | 对称数值转换内建                               | 补齐 `<整数>.toF32`、`.tryU64` / `.tryI32` / `.tryI64`、截断转换 `.truncU8` / `.truncU16` / `.truncU32` 与浮点转整数（浮点 `.toF32` / `.toF64` 已存在）                              | 仅完善文档速查表，不新增内建                    |
| `M6-5` | `u8[] == u8[]` / `!=` 字节切片等值比较         | 直连现成 `zx.mem.eql`（明确 6 个改动点，含 IR 规范化校验 `canonical/expressions/rules/{operators,comparable}.zx`），消除手写字节比较辅助调用                                         | 维持调用 `std:bytes` 显式比较函数               |

- **当前状态**：`M6-1..5` 全部维持 **已确认（路径已修正）**，按独立项纳入排期推进。

---

## 用户确认决策清单

| 编号   | 特性                                      | 修订后推荐选项                                                                                                                                                                   | 备选                                                                           | 当前状态                       |
| :----- | :---------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------- | :----------------------------- |
| `M1`   | 源码能力模块配套 `std:sys/*` 系统绑定闭环 | 先做零新特性项（直迁 `random`/`log`、删重复死绑定、解耦 `sys/*.zig`）+ 按修正清单补齐 `io`/`process`/`http`/`request_context`/`os`/`blake3`                                      | 保留现有 `.zig` 实现                                                           | 已确认（路径已修正）           |
| `M2`   | 独占可写对齐缓冲与内建动态数据并行原语    | `M2-a`（修只读 `AlignedSlice`/`PageRegion` + `FixedArray<T, N>`/对齐）+ `M2-b`（内建动态数据并行 `parallelMap` + per-worker scratch）                                            | 旧方案（特权包开放 `std:sys/thread` + `Futex` + `threadlocal` + 全局可变数组） | 已确认（采纳 `M2-a` + `M2-b`） |
| `M3`   | C-ABI 互操作瘦身清理与按需后置            | 先走方案 B（立即删 `napi` 336L 死代码 + 迁 159L `declarations.zig` + 补 `"c:"` E2E 测试，留 185L `api.zig`，按需后置方案 A）                                                     | 立即实施方案 A（`import extern "c"` + `out` + `CStr` + 静态回调）              | 已确认（先方案 B、后置方案 A） |
| `M4`   | 静态多态路线（暂不做用户泛型 `<T>`）      | `M4-轻`（暂不做全套用户泛型 `<T>`，按需泛化已有 `<Provider>` 单态化引擎 `plan_cap_clones.zx`；继续拒绝 `M4-b`）                                                                  | 原 `M4-a`（完整用户级单态化静态泛型 `Box<T>` / `f<T>`）                        | 已确认（采纳 `M4-轻`）         |
| `M5`   | 零语法的 `genz` 自动区域回收精准修复      | 新 `M5-1..3`（`zx_abi.zx.Arena` `reset(limit)`+小栈快路径并修误建、修 RX `<Loop>` 0% 生效与只读 IO 逃逸、5 处缓存归 `State`/worker 池；严禁放开 `placement_candidate.zx:53-60`） | 维持现状不做优化（旧 `M5-1` 纯函数开关与显式 `scratch`/`promote` 语法已撤回）  | 已确认（采纳 `M5-1..3`）       |
| `M6-1` | `loop` / `walk` 内支持表达式级 `Throw`    | 仅对 `loop`/`walk` 增 `Throw`（`noreturn`，复用 `return error.*` + `guard/failure.zx`，不混入 `cursor`）                                                                         | 维持禁用                                                                       | 已确认（路径已修正）           |
| `M6-2` | 放开 0 参数私有纯函数                     | 去掉 `parse_one.zx:88` / `resolve.zx:196` `c_extern` 限制并补测试（声明顺序已支持）                                                                                              | 维持现有限制                                                                   | 已确认（路径已修正）           |
| `M6-3` | `\xNN`/`\0` 转义与 `0b`/`0o` 字面量       | 同步双词法器（含 SIMD `compaction` `scan_string.zx`/`scan_literal.zx`）并处理 `InvalidUtf8` 防崩溃                                                                               | 维持现状                                                                       | 已确认（路径已修正）           |
| `M6-4` | 对称数值转换内建                          | 补 `<整数>.toF32`、`.tryU64/I32/I64`、`.truncU8/16/32` 与浮点转整数（浮点 `.toF32`/`.toF64` 已存在）                                                                             | 仅补速查文档                                                                   | 已确认（路径已修正）           |
| `M6-5` | `u8[] == u8[]` / `!=` 字节切片等值比较    | 直连 `zx.mem.eql`（6 处改动点，含 `canonical/expressions/rules/{operators,comparable}.zx`）                                                                                      | 维持显式函数比较                                                               | 已确认（路径已修正）           |
