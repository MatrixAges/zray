# 外部资源 `owned ref` 零新语法局部自动回收与 RX 容器式 `<Provider>` 短命资源方案（`SR-1..4`）

> **定位**：在不新增 `using` / `defer` 表面语法关键字、不引入运行时析构表或引用计数、不污染业务函数 `in: Input` 签名的前提下，打通 `.d.zx` 已有的 `export declare ref Name { ownership: owned, dispose: fn }` 类型级销毁契约与编译器单次所有权/逃逸分析，使 **ZX 普通 `const` 绑定的局部外部资源在离开作用域或报错早退时 100% 自动逆序回收**；同时扩展现已落地的 RX 容器式 `<Provider> ... </Provider>` 支持 **`<Provider ref="...">` 跨步骤共享短命资源**（进块创建或接管、子树内 `useRef` 零透传读取、出 `</Provider>` 自动逆序销毁）。
> **核心原则**：零新 ZX 关键字（普通 `const` 即自动管理）、100% 编译期静态单态化与 Zig `defer`/`errdefer` 直出（Zero Runtime）、单次所有权防二次关闭与关闭后悬垂访问、结构化 AST/IR 降级（严禁源码字符串拼接模板）、工具链单一事实源（`zxc format` / `zxc lint` 仅在 `packages/{compiler,lint,cli}` 实现）；`SR-3` 晋升新 `stage0` 前自举源码不使用 `<Provider ref="...">` 新属性，且与 `CM-1..4` 及删 Zig 迁移严格分批独立推进（不含官网 `packages/website/`）。

---

## 1. 背景、现状盘点与第一性原理设计

### 1.1 现行代码库真实缺口

经核查 `packages/compiler` 与 `packages/genz` 现行实现，外部句柄 `ref` 目前仅走通了“应用级全局单例”一半闭环：

1. **`.d.zx` 已强制声明 `dispose`，但类型表丢弃了销毁函数绑定**：
    - [field.zx](../packages/compiler/src/zx/frontend/parser/native/ref/field.zx) 已强制校验 `owned` 的 `export declare ref` 必须声明 `dispose: <fn>`（`borrowed` 禁止声明 `dispose`）；
    - 但 [open_declaration.zx](../packages/compiler/src/zx/analysis/semantic/resolving/open_declaration.zx) 在构建 `Kind.NativeReference` 时仅写入 `first = 1`（`owned`）与 `second = 0`，未将 `dispose` 函数身份贯通至 `TypeTable` / `NativeModuleTable` 与 `.zxcir`。
2. **`genz` 将所有 `NativeReference` 视作无析构标量**：
    - [primitive.zx](../packages/genz/src/analysis/types/primitive.zx) 将 `Kind.NativeReference` 直接归入标量原语（返回 `true`），导致局部 `const file = openStream(...)` 在作用域结束、槽位覆盖或 `throw` 早退时**不会发射任何销毁调用**；
    - 目前全仓仅 `*.state.zx` 中的顶层 `createRef({ init, dispose })` 会在整个应用进程退出时生成逆序销毁（[ref_initializer.zig](../packages/compiler/src/backends/zig/ref_initializer.zig)）。
3. **RX 跨多步共享短命资源被迫手工透传或拔高为全局单例**：
    - 当数据库连接事务、临时工作目录、归档流或子进程会话需要跨多个 RX `<Call>` 步骤及深层子模块共享，并在这几步结束后立即关闭时，现有 `createRef` 只能做成常驻整个进程生命周期的全局资源，无法绑定到容器式 `<Provider> ... </Provider>` 的词法块生命周期。

### 1.2 为什么 ZX 完全不需要新增 `using` 关键字？

TypeScript 5.2 与 C# 之所以必须引入 `using x = ...` 关键字，是因为它们运行在 GC 之上、允许任意无追踪别名（`const b = a`），编译器面对普通 `const` 既不知道该调哪个销毁函数，也算不出句柄是否逃逸出当前函数。

在 zray 中，这两项前提均不成立：

