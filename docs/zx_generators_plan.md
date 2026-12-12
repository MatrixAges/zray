# ZX 生成器（`Seq<T>` / `yield`）执行计划

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **状态**：**G0（`202` 命中 / `196` 文件）+ G1（`Seq<T>` / `yield` / `yield ...expr`，`w350-stage3` 晋升）+ G1 5 条 `warning[generator]` 语义 lint + 试点/扩面迁移（`encode.zx` / `emit_origins.zx` / `owners.zx` / `inspect.zx`）+ G2 评估（结论：暂缓 G2 `Cursor<T>`，见 §4.1）均已完成；当前主线转入 [State 与 Hooks 方案](zx_state_hooks_plan.md) S0**。
> **决策来源（用户 2026-12-10）**：ZX 缺少类似 TS 的 generator / `yield` 能力，确认写成独立方案并排期。同日讨论结论：**不引入 Go 式 `go f()` + channel**（理由见 §12）。
> **性质**：语言能力补齐。G1 为零新运行时的融合式生成器；G2 为拉取式生成器，需要先过 G1 后的数据评估关口才实施。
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

## 4. Part G2：拉取式生成器（评估后实施）

**适用场景**：调用方分多次拉取，例如增量解析分块到达的输入，或者在 `loop` 的多轮之间逐个取值。

**基线设计**

- 新增内建类型 `Cursor<T>`：生成器调用的另一种形态，作为**仿射值**（唯一所有者，不可复制）；`cursor.next()` 返回 `[Cursor<T>, T?]`，与 ZX 集合 API 的不可变返回风格一致。
- 允许放进 `loop` 状态，在多轮之间推进；不允许存进 State 或 Ref，不允许跨越请求边界，不允许被并发分支共享。
- **降级**：无栈协程变换。跨 `yield` 存活的局部变量提升为编译器合成的状态结构字段，按挂起点切分为若干状态。生成代码中的状态分派属于生成物，不受“手写 Zig 操作码 switch”门禁约束；优先复用 `walk` B-1 “编译器合成显式状态 + Iteration IR”的基础设施。
- **借用跨挂起点**：状态结构中引用的数据，其生命周期必须覆盖 `Cursor` 的整个存活期。编译器拒绝把引用了更短生命周期数据的局部变量带过 `yield`，并提示 `copy(...)`。

**评估关口（G1 完成后）**：用 G0 统计和 G1 落地后的剩余候选数量决定是否实施 G2。结论（实施 / 暂缓 / 放弃）及数据写回本节，再更新排期。

### 4.1 评估结论（2026-12-12 实测数据：暂缓实施）

基于 `w352-stage1` 对 G1 试点扩面迁移后的 `ZXC_REPORT_GENERATOR_CANDIDATES` 实测普查及跨包源码抽样核验，结论为**暂缓实施 G2 `Cursor<T>`**（继续保留 G2 规则 `prefer-cursor-step` / `prefer-cursor-machine` 关闭状态，主线转入 [State 与 Hooks 方案](zx_state_hooks_plan.md) S0）：

1. **Post-G1 实测剩余数据（编译器核心 4 清单 `main`/`execution`/`io`/`host` + G0 `cli`/`pkgs` 基线）**：
    - `G1 single-pass-list` 从 `6` 降至 **`1`**（仅余 `compiled_context.zx` 插入排序，属 §2.1 明确不改造边界）；
    - 编译器 4 清单剩余去重候选：`G2 cursor-step` = **`163`**（`zx: 87`、`rx: 43`、`genz: 31`、`core: 2`），`G2 incremental-machine` = **`24`**（`zx: 15`、`rx: 5`、`genz: 4`）；叠加未改动的 `cli`（G0 基线 `14` cursor / `5` machine）与 `pkgs`（G0 基线 `0` cursor / `4` machine）。
2. **人工抽样分类核验（跨 5 包实读 9 份典型源码）**：
    - **RX `<Loop>` 编排步进处理器（占比最高）**：如 `cli/compilation/cache/write_entries.zx`（返回 `pending?: Effect` 交由外层 RX `<Loop>` 执行异步/I/O）、`genz/analysis/consumer/read/step.zx`、`genz/analysis/iteration/result/apply/advance_read.zx`、`rx/dependency_graph/reference/tree/next.zx`。这些函数依赖 RX `<Call>`/`<If>`/`<Loop>` 控制流让渡，本就属于 RX 职责，无法下沉为纯 ZX `Cursor<T>`。
    - **哈希表 / 驻留池与表扩容状态操作**：如 `core/bytes/index/claim.zx`（返回 `{ index, previous? }`）、`core/integer/index/remove.zx`、`zx/ownership/layout/project/ensure.zx`（`Phase.Ensure`/`Phase.Grow` 表增长状态），均非流式序列。
    - **显式工作栈抽象解释与枚举早退循环**：如 `zx/ownership/runtime/execute/branches/binary.zx`（`WorkAction` 工作栈）、`rx/analysis/inference/resolve/walk.zx`、`rx/analysis/gateway/routes/conflicts.zx`（`Issue` 冲突标记循环）、`genz/analysis/uniqueness/sites/classify/push_repeated.zx`（定长数组填充），均适合保留显式栈或普通 `loop`。
