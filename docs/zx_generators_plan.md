# ZX 生成器（`Seq<T>` / `yield`）执行计划

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **状态**：**G0–G1 已完成；2026-12-16 用户推翻 2026-12-12 暂缓决定，将 G2 拉取式与双向生成器 `Cursor<Y, R?, N?>` 置顶优先排期（紧随当前在途自举波次，先于剩余 `SH-1`..`SH-6`）**。
> **决策来源（用户 2026-12-10；2026-12-16 修订）**：2026-12-10 确立 ZX 生成器与 `yield` 路线（不引入 Go 式 `go f()` + channel）；2026-12-16 确认拉取式与双向生成器是 Effect-TS 风格高级特性的核心底座，决定完整实现并优先排期。
> **性质**：语言能力补齐。G1 为零新运行时的融合式生成器（`Seq<T>`）；G2 为零新运行时的无栈状态机与双向协程生成器（`Cursor<Y, R?, N?>`）。
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「语言能力补齐专项」与 [HANDOFF.md](自举执行计划/HANDOFF.md) §4，由 `/goal` 主控按 §9 排期。

---

## 1. 背景与证据（2026-12-10 盘点）

- ZX 目前有 `loop`、数组的 `.map`/`.filter`/`.reduce`/`.every`/`.some`（静态展开为普通循环）、Task 句柄，以及计划中的 `walk`（[私有函数与 walk 方案](zx_private_helpers_and_walk_plan.md)）和 `find`/`indexOf`（[联合分派/字面量/查找方案](zx_union_switch_literals_find_plan.md) C3），但**没有** `Seq<T>` 生成器 / `yield`。
- 结果是：“边生产边消费”的逻辑只能先把结果全部 `push` 进中间数组再消费，或者手写游标/状态机。
- 粗略规模（文本统计，仅作量级参考，准确数字由 G0 的编译器语义统计给出）：
    - ZX 源码中 `loop(` 调用约 4,264 处；同时含 `loop(` 与 `.push(` 的 ZX 文件约 1,224 个，是“构建中间数组”的上界；
    - 之前统计的约 495 个手写 `Phase`/`Action` 帧栈状态机，其中递归遍历类由 `walk` 处理，剩余的“增量产出”类是 G2 的潜在对象；
    - `compiler/src/zx/frontend/lexer` 有 68 个文件。但 parser 通过 `tokens[index + 1]` 做前瞻随机访问，token 表本身必须保留，**不能**想当然地把 lexer 改成拉取式生成器。

### G0 语义普查实测基线（2026-12-12，全仓 6 清单 `11,960` 可达模块）

| 规则类别                                                                |  总命中 | 按包分布                                                                | 主要命中目录 / 备注                                                                                                                                                                                                                                                             |
| ----------------------------------------------------------------------- | ------: | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `G1 single-pass-list`（`push` 构建单次遍历消费数组）                    |       6 | `compiler: 5`、`lint: 1`                                                | `compiler/src/zx/modules`（3）、`compiler/src/backends/zig`（2，含 `partition/layout/owners.zx`）、`lint/src/semantic/pipeline`（1）；前置 Ergonomics / P0 优化已提前消解大多数冗余中间数组                                                                                     |
| `G2 cursor-step`（游标步进 + 可空元素产出函数）                         |     162 | `compiler: 115`、`genz: 31`、`cli: 14`、`core: 2`                       | `compiler/src/zx/analysis`（71）、`compiler/src/rx/analysis`（40）、`genz/src/analysis/{iteration,uniqueness,statements,state}`；人工抽查 `cli/compilation/cache/write_entries.zx:12` 为真实游标，少数大配置初始化对象（如 `arguments/initial.zx:6`）带可选配置字段造成轻微噪声 |
| `G2 incremental-machine`（枚举阶段 `loop` + `push` 产出，排除树遍历栈） |      34 | `compiler: 21`、`cli: 5`、`genz: 4`、`pkgs: 4`                          | `compiler/src/zx/ownership`（15）、`compiler/src/rx/analysis`（5）、`genz/src/analysis/uniqueness`（3）、`cli/src/cli/project`（2）、`pkgs/src/workspace/edges`（2）                                                                                                            |
| **合计（去重 `196` 文件）**                                             | **202** | `compiler: 141`、`genz: 35`、`cli: 19`、`pkgs: 4`、`core: 2`、`lint: 1` | **G1 试点建议目录**：`compiler/src/zx/modules/semantic_cache` 或 `backends/zig/partition/layout`；待 G1 落地扩面后据实重算 G2 评估（§4）                                                                                                                                        |