1. **销毁函数已在类型声明处唯一确定**：`.d.zx` 中每个 `owned ref` 类型都已静态绑定 `dispose: close`，无需在使用点重复声明；
2. **单次所有权与逃逸边界完全静态可判定**：复用 ZX 现有的单次所有权状态机（[check.rx](../packages/compiler/src/zx/ownership/check.rx)，已用于 `Task` 与 `Cursor`）与 `MVS-5` 单一所有者确定性 `zx.drop` 管线，编译器对普通 `const h = open(...)` 的每一条控制流路径都能静态判定它是“局部消亡”“经 `return` 移交外层”还是“已被显式提前调用 `close(h)` 消费”。

因此，**不加 `using`、直接让普通 `const` 自动按作用域逆序回收**，不仅省去一个多余关键字，而且从根源上消除了“程序员忘写 `using` 导致资源静默泄漏”的隐患。

---

## 2. 定稿语义与典型用法

### 2.1 ZX 零新语法 `owned ref` 局部确定性自动回收

`.d.zx` 原生资源声明（沿用既有语法，零改动）：

```zx
export declare ref FileStream {
    ownership: owned,
    dispose: closeStream,
    sync: false
}

export declare function closeStream(stream: FileStream): void

export declare capability StreamFs {
    openStream(io, path: string): FileStream throws { NotFound, PermissionDenied },
    readChunk(io, stream: FileStream, max_bytes: u64): u8[] throws { IoFailed }
}
```

#### （1）函数内局部使用：正常返回与 `throw` 早退均按逆序自动关闭

```zx
import streamFs from "./stream_fs"

export type Input = { src: string, backup: string }

export type Output = u64

export default function (in: Input): Output {
    const first = try! streamFs.openStream(in.src)
    const second = try! streamFs.openStream(in.backup)
    const head = try! streamFs.readChunk(first, 64)
    const tail = try! streamFs.readChunk(second, 64)

    return head.length + tail.length
}
```

- `readChunk(first, 64)` 为普通非 `dispose` 参数调用，按 zray 默认规则**只读借用** `first`，不消费所有权；
- `first` 与 `second` 均未逃逸出函数，`genz` 直接生成普通 Zig `defer closeStream(first);` 与 `defer closeStream(second);`；
- 无论正常执行到 `return`，还是在第二个 `openStream` 或任一 `readChunk` 处触发错误早退，已成功获取的句柄均严格按 **LIFO 获取逆序**（先 `second`、后 `first`）100% 确定性关闭；
- 在 `if` 分支或 `loop` 的 `next` 回调块内声明的局部 `const tmp = openStream(...)`，在**当前块 / 当前单轮迭代结束时立即关闭**，绝不堆积到函数出口。

#### （2）工厂/辅助函数返回句柄：所有权移交调用方，仅保留中途报错 `errdefer`

```zx
import streamFs from "./stream_fs"

export type Input = string

export type Output = FileStream

export default function (in: Input): Output {
    const s = try! streamFs.openStream(in)
    const magic = try! streamFs.readChunk(s, 4)

    if (magic != "ZRAY") {
        throw error.InvalidHeader
    }

    return s
}
```

- `s` 在末尾经 `return s`（或装入返回结构体/元组/可空 `FileStream?` / 标签联合变体）移交所有权给调用方；
- 正常返回路径**不调用** `closeStream(s)`，释放责任转移给外层调用方（外层 ZX 局部绑定或外层 RX `$ctx.*` 作用域）；
- 在 `return s` 之前的 `readChunk` 失败或 `throw error.InvalidHeader` 早退路径上，由编译器生成的 `errdefer closeStream(s);`（条件移交分支采用零堆分配的栈布尔守卫 `var s_alive = true; defer if (s_alive) closeStream(s);` 并在移交点置 `s_alive = false`）自动兜底关闭，零泄漏。

#### （3）显式提前关闭：自动标记已消费，编译期根除二次关闭与悬垂使用