3. **成本-收益与体积红线权衡**：
    - 经清洗 RX 步进处理器、哈希表操作与初始化配置结构体后，全仓真实迫切需要多轮拉取 `Cursor<T>` 且无法用 G1 `Seq<T>`、`walk` 或 RX `<Loop>` 清晰表达的纯 ZX 场景极少；
    - 引入仿射 `Cursor<T>` 需新增无栈协程 CPS 切分、跨 `yield` 借用检查与新一轮 Tier 2 晋升，而当前 `zxc-bootstrap` 为 `12.22 MB`（距 `13.00 MB` 红线余 `0.78 MB`），体积极度宝贵，优先投向架构收益显著更高的 **State 与 Hooks 重设计（S0–S6）** 与 **`SH-Phase 0..5.2` 终局自举**。
4. **重启触发条件**：仅当后续应用/标准库场景（如流式 HTTP/JSON 分块解析、多路有序流 `merge`/`zip` 或 S5+ Gateway 流式 I/O）出现经核验 `>= 15` 处真实多轮拉取纯 ZX 迭代器需求时，再重启 G2 与 G2 组 lint 规则。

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

## 9. 分阶段排期（全部待实现）

| 阶段    | 内容                                                                            | 前置                    | 是否需要新 `stage0`      |
| ------- | ------------------------------------------------------------------------------- | ----------------------- | ------------------------ |
| G0      | 语义统计报告（两类候选）                                                        | 无                      | 否，可在任意两波之间插入 |
| G1      | 融合式生成器语言能力 + `packages/test` 套件（自举源码零使用）                   | P0 收口、C3 落地        | 是（并入合并 Tier 2）    |
| G1 迁移 | 接入常规 `zxc lint`（G1 组 5 条引导/反模式规则）+ 单目录试点 → 按报告逐目录扩面 | G1 晋升                 | —                        |
| G2 评估 | 依据数据写回 §4 的结论                                                          | G1 迁移试点完成         | —                        |
| G2      | 拉取式生成器 + 清洗 `cursor-step` 误报后启用 G2 组 lint 规则（仅在评估通过后）  | `walk` B-1、G2 评估通过 | 是                       |

**顺延位置**：G1 排在 C3 与 `walk` B-1 之后、[State 与 Hooks 方案](zx_state_hooks_plan.md) S0 之前。G1 是小型独立功能波，不与 State 方案任何阶段混入同一未提交工作树。

## 10. 落地后必须同步的文档

`zx_design_doc.md`（语法白名单与类型）、`rules/代码规范.md`（同步 4 类改造场景、不适用边界与已启用 lint 规则）、`rules/RX开发约定.md`、`packages/skills/rx/编码约定.md`（集合工具、4 类适用场景与反例章节；未落地晋升 `stage0` 前不写入 `packages/skills/`，遵循 `rules/文档分工.md`）、本方案状态与 [todos_self_hosted.md](todos_self_hosted.md) 勾选。

## 11. 完成判据

- G1：§7 套件全绿；新 `stage0` 晋升；至少一个目录完成试点迁移且指标无回退；文档同步。
- G2：评估结论已写回 §4；若实施，则同样满足套件、晋升、试点与文档四项。

## 12. 结论记录：不引入 Go 式 goroutine + channel

2026-12-10 讨论结论：**不引入 `go f()` 与 channel**。

1. **需要运行时**：可增长栈、抢占式调度、网络轮询器属于专用运行时，违反零运行时红线。
2. **非结构化并发**：`go f()` 开出后无人负责，容易泄漏、遗漏等待、丢失错误。zray 已有结构化并发（RX `<Parallel>`/`<Task>`、ZX Task 句柄只能等待或取消一次），这是更好的模型。
3. **与 State 模型冲突**：随处开协程加共享通道，会绕过“快照读 + 事务提交”和编译期 effect 冲突检查。

**goroutine 的收益改用以下方式获得**：

- **海量并发连接**：现有代码已使用 Zig 0.17 的 `std.Io`（如 `std.Io.Threaded`、`std.Io.Mutex`）。`std.Io` 把阻塞 I/O 与并发抽象为可替换后端，后续可由编译器或宿主选择事件驱动后端（io_uring / kqueue），业务代码不变。这属于 Zig 标准库，不是 zray 专用运行时。该方向记为 Gateway 性能候选，待 State 方案 S5 多线程基准有数据后再评估，必要时单独立项。
- **任务间传数据**：结构化汇合（`Parallel` 结果）+ State + Listener；生产者/消费者流水线由本方案 G1/G2 覆盖。
- **超时与取消**：State 方案中的 `useSignal` / `useDeadline`。