## 2. 目标与边界

**目标**

1. 惰性流水线：生产者用 `yield` 产出，消费者用集合方法当场消费，不构建中间数组。
2. 零运行时、零闭包、零额外分配：G1 生成的代码与手写融合循环等价。
3. 与现有所有权模型一致：元素按“每轮借用”传递，需要保留时显式 `copy(...)`。

**不做**

- 不做异步生成器（`async function (...): Seq<T>`），也不做把生成器当作通用协程使用。
- 不放开递归：生成器不能直接或间接调用自身，树遍历继续使用 `walk`。
- 不开放用户泛型：序列类型 `Seq<T>` 是和 Task 同级的内建类型，类型参数全部推导。

### 2.1 目标改造场景与不适用边界

**4 类目标改造场景**

1. **零分配单次消费流水线（G1 `Seq<T>`）**：
    - _同函数内_：`loop` + `push` 构建局部数组后紧随单次集合链（`.filter`/`.map`/`.take`/`.takeWhile`/`.find`/`.some`/`.every`/`.reduce`）或单次顺序循环消费，数组不逃逸、无随机索引且不取 `.length`；
    - _跨私有函数/模块边界_：生产者函数仅 `push` 构建并返回 `T[]`，所有调用方均仅做单次流式或短路消费（尤其含 `.take`/`.find`/`.some`/`.every`）→ 改为返回 `Seq<T>` 并用 `yield` 惰性产出，消除中间数组与多余计算。
2. **大数据流、分块 I/O 与无限序列（G1 / G2）**：
    - 逐行/逐块扫描大文件、分页拉取、按块解包网络流、递增序列/组合枚举：结合能力字段传入，每次仅持有当前元素/分块，内存占用维持 O(1)，避免整批读入大数组后再二次遍历。
3. **替代手写游标与增量状态机（G2 `Cursor<T>`）**：
    - 双路/多路有序流归并、`zip` 并行步进、增量分块协议解析，以及手写 `Phase` 枚举 + `index` 游标结构体 + `next()` 步进返回可空元素的逻辑（对应 G0 普查的 `162` 处 `cursor-step` 与 `34` 处 `incremental-machine`），改用顺序 `if`/`loop` + `yield`，由编译器合成无栈状态机。
4. **多层嵌套数据摊平与组合（G1 `Seq<T>` + `yield ...`）**：
    - 嵌套循环将多个子数组/子序列 `push`/`append` 拼成扁平数组后仅单次消费，或在生成器内手写循环逐个转发现有生成器元素 → 改用 `yield ...sub(args)` 直接组合转发。

**明确不改造的场景（反例边界）**

- 需要随机访问（如 parser `tokens[i + 1]` 前瞻）、多次遍历、排序或提前读取 `.length` 的集合；
- 树 / DAG 的递归遍历（生成器禁止递归，继续使用内建 `walk`）；
- 对现成数组做简单 `.map`/`.filter`/`.reduce` 变换（直接调用集合方法，不为用而包一层生成器）。

## 3. Part G1：融合式生成器（第一阶段）

### 3.1 语法（试点阶段定稿；以下为基线草案）

```zx
// numbers/evens.zx
export type Input = {
    limit: u64
}

export default function (in: Input): Seq<u64> {
    loop({
        index: 0
    }, {
        while: state => state.index < in.limit,
        next: state => {
            yield state.index * 2
            state.index += 1
        }
    })
}
```

```zx
// numbers/sum_small.zx
import evens from "./evens"

export default function (in: Input): Output {
    const total = evens({ limit: in.limit })
        .filter(value => value % 3 != 0)
        .take(100)
        .reduce((sum, value) => sum + value, 0)

    return total
}
```