```zx
import streamFs, { closeStream } from "./stream_fs"

export type Input = string

export type Output = u64

export default function (in: Input): Output {
    const s = try! streamFs.openStream(in)
    const chunk = try! streamFs.readChunk(s, 128)

    closeStream(s)

    return heavyPureCompute(chunk)
}
```

- 编译器识别 `closeStream` 是 `FileStream` 绑定的 `dispose` 函数，调用 `closeStream(s)` 即**消费** `s` 的所有权；
- 若在 `closeStream(s)` 之后再次读取、借用或再次调用 `closeStream(s)`，前端单次所有权检查器直接在编译期报错（`owned ref 's' used after dispose`）；
- 代码生成在显式 `closeStream(s)` 处消去后续作用域出口的释放（或置栈活性位 `false`），确保长耗时纯计算前即可提前释放系统句柄且绝不重复关闭。

#### （4）单次所有权五条静态安全边界

1. **禁 `copy`**：对 `owned ref` 或含 `owned ref` 字段的复合类型调用 `copy(x)` 直接编译报错（`cannot copy owned ref '...'`）；`borrowed ref` 保持宿主借用语义不变（无 `dispose`）。
2. **移动语义**：`const b = a`、装入对象/元组/可空值/数组或写入 `mut`/`loop` 状态槽均转移所有权，原绑定 `a` 失效；覆盖 `mut` 或 `loop` 状态槽中的旧 `owned ref`（含 `T?` 与聚合字段）前自动先销毁旧值。
3. **禁持久化与序列化逃逸**：严禁将 `ref` 写入 `*.state.zx` 状态 slice、`useMemo` 缓存或 `std:json` 编解码（与既有红线一致）。
4. **并发 `sync` 边界**：`sync: false`（默认）的 `ref` 严禁跨 `parallelMap` 或 RX `<Parallel>` 多分支并发共享借用。
5. **RX `$ctx.*` 一致回收**：RX 步骤 `<Call fn="./open_verified" />` 返回 `owned ref` 存入 `$ctx.open_verified` 时，若未被 `<Return>` 返回或移交给 `<Provider ref="..." value={$ctx.open_verified}>`，在离开所属 RX `<Module>` / `<Task>` / `<If>` / `<Switch>` 块（含中途步骤报错回退）时同样按逆序自动 `defer` 关闭。

---

### 2.2 RX 容器式 `<Provider ref="...">...</Provider>` 跨步骤共享短命资源

复用 `PW-1..3` 已落地的容器式 `<Provider> ... </Provider>`（`ProviderEnter` / `ProviderExit`），新增 `ref` 挂载模式，让短命会话资源跨多个 RX `<Call>` 与子 `.rx` 模块零透传共享、出块即毁。

#### （1）在 `*.state.zx` 中声明作用域级或可覆盖 `createRef`

支持三类 `createRef` 声明：

1. **纯作用域插槽（无全局 `init`，0 字节全局内存占用）**：
    ```zx
    import { createRef } from "std:state"
    import { closeTx } from "./db_native"
    import type { TxConn } from "./db_native"

    export const currentTx = createRef<TxConn>({
        dispose: closeTx
    })
    ```
2. **带参作用域工厂（由 `<Provider ref="..." args={...}>` 每次进块实例化）**：
    ```zx
    import { createRef } from "std:state"
    import fsNative, { removeWorkDir } from "./work_dir_native"

    export const workDir = createRef({
        init: (prefix: string) => fsNative.mkWorkDir(prefix),
        dispose: removeWorkDir
    })
    ```
3. **既有无参全局 `createRef({ init: () => ..., dispose })`（向后兼容 + 可局部遮蔽）**：
    - 未包裹 `<Provider ref="...">` 时，保持应用级惰性单例、进程退出销毁；
    - 包裹 `<Provider ref="..."> ... </Provider>` 时，在子树内创建独立短命实例（或由 `value={...}` 注入替身句柄），离开 `</Provider>` 立即销毁该局部实例并恢复外层绑定。

#### （2）RX 容器式 `<Provider ref="...">` 编排示例

```xml
<Module>
    <Type from="./order_model" as="Order" />

    <Args in={Order.Request} out={Order.Receipt} />

    <Call fn="./begin_tx" in={$in.account_id} />

    <Provider ref="./db.state.currentTx" value={$ctx.begin_tx}>
        <Provider ref="./workspace.state.workDir" args={$in.request_id}>
            <Call fn="./stage_attachments" in={$in.files} />
            <Call module="./persist_order" in={{ req: $in, staged: $ctx.stage_attachments }} />
            <Call fn="./commit_tx" />
        </Provider>
    </Provider>

    <Return value={$ctx.persist_order} />
</Module>
```

内部任意层级的 `.zx` 处理函数无需在 `Input` 中层层塞入 `tx` 或 `work_dir`，照常使用顶层 `useRef`：

```zx
import { useRef } from "std:state"
import dbApi from "./db_native"
import { currentTx } from "./db.state"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    const tx = useRef(currentTx)

    try! dbApi.commit(tx.current)
}
```

#### （3）生命周期与编译期静态保护规则

1. **所有权唯一接管（零二次关闭）**：`<Provider ref="..." value={$ctx.begin_tx}>` 接管 `$ctx.begin_tx`（若为 `owned ref`）的所有权；该句柄在 `</Provider>` 处由 `ProviderExit` 的 `defer` 唯一销毁，`$ctx.begin_tx` 在 `</Provider>` 之后不可再被后续步骤使用（编译期拦截），外层块亦不再重复释放。
2. **严格 LIFO 逆序销毁**：多层嵌套 `<Provider ref="...">`（以及同块内创建的局部句柄）严格按进入顺序的逆序（先内层 `workDir`、后外层 `currentTx`）生成嵌套 Zig 块与 `defer`，无论块内正常结束、命中提前 `<Return />` 还是任意子步骤抛错回栈，100% 执行逆序清理；保留无子节点的自闭合 `<Provider ref="..." ... />` 兼容（作用于当前外围块剩余步骤，随外围块退出销毁）。
3. **零运行时证据传递（Evidence Passing）**：沿用 `PW-1..3` 的调用图静态克隆与只读证据槽冒泡，将当前作用域的 `ref` 实例作为普通 Zig 参数传入子树可达函数，**零动态哈希表、零线程局部变量（TLS）、零堆装箱**。
4. **未覆盖与 `useEffect` 悬垂静态阻断**：
    - 纯作用域/带参 `createRef`（无全局无参 `init`）若在未被对应 `<Provider ref="...">` 覆盖的入口可达路径上被 `useRef` 调用，编译期直接报 `error[capability]: scoped ref '...' requires an enclosing <Provider ref="...">`；
    - `useEffect` 在事务提交后异步于内层 `</Provider>` 执行，编译器静态禁止在 `<Provider ref="...">` 内部注册的 `useEffect` 捕获该短命作用域 `ref`（避免 `</Provider>` 销毁句柄后 `useEffect` 悬垂访问）。
5. **并发与 `TestTier` 指纹联动**：
    - `<Parallel>` 外围挂载的 `<Provider ref="...">` 被多个并行分支同时 `useRef` 时，强制要求该 `ref` 声明 `sync: true`（否则编译报错）；而在 `<Parallel>` 各分支 `<Task>` **内部**各自开启独立的 `<Provider ref="...">` 则互不共享，`sync: false` 合法放行；
    - `TestTier` 缓存摘要（`rx/analysis/context/test_tier/`）按嵌套顺序纳入 `Provider ref` 绑定身份与 `args`/`value` 表达式摘要。

---

## 3. 分阶段实施计划与互斥 `--owns` 切分（`SR-1..4`）

> **排期与隔离纪律**：接在当前队列 `CM-1..4` 完成后作为独立语言与编译器能力批次推进，严禁与删 Zig 自举迁移或纯性能调优混入同一未提交工作树；`SR-3` 晋升新 `stage0` 前，自举编译器/标准库源码不得使用 `<Provider ref="...">` 新属性（不含官网 `packages/website/`）。