- 默认导出与文件内私有生成器一律使用普通 `function`，由返回类型 `Seq<T>`（含 `export type Output = Seq<T>` 时的 `: Output`；未来 G2 同步覆盖 `Cursor<T>`）判定；**明确拒绝** `function*` 与 `yield*`。`yield expr` 产出一个元素；`yield ...other(args)` 把另一个生成器的元素原样转发。
- 生成器可以有 `in` 输入（遵守 ZX 单输入规则），可以从输入字段接收能力句柄（[State 与 Hooks 方案](zx_state_hooks_plan.md) §7.3），用于“逐块读取大文件”这类有副作用的生产者。生成器体内**不能调用 hook**，也不能访问 `$store` 或声明 `requires`/`ensures` 契约，且禁止使用 `async function`。
- `Seq<T>` 终止操作（`reduce` / `every` / `some` / `find` / `findIndex` / `collect()`）直接返回结果值（`Acc` / `T?` / `bool` / `T?` / `u64?` / `T[]`），因为 `Seq<T>` 为不可存留、不可入元组的二等值，已在当前表达式处消耗完毕。

### 3.2 语义

1. **二等值**：生成器调用得到的 `Seq<T>` 必须在**同一表达式或紧随的单次使用**中被消费：
    - 中间操作：`map`、`filter`、`take`、`takeWhile`、`enumerate`；
    - 终止操作：`reduce`、`every`、`some`、`find`、`findIndex`、`collect()`（显式物化为数组）。
2. `Seq<T>` 不能存入变量后多次使用、不能作为返回值（生成器自身除外）、不能作为实参传给普通函数、不能存进对象或 State。违反任一条都是编译错误，并提示改用 `collect()` 或等待 G2。
3. **元素生命周期**：每个元素只在消费者的一轮中有效；要跨轮保留，必须显式 `copy(...)`（与 P0 机制 2 一致）。
4. **提前终止**：`take`、`find`、`some`、`every` 满足条件时，直接跳出生成器体内的所有 `loop`，不再继续生产。
5. **错误**：生成器体中的 `try` 错误沿消费者所在函数传播，与把生成器体内联到消费处的语义完全相同。
6. **求值顺序**：生产与消费交替进行（产出一个、消费一个），与手写融合循环一致；不会预先生产全部元素。

### 3.3 实现路线（零新运行时）

- **推式融合（push fusion）**：在分析器中把生成器体**内联**到消费处，每个 `yield e` 替换为“消费者处理一个元素的代码块”。中间操作在内联时组合成同一个代码块，终止操作把累积值放进外层 `loop` 状态。最终交给现有 `loop` 的 Iteration IR、所有权分析和 genz 路径，**不新增 `ExpressionKind`**。
- **提前终止**：复用 C3 `find`/`indexOf` 仿 `Some` 路径的“带 `break` 循环”降级。若 C3 尚未落地，G1 必须排在其后。
- **`yield ...expr`**：静态内联被转发的生成器；嵌套深度有编译期上限，防止代码膨胀。
- **体积控制**：每个消费处都会复制一份生成器体。编译器统计内联后的节点数，超过阈值时报错，提示使用 `collect()` 或拆分；`smoke_stage1.py` 的 13 MB 体积红线同样适用。
- **与 scratch 回收协同**：每轮产生的临时值天然适合 P0 机制 3 的“循环迭代级 scratch arena 回收”。

### 3.4 诊断

- `function*` 与 `yield*`：直接报编译错误并引导改用普通 `function (...): Seq<T>` 与 `yield ...expr`。
- `yield` 出现在非生成器函数中、出现在集合回调或嵌套 lambda 中：编译错误。
- `Seq<T>` 逃逸、重复消费：编译错误，span 指向逃逸点。
- 生成器递归（含经由 `yield ...expr` 的间接递归）：编译错误。
- 内联体积超限：编译错误，并给出估算节点数。

## 4. Part G2：拉取式与双向生成器（`Cursor<Y, R?, N?>` · 置顶优先实施）

> **排期修订（2026-12-16）**：2026-12-12 曾基于编译器源码抽样暂缓 G2；2026-12-16 用户明确指出拉取式与双向生成器是 Effect-TS 风格高级能力的核心底座，推翻暂缓结论，将其**置顶优先排期**（紧随当前在途波次之后、先于剩余 `SH-1`..`SH-6`）。

### 4.1 定位与核心价值（对标 Effect-TS，保持零运行时）