### `SR-1`：`.d.zx` `owned ref` `dispose` 元数据贯通 + ZX/RX 零新语法局部单次所有权与 `defer`/`errdefer` 自动回收（免新 `stage0` 即可编译验证，3 轨严格互斥并发）

- **轨 A（前端类型与 `.zxcir` `dispose` 元数据贯通）**：
    - `--owns`: `packages/core/src/type_table/`, `packages/compiler/src/zx/{frontend/parser/native,analysis/semantic,modules/native,modules/artifact,modules/compiled,ir/canonical}/`, `packages/compiler/src/library/interface/`
    - 将 `.d.zx` `export declare ref` 解析出的 `dispose` 目标函数（校验签名必须为 `(x: RefType) -> void` 且 `throws` 为空/不可失败）与 `sync: bool` 贯通进 `NativeModuleTable` / `TypeTable` 附属元数据及 `.zxcir` 序列化接口，使任意导入 `owned ref` 的模块均可 `O(1)` 查得其销毁函数符号。
- **轨 B（前端单次所有权、显式 `dispose` 提前消费与防逃逸检查）**：
    - `--owns`: `packages/compiler/src/zx/{ownership,analysis/analyzer,analysis/mut_check}/`
    - 在 `zx/ownership/` 将含 `owned ref` 的类型纳入仿射单次所有权跟踪：拦截 `copy(x)`；普通非 `dispose` 函数入参按只读借用放行；调用该类型注册的 `dispose(x)`、变量重绑、装入复合返回值或写入 `mut`/`loop` 状态槽标记为消费/移交（后续再读报 `use-after-dispose` / `ownership-conflict`）；校验 `sync: false` 不可跨 `parallelMap` 捕获。
- **轨 C（`genz` 与 RX `$ctx` 结构化 `defer` / `errdefer` 逆序释放代码生成）**：
    - `--owns`: `packages/genz/src/analysis/`, `packages/compiler/src/backends/zig/`
    - 在 [primitive.zx](../packages/genz/src/analysis/types/primitive.zx) 与 `growth/declarations/` 区分 `borrowed` `ref`（零析构）与 `owned` `ref`（调用绑定的原生 `dispose` 函数，支持 `T?` 可空判非空释放及结构体/元组/数组递归 `zx.drop`）；
    - 对局部未逃逸绑定发射普通 Zig `defer`（循环内落于单轮迭代块内，多句柄天然 LIFO 逆序），对无条件返回移交发射 `errdefer`，对条件移交或含显式提前 `dispose(x)` 的路径发射零堆开销栈布尔活性守卫，对 `mut`/`loop` 槽位覆写先释放旧句柄，并同步覆盖 RX 块内未移交外层的 `$ctx.*` `owned ref` 返回值。

### `SR-2`：`createRef` 作用域插槽扩展 + RX 容器式 `<Provider ref="...">` 编译期单态化与 LIFO 销毁（前置：`SR-1` `[x]`，2 轨严格互斥并发）

- **轨 A（`*.state.zx` `createRef` 作用域级声明与 RX `<Provider ref>` Schema / 校验 / `zxc format`）**：
    - `--owns`: `packages/compiler/src/zx/frontend/parser/app_state/`, `packages/compiler/src/rx/{schema,steps.zig,analysis/app_state}/`, `packages/lint/src/`
    - 允许 `createRef<RefType>({ dispose })` 省略 `init` 声明纯作用域插槽（不在全局 `RootCell` 分配槽位），并打通带参 `createRef({ init: (arg: T) => ..., dispose })`；
    - 在 [spec.zx](../packages/compiler/src/rx/schema/tree/validate/spec.zx) 与 [steps.zig](../packages/compiler/src/rx/steps.zig) 为 `<Provider>` 增加 `"ref"` 属性（校验属性组合互斥：`ref` 仅可配可选 `value` 或 `args`，不得与 `capability`/`context`/`state` 混写），补齐 `zxc format` 属性排序与排版支持。