对比 [State 与 Hooks 方案 §1.4](zx_state_hooks_plan.md#14-与代数效应zioeffect-ts-的关系)，zray 已经用**直接风格**原生覆盖了 Effect-TS 的错误短路（`const [err, res] = try ...`）、依赖注入与替换（Effect Module 直调 + RX `<Provider>`）、资源作用域（`createRef`/`dispose`）及取消截止（`useSignal`/`useDeadline`）；但还有三类只能靠**可暂停/可恢复状态机**实现的高级能力，正是 G2 要补齐的核心：

1. **自定义命令/步骤解释器（Effect-TS 风格核心）**：纯 ZX 业务流程只管用 `const reply = yield Cmd.Read(path)` 顺序写出步骤，不碰任何副作用；测试时用几行纯 ZX 循环即可做 100% 确定性 Mock、拦截、审计与回放，生产环境交给 RX `<Loop>` + `<Switch>` 接入真实能力与 `State` 再把结果通过 `next(reply)` 喂回。
2. **拉取式流与多路归并**：支持把流停在半路并放进 `loop` 状态跨轮按需推进，实现双路有序 `merge`、`zip`、分页拉取与严格背压控制，内存占用维持 $O(1)$。
3. **增量分块协议解析**：来一块字节推进一步，跨暂停点自动保存局部变量，告别手写 `Phase` 枚举 + 游标字段样板。

与 Effect-TS 的关键差别在于：zray 不引入 Fiber 运行时、堆帧或 GC，整个 `Cursor` 及其 `yield ...` 子委托链在编译期静态展平为普通 Zig 栈上标记联合状态机，保持 Zero runtime 与 Zero copy。

### 4.2 类型与语法契约

- **1～3 个类型参数的统一 `Cursor` 内建类型**：
    - `Cursor<T>`（等价于 `Cursor<T, void, void>`）：单向拉取流；`c.next()` 返回 `[Cursor<T>, T?]`（`null` 表示结束）。
    - `Cursor<Y, R>`（等价于 `Cursor<Y, R, void>`）：带终值单向生成器；`c.next()` 返回 `[Cursor<Y, R>, $CursorStep]`，其中 `$CursorStep` 为编译器合成的结构化标签联合 `Yielded: Y | Done: R`。
    - `Cursor<Y, R, N>`：完整双向协程核心（`Y` = 每次 `yield` 产出的请求，`R` = `return` 终值，`N` = `next(reply)` 传回的恢复值）：
        - `c.start()`（0 参）：从函数入口执行到第一个 `yield` 或 `return`，返回 `[Cursor<Y, R, N>, $CursorStep]`（避免 JS 首次 `next()` 传哑参的缺陷，且兼容 `N` 本身为 `T?` 可空类型）；
        - `c.next(reply)`（`reply: N`）：将 `reply` 注入当前挂起的 `yield` 表达式并继续推进至下一个 `yield` 或 `return`，返回 `[Cursor<Y, R, N>, $CursorStep]`；
        - 已到达 `Done` 的状态再次调用 `start()`/`next()` 返回固定终值或编译期/运行期零分配终止哨兵。
- **表达式级 `yield` 与带返回值 `yield ...expr`**：
    - 允许作为右值与表达式子项使用：`const reply = yield req`（要求 `req: Y` 且表达式结果为 `N`；当 `N == void` 时禁止把 `yield` 当值读取，与 `Seq<T>` 一致）。
    - 子生成器委托返回值：`const sub_res = yield ...sub(args)` 将子生成器的 `Y` 原样向外转发、将外部传回的 `N` 原样向内透传，并在子生成器结束时求值为子生成器的终值 `R_sub`（要求 `Y`/`N` 类型兼容；直/间接递归仍为编译错误，`function*` 与 `yield*` 继续报错拒绝）。
- **典型写法示例（纯 ZX 命令工作流 + 驱动循环）**：

```zx
export type Cmd = { Read: string } | { Write: { path: string, text: string } }
export type Reply = { Text: string } | { Ok: bool }

export default function syncConfig(in: { src: string, dst: string }): Cursor<Cmd, bool, Reply> {
    const read_res = yield Cmd.Read(in.src)
    const content = match read_res {
        Reply.Text => read_res.Text,
        Reply.Ok => return false
    }
    const write_res = yield Cmd.Write({ path: in.dst, text: content })
    return match write_res {
        Reply.Ok => write_res.Ok,
        Reply.Text => false
    }
}
```

```zx
// 测试 Mock（纯 ZX）或生产 RX (<Loop> + <Switch>) 均按同一协议驱动：
const [c0, step0] = syncConfig({ src: "a.yaml", dst: "b.yaml" }).start()
const final_ok = loop(
    { cursor: c0, step: step0, done: false, result: false },
    {
        while: state => !state.done,
        next: state => {
            match state.step {
                Yielded => {
                    const reply = mockRun(state.step.Yielded)
                    const [next_c, next_s] = state.cursor.next(reply)
                    state.cursor = next_c
                    state.step = next_s
                },
                Done => {
                    state.done = true
                    state.result = state.step.Done
                }
            }
        },
        return: state => state.result
    }
)
```

### 4.3 零运行时编译架构与代码落点

1. **前端表达式解析（`packages/compiler/src/zx/frontend/`）**：
    - 在 `expressions/grammar/` 接入前缀表达式 `yield expr` 与 `yield ...expr`（复用 `body/grammar/yield.zx` 的 `yield*` 报错与 `StatementKind.Yield`/`YieldAll` 校验），允许 `const x = yield ...`、条件/`match` 分支内与调用实参中的 `yield`（`Seq<T>` 与普通非生成器函数体内禁止表达式级 `yield`）。
2. **语义类型解析（`packages/core/src/type_table/const.zx`、`packages/compiler/src/zx/analysis/semantic/resolving/{open_declaration,node}.zx`）**：
    - 放行 `Cursor` 1～3 个类型参数并合成 `$CursorStep`（新增 `cursor_step_label`，直接复用 `walk/step_types.zx` 的 `Kind.TaggedUnion` 构造与多模块同名合并模式）；**零新增 `TypeKind` / `ExpressionKind`**。
3. **无栈状态机降级（`packages/compiler/src/zx/analysis/analyzer/expressions/traversal/cursor/`）**：
    - **活跃变量分析与状态切分**：对 `Cursor` 函数体执行活跃变量分析，按每个 `yield` 挂起点切分状态变体 `Start` / `Suspend_0..k` / `Finished`，合成为单一 `Kind.TaggedUnion`（互斥挂起点的局部变量自然重叠复用槽位，零 `Optional` 膨胀、零堆帧）。
    - **`yield ...sub` 静态展平**：因为生成器调用图是无递归有限 DAG，父状态变体直接内联持有子 `Cursor` 的状态字段，外部一次 `next(reply)` 经静态状态分支直达当前最内层挂起点。
    - **普通 IR 与 `genz` 对接**：降级产出标准私有函数 IR（`init`、`start`、`step`），外层 `UnionMatch` 经现有 `genz` 降成普通 Zig `switch`，并直接享受 `genz` 唯一性分析与 FBIP 原地状态更新。
    - **错误传播**：`Cursor` 体内的 `try` 经现有 `error_effects` 自动归并到 `start()`/`next()` 的返回错误集中。
4. **仿射所有权与借用边界**：
    - `Cursor` 与 `Task` 同属**单所有权仿射值**（禁止 `copy(c)`、禁止二次消费、禁止存入 `State`/`Ref`、禁止跨越 `<Parallel>` 并发分支）；允许放入 `loop` 状态与 RX `<Loop>` 状态多轮推进。
    - **跨 `yield` 存活变量必须自持**：凡跨越任意 `yield` 存活的局部变量，标量按值存进状态，聚合值必须由状态独占持有（转移或显式 `copy(...)`），禁止携带临时只读借用视图或 `Ref` 句柄跨 `yield` 暂停（由所有权/借用校验在编译期精准拦截并提示 `copy(...)`），无需任何生命周期标注。
    - 若函数形参接收 `Cursor`，按调用点静态单态化，零虚表与动态分发。

### 4.4 二进制体积守卫（`<= 13.00 MB` 硬红线）

- 当前 `zxc-bootstrap` 为 `12.83–12.86 MB`（距 `13.00 MB` 红线余约 `140–170 KB`）。
- G2 实现必须最大限度复用 `walk/`、`generator/` 与 `step_types.zx` 公共辅助，控制编译器净增体积 `<= 120 KB`；每个子阶段必须实测 `smoke_stage1.py`，一旦接近 `12.95 MB` 立即先做一轮编译器瘦身再继续扩面，严禁放宽 `13.00 MB` 红线。

### 4.5 分阶段实施清单（先试点再扩面）

1. **`G2-1`（单向 `Cursor<T>` 试点）**：表达式级 `yield` 解析、`Cursor<T>` 类型解析、单模块私有函数无栈标签联合状态机降级、单所有权防复制校验，以及 `packages/test/tests/generators/cursor/` 等价性 / `CountingAllocator` 零分配 / 反例测试（自举源码零使用）。
2. **`G2-2`（双向 `Cursor<Y, R, N>` 核心）**：支持 `Cursor<Y, R>` 与 `Cursor<Y, R, N>`、`$CursorStep`（`Yielded`/`Done`）、`start()`/`next(reply)`、表达式级 `const v = yield req`、分支与嵌套 `loop` 活跃变量打包、`try` 错误透传，以及 Effect-TS 风格纯 ZX Mock 解释器端到端测试。
3. **`G2-3`（跨模块、带返回值 `yield ...sub` 与 RX 驱动）**：打通跨模块导出 `Cursor`（含 RX 混合工程）、`const r = yield ...sub(args)` 静态展平委托，以及 RX `<Loop>` + `<Switch>` 驱动 `Cursor` 对接真实能力与 `State` 的端到端测试。
4. **`G2-4`（Tier 2 三阶段晋升与端到端冷测）**：执行一次 Tier 2 三阶段不动点（`stage1 == stage2 == stage3`）固化新 `stage0`，同步补齐 `calc.zx` 与自举全冷 `zray -> bin` 实测数据。
5. **`G2-5`（Lint 收口、试点迁移与文档同步）**：清洗 `prefer-cursor-step` 配置初始化对象误报并启用 `prefer-cursor-step` / `prefer-cursor-machine`，在合适纯 ZX 场景完成 1 处试点迁移并实测无耗时/RSS/体积回退，最后同步 §10 文档。

## 5. 与已排期方案的关系

| 方案                                                    | 关系                                                                                |
| ------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| `loop` 与集合方法                                       | G1 复用其静态展开与 Iteration IR                                                    |
| C3 `find`/`indexOf`/`append`                            | G1 的提前终止复用其“带 `break` 循环”降级，**G1 排在 C3 之后**                       |
| `walk` B-1                                              | G2 复用“编译器合成显式状态”基础设施，**G2 排在 `walk` B-1 之后**；树遍历仍用 `walk` |
| P0 机制 2（显式 `copy`）/ 机制 3（迭代级 scratch 回收） | 元素生命周期规则与临时值回收直接沿用                                                |
| State 与 Hooks                                          | 生成器不能调用 hook；能力从输入字段接收；`Seq`/`Cursor` 不能进入 State              |
| ergonomics / 整数拓宽等                                 | 无依赖，可合并进同一次 Tier 2 晋升                                                  |

## 6. 自举顺序硬约束

自举源码（`compiler`/`genz`/`core`/`lint`/`cli`）由固定 `stage0` 编译，当前 `stage0` 不认识 `yield` / `Seq` / `yield ...expr`。因此：

1. 先在编译器中实现并通过 `packages/test` 套件（自举源码零使用）；
2. 执行 Tier 2 三阶段不动点并晋升新 `stage0`（优先与其它语言能力方案合并为同一次 Tier 2）；
3. 晋升之后，自举源码才允许使用，存量迁移才能开始。

## 7. 测试与验收

- `packages/test/tests/generators/**`：
    - **等价性**：每个用例同时提供生成器写法和手写融合循环写法，运行结果逐字节一致；
    - **零分配**：融合流水线用 `CountingAllocator` 断言不分配中间数组；
    - **提前终止**：`take`/`find` 之后，生产者不再执行（用计数探针验证）；
    - **嵌套 `yield ...expr`、错误传播、能力字段**；
    - **反例**：`Seq` 逃逸、重复消费、递归、`yield` 位置非法、内联体积超限。
- 性能：`smoke_stage1.py` 默认红线（RSS ≤ 1200 MB、墙钟 ≤ 12s、体积 ≤ 13 MB），严禁放宽。
- 所有权：`ZXC_CHECK_OWNERSHIP` 计数不得增加。

## 8. Lint 提示规范与存量迁移原则

### 8.1 语义 Lint 规则设计

所有规则均基于编译器 AST / 类型 / IR 信息实现于 `packages/lint/src/semantic/generator/`（**严禁正则**），默认级别为非阻断 `warning`（语法/逃逸/递归等硬约束仍由编译器直接报错）：

| 规则 ID                         | 性质                                                | 触发条件                                                                                                                                                               | 提示动作                                                       |
| ------------------------------- | --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| `prefer-generator-single-pass`  | 正面引导（G1，G0 已实现基线 `single-pass-list`）    | 同函数内 `loop` + `push` 局部数组无随机索引 / `.length` / 逃逸，且仅被单次集合变换或顺序循环消费                                                                       | 提示提取为私有 `function (...): Seq<T>` + `yield` 消除中间数组 |
| `prefer-generator-producer`     | 正面引导（G1 扩展）                                 | 私有函数/内部生产者仅通过 `loop` + `push` 构建并返回 `T[]`，所有调用点均仅做单次流式或短路消费（`.take`/`.find`/`.some`/`.every`/`.reduce` 等）且不索引/不取 `.length` | 提示改返回 `Seq<T>` 并使用 `yield` 惰性产出                    |
| `prefer-yield-spread`           | 正面引导（G1）                                      | 在 `Seq<T>` 生成器内循环原样转发另一生成器（或先 `.collect()` 再循环 `yield`），或嵌套循环 `push`/`append` 摊平多个子数组后仅单次消费                                  | 提示改用 `yield ...other(args)` 直接组合转发                   |
| `prefer-cursor-step`            | 正面引导（G2，G0 已实现基线 `cursor-step`）         | 函数推进游标索引/偏移并返回 `[NextState, T?]` 或含可空元素的结果对象（须先过滤带可选配置字段的纯初始化对象误报，如 `arguments/initial.zx`）                            | 提示改用 `Cursor<T>` 生成器                                    |
| `prefer-cursor-machine`         | 正面引导（G2，G0 已实现基线 `incremental-machine`） | 排除树遍历栈的显式枚举 `Phase` 状态机 `loop` 增量 `push` 产出                                                                                                          | 提示改用 `Cursor<T>` 生成器                                    |
| `generator-unnecessary-collect` | 反模式纠偏（G1）                                    | 调用生成器后未经过任何中间操作（`filter`/`map`/`take`/`takeWhile`/`enumerate`）直接 `.collect()`，且生产者全部调用点均仅物化                                           | 提示直接返回数组或将消费融合进流水线，避免多余 `Seq<T>` 包装   |
| `generator-trivial-passthrough` | 反模式纠偏（G1）                                    | 生成器体仅对单一输入数组做顺序 `loop` 原样 `yield arr[i]`（无过滤、无短路、无多源组合）                                                                                | 提示直接对数组调用集合方法，无需包装生成器                     |

### 8.2 分阶段启用策略（防无效噪音）

- **G1 晋升 `stage0` 前**：仅通过 `ZXC_REPORT_GENERATOR_CANDIDATES` 离线普查输出，不接入常规 `zxc lint`（避免语法尚未可用时产生无法消除的告警）。
- **G1 晋升 `stage0` 后**：参照 `packages/cli/src/cli/shortcuts.zig` 语义 lint 接入方式，在常规 `zxc lint` 中以 `warning[generator]: ...` 仅启用 G1 组 5 条规则（`prefer-generator-single-pass`、`prefer-generator-producer`、`prefer-yield-spread`、`generator-unnecessary-collect`、`generator-trivial-passthrough`）。
- **G2 评估通过并晋升 `stage0` 后**：先清洗 `cursor-step` 配置初始化对象误报，再在常规 `zxc lint` 中启用 G2 组 2 条规则（`prefer-cursor-step`、`prefer-cursor-machine`）。

### 8.3 存量迁移原则

- **G0 语义统计**（不需要新 `stage0`，可任意插入）：基于编译器语义信息，输出两类候选报告：
    1. “只为一次遍历而构建的局部数组”：在函数内通过 `push` 构建、恰好被消费一次、不逃逸；
    2. “增量产出型手写游标/状态机”。
       报告先作为 warning，不阻断构建。
- G1 晋升后，按目录试点迁移：一次一个目录，端到端改写，删除中间数组构建代码，量化文件数、行数、峰值 RSS 和体积，不留双轨。
- 改写一律由语义 lint 识别 + span 级结构化改写，**严禁正则**。
- 不为了使用生成器而改写本来就需要随机访问的数据结构（例如 parser 的 token 表）。

## 9. 分阶段排期（G0–G1 已完成；G2-1..G2-5 置顶优先执行）

| 阶段    | 内容                                                                                           | 前置                        | 是否需要新 `stage0`    |
| ------- | ---------------------------------------------------------------------------------------------- | --------------------------- | ---------------------- |
| G0      | 语义统计报告（两类候选，已完成）                                                               | 无                          | 否                     |
| G1      | 融合式生成器语言能力 + `packages/test` 套件（已完成）                                          | P0 收口、C3 落地            | 是（`w350-stage3`）    |
| G1 迁移 | 接入常规 `zxc lint` + 试点扩面（已完成）                                                       | G1 晋升                     | —                      |
| G2-1    | 单向 `Cursor<T>` 试点：表达式 `yield` 解析、单模块无栈状态机与仿射校验 + `test` 套件           | **置顶优先（先于剩余 SH）** | 否（自举源码零使用）   |
| G2-2    | 双向 `Cursor<Y, R, N>`、`start()`/`next(reply)`、`$CursorStep`、存活打包与 Effect-TS Mock 测试 | `G2-1`                      | 否（自举源码零使用）   |
| G2-3    | 跨模块导出 `Cursor`、带返回值 `yield ...sub` 静态展平与 RX `<Loop>`/`<Switch>` 驱动端到端测试  | `G2-2`                      | 否（自举源码零使用）   |
| G2-4    | Tier 2 三阶段不动点晋升新 `stage0` + 端到端冷构建 `zray -> bin` 实测                           | `G2-3`                      | 是（单一 Tier 2 窗口） |
| G2-5    | 清洗 `cursor-step` 误报、启用 G2 lint、1 处试点迁移并同步规范文档                              | `G2-4`                      | —                      |

**优先排期说明**：自 2026-12-16 起，`G2-1` → `G2-5` 置顶为最高优先级队列，紧随当前在途自举波次完成后立即执行，优先于剩余 `SH-1`..`SH-6`。

## 10. 落地后必须同步的文档

`zx_design_doc.md`（语法白名单与类型）、`rules/代码规范.md`（同步 4 类改造场景、不适用边界与已启用 lint 规则）、`rules/RX开发约定.md`、`packages/skills/rx/编码约定.md`（集合工具、4 类适用场景与反例章节；未落地晋升 `stage0` 前不写入 `packages/skills/`，遵循 `rules/文档分工.md`）、本方案状态与 [todos_self_hosted.md](todos_self_hosted.md) 勾选。

## 11. 完成判据

- G1：§7 套件全绿；新 `stage0` 晋升；至少一个目录完成试点迁移且指标无回退；文档同步（已完成）。
- G2：`Cursor<T>` / `Cursor<Y, R>` / `Cursor<Y, R, N>` 与 `yield ...` 静态展平零运行时套件全绿（含 Effect-TS 风格纯 ZX Mock 与 RX 真实能力双驱动用例）；`smoke_stage1.py` 守住 `<= 13.00 MB`；`G2-4` 晋升新 `stage0` 并补测 `zray -> bin`；清洗并启用 G2 lint + 完成 1 处试点与 §10 文档同步。

## 12. 结论记录：不引入 Go 式 goroutine + channel

2026-12-10 讨论结论：**不引入 `go f()` 与 channel**。

1. **需要运行时**：可增长栈、抢占式调度、网络轮询器属于专用运行时，违反零运行时红线。
2. **非结构化并发**：`go f()` 开出后无人负责，容易泄漏、遗漏等待、丢失错误。zray 已有结构化并发（RX `<Parallel>`/`<Task>`、ZX Task 句柄只能等待或取消一次），这是更好的模型。
3. **与 State 模型冲突**：随处开协程加共享通道，会绕过“快照读 + 事务提交”和编译期 effect 冲突检查。

**goroutine 的收益改用以下方式获得**：

- **海量并发连接**：现有代码已使用 Zig 0.17 的 `std.Io`（如 `std.Io.Threaded`、`std.Io.Mutex`）。`std.Io` 把阻塞 I/O 与并发抽象为可替换后端，后续可由编译器或宿主选择事件驱动后端（io_uring / kqueue），业务代码不变。这属于 Zig 标准库，不是 zray 专用运行时。该方向记为 Gateway 性能候选，待 State 方案 S5 多线程基准有数据后再评估，必要时单独立项。
- **任务间传数据**：结构化汇合（`Parallel` 结果）+ State + Listener；生产者/消费者流水线由本方案 G1/G2 覆盖。
- **超时与取消**：State 方案中的 `useSignal` / `useDeadline`。