- **轨 B（RX `<Provider ref>` 证据传递单态化、所有权移交、`ProviderExit` `defer` 与安全拦截）**：
    - `--owns`: `packages/compiler/src/rx/analysis/{context,project,store,state_hooks}/`
    - 复用 `ProviderEnter` / `ProviderExit` 与 `rx/analysis/context/` 单态化克隆管线，将 `<Provider ref="..." value?={...} args?={...}>` 编译为块级局部实例初始化（或接管 `$ctx` `owned ref` 所有权并封闭后续 `$ctx` 访问）+ `defer dispose(inst)` + 子树 `useRef` 证据槽注入；
    - 静态拦截未覆盖的纯作用域 `useRef`、`<Provider ref>` 内 `useEffect` 悬垂捕获及 `<Parallel>` 外围非 `sync` 共享，同步更新 `TestTier` 指纹摘要。

### `SR-3`：三阶段自编译不动点、新 `stage0` 晋升与零泄漏端到端测试验收（前置：`SR-1` + `SR-2` `[x]`）

- 清缓存完成单分区 `ReleaseSmall` 三阶段自编译 `stage1 == stage2 == stage3` 逐字节一致且 3× 空闲隔离 `smoke_stage1.py` 耗时/RSS 达标后晋升新 `stage0`；
- 新增独立端到端测试套件（覆盖：局部多句柄 LIFO 逆序关闭、中间 `throw` 早退零泄漏、`loop` 每轮即时关闭、工厂函数 `return` 移交与失败 `errdefer`、显式提前 `dispose` 防二次关闭、可空与结构体嵌套 `owned ref`、RX 多层 `<Provider ref>` 跨子模块 `useRef` 与提前 `<Return />`/抛错逆序销毁，以及 `copy`/未覆盖/`useEffect` 悬垂/`<Parallel>` 非 `sync` 编译期拒绝负例）。

### `SR-4`：`zxc lint` 冗余手写清理提示与仓内规范文档同步（前置：`SR-3` `[x]`，不含官网）

- **轨 A（`--owns`: `packages/lint/src/`, `packages/test/tests/semantic_lint/`）**：在 `zxc` 单一事实源新增语义提示 `redundant-manual-ref-dispose-try`（当代码对局部 `owned ref` 手写 `const [err, v] = try ...` 仅为了在错误分支调 `dispose` 后原样重抛时，提示直接用 `try!` 或自然传播交由编译器自动回收），补齐正反例单测；
- **轨 B（`--owns`: `SKILL.md`, `rules/`, `docs/{zx_design_doc,rx_design_doc,zx_state_hooks_plan}.md`, `packages/test/tests/docs/`）**：同步更新仓内语言指南与设计文档（严格不触碰 `packages/website/`），确保文档示例检查全绿。

---

## 4. 量化验收标准

| 维度             | 验收硬指标                                                                                                                              |
| :--------------- | :-------------------------------------------------------------------------------------------------------------------------------------- |
| **语法侵入度**   | ZX **0 新增关键字**（普通 `const` 即自动管理）；RX 复用既有容器 `<Provider>` 仅扩充 `ref` 属性模式                                      |
| **运行时开销**   | **0 运行库、0 引用计数、0 动态表**；生成代码与手写 Zig `defer` / `errdefer` + 普通指针参数逐指令等价                                    |
| **资源零泄漏**   | 正常返回、分支提前 `<Return />`、`throw`/`try` 错误传播、`loop` 多轮迭代、`mut` 覆写 5 类路径下，销毁计数与打开计数严格 **1:1 且 LIFO** |
| **内存与安全性** | 二次关闭、关闭后读取、`copy(owned_ref)`、未覆盖作用域 `useRef`、`useEffect` 捕获短命 `ref`、非 `sync` 并发共享 6 类违规 100% 编译期拦截 |
| **构建与不动点** | 三阶段自编译逐字节一致，3× 空闲 `smoke_stage1.py` 墙钟 `<= 12.0s`、峰值 RSS 不回退，全套既有测试零回退                                  |
