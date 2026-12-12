# ZX 文件内私有纯函数 + 内建结构化遍历原语 `walk` 执行计划

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **性质**：两项**语言能力补齐**，都不新增运行库，也不新增 RX 标签。
> **决策来源（用户 2026-12-10 拍板）**：
>
> 1. 保留规范“短 helper 留在所属文件内”，同时**允许不导出的文件内私有纯函数**，让这条规范在 ZX 里真正可以遵守。
> 2. **不改“全局零递归”宪法**，新增一个**内建的结构化遍历原语**，由编译器自动生成显式栈，取代手写的帧栈状态机。
>    **宪法修订范围**：[deepthink_optimization.md](deepthink_optimization.md) 中的“一文件一函数”改为“**一文件一公开函数，允许文件内私有纯函数（文件内调用无环）**”。“全局严格无环（零递归）”“无用户自定义泛型”“固定 20 个 RX 标签”三条**保持不变**。
>    **排期约束**：两项都是**功能实现波**，与 P0 生命周期、ABI、性能波分离，彼此之间也分波实施（先 Part A 再 Part B，因为 B 的 `step` 拆分可以直接用到 A 的私有函数）。与已排期方案的衔接见 §5。
>    **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「语言能力补齐专项」与 [HANDOFF.md](自举执行计划/HANDOFF.md) §4，由 `/goal` 主控自行安排波次。

---

## 1. 背景与证据（2026-12-10 全仓审计）

统计口径为 `git ls-files` 中 `packages/` 下的已跟踪源码：11,901 个 `.zx` 实现文件、约 57.4 万行。

| 问题                     | 证据                                                                                                                                                                                                                       |
| ------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 文件内不能写任何辅助函数 | 解析器硬性要求 “imports and types must precede the single default function”（[parser/program/const.zx](../packages/compiler/src/zx/frontend/parser/program/const.zx)）；全仓局部 lambda 绑定和具名函数都是 0 处            |
| 微碎片                   | 2,646 个文件 ≤15 行（其中 2,012 个是函数文件，例如 `rx/analysis/program/statements/traversal/scope_restore.zx` 全文只有 `return in[in.length - 1]`）；平均每文件 3.6 个 import；3,687 处 ≥4 层 `../`                       |
| 规范与语言矛盾           | “短 helper 留在 owner 内”在当前 ZX 下无法遵守（任何 helper 都必须单独成文件）                                                                                                                                              |
| 写不出递归               | 默认函数没有名字，加上全局无环导入，连自递归都无法表达，所有树遍历都退化成手写显式栈状态机                                                                                                                                 |
| 手写状态机的规模         | 表达式分析器 [traversal](../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/model.zx) 有 22 个分类帧栈、约 48 个 `Action`；495 个文件使用 `Phase`/`Action` 状态机；286 个文件手写 `frames/stack` 压栈出栈 |

主要手写状态机目录（行数 / 文件数）：

| 目录                                                      |    行 | 文件 |
| --------------------------------------------------------- | ----: | ---: |
| `compiler/src/zx/analysis/analyzer/expressions/traversal` | 7,342 |   88 |
| `genz/src/printer`                                        | 5,093 |   53 |
| `genz/src/analysis/uniqueness/order`                      | 3,919 |   49 |
| `compiler/src/zx/ir/canonical/scopes`                     | 2,947 |   33 |
| `compiler/src/zx/frontend/parser/body`                    | 2,373 |   32 |
| `compiler/src/rx/syntax/document`                         | 2,178 |   40 |
| `genz/src/analysis/statements/traversal`                  | 2,176 |   48 |
| `compiler/src/zx/analysis/analyzer/statements/traversal`  | 1,123 |   14 |

S3 设想的“标准 `{ phase, node }` 双阶段帧”只适用于同构树。异构 AST 一上来，帧类型就会膨胀（22 种）。每增加一种节点，都要同时改 Action 枚举、帧结构、入栈点和出栈点，没有任何编译期保证。

---

## Part A：文件内私有纯函数

### A.1 语法

```ts
import type { Scope } from "./model"

export type Input = Scope[]

export type Output = Scope

export default function (in: Input): Output {
    return lastOf(in)
}

function lastOf(scopes: Scope[]): Scope {
    return scopes[scopes.length - 1]
}
```

### A.2 语义规则

1. **不导出**：私有函数不能加 `export`，不能被其他文件 `import`，RX 的 `Call fn="模块.函数"` 也不能指向它，否则编译报错。每个文件仍然恰好有**一个公开默认函数**（纯类型文件不变）。
2. **位置**：私有函数写在 `export default function` **之后**，按“主函数在前、helper 在后”自上而下阅读，由 `zxc fmt` 排序、`zxc lint` 检查。
3. **参数**：允许 1–3 个具名位置参数；≥4 个参数时必须收束为单个对象参数（与 [代码规范.md](../rules/代码规范.md) 的 `args` 规则一致）。参数和返回值都必须写类型注解。
4. **纯度与能力**：和默认函数完全一样：不可变绑定、可以用 `loop`/`match`/集合变换/`walk`、可以调用已导入的函数和同文件的其他私有函数；**不能**使用 Store setter、数据库 effect 或任何 Call 注入的句柄（这些只属于默认函数）；不捕获外部状态（顶层声明本来也没有可捕获的东西）。
5. **文件内无环**：私有函数之间、私有函数与默认函数之间的调用图必须无环。**禁止自调用和互相调用**，否则报错 `private function call cycle`。这样全局 DAG 只是粒度从“函数”变成“文件内函数”，“零递归”宪法保持不变。
6. **使用约束**：未被使用的私有函数报错（并入 `unref` 检查）。如果某个 helper 被两个以上文件需要，应当提升为独立模块；因为私有函数本来就不能被导入，这条约束天然成立。
7. **规模信号**：文件行数沿用现有 240 行 lint 上限。私有函数数量不设硬上限，但 `zxc lint` 在超过 6 个时给出提示，提醒按职责拆到同名目录。

### A.3 实现要点

- **前端**：解析器放宽 `default_function_message` 的约束，接受默认函数后面的 `function name(...)` 声明。AST 增加私有函数节点（如有必要，仿照现有函数描述符增加一个可见性位）。
- **分析器**：函数表登记私有函数，可见性为文件内。名字解析时先查文件内私有函数，再查导入。调用图校验新增文件内环检测。
- **所有权与唯一性**：私有函数和普通函数一样生成摘要，不需要特殊路径。
- **genz**：私有函数生成为该模块 Zig 文件内的非 `pub fn`，内联和 SROA 策略与跨文件 DAG 内联一致，不额外生成 ABI、facade 或入口。
- **增量缓存**：私有函数签名和函数体只计入**本文件实现指纹**，不计入公开签名指纹。只改私有函数时，不应让依赖方重新分析。这一点需要用测试锁定。
- **RX**：`Call fn` 解析时拒绝指向私有函数；RX 推导不需要感知私有函数。
- **lint/fmt**：排序、未使用检查、环检测提示、命名（`camelCase`）。

### A.4 存量处理原则

- **严禁机械合并**：不能为了降低文件数把无关文件拼在一起。只吸收**单一消费者**的微文件，即模块图中入度为 1、且语义上就是调用方实现细节的 helper。候选清单由编译器模块图导出（入度 = 1 且 ≤ 30 行），不能凭文件名猜。
- 吸收后被吸收文件要物理 `git rm`，调用方改为私有函数调用，同步清理 import。
- 先选 1 个目录试点（推荐 `compiler/src/rx/analysis/program/statements/traversal`），量化文件数、行数、import 数、编译耗时、RSS、产物体积，确认无回退后再扩面。

---

## Part B：内建结构化遍历原语 `walk`

### B.1 设计目标

用一个内建原语表达“前序准备 → 依次访问子节点（后一个子节点的上下文可以依赖前面子节点的结果）→ 后序汇总”的树/DAG 遍历。由**编译器生成显式栈**，用户源码中不出现帧栈、`Action`/`Phase` 枚举，也不出现递归。

### B.2 语法（试点阶段定稿；以下为基线草案）

```ts
const result = walk({
    state: in.state,        // S：全程线程化的累积状态（如表、诊断）
    node: in.root,          // N：根节点 id（标量或 id 包装类型）
    context: in.expected,   // C：根节点的继承上下文（如期望类型）
    local: empty_local      // L：每个新帧的局部初值
}, {
    step: frame => {
        // frame: { state: S, node: N, context: C, local: L, values: V[] }
        // values = 本帧已完成子访问的结果（按访问顺序，零拷贝切片）
        return {
            state: ...,
            local: ...,
            next: Walk.Visit({ node: child, context: child_context })   // 下潜一个子节点
            // 或 next: Walk.Done(value)                                  // 本帧完成，产出 V
        }
    }
})
// result: { state: S, value: V }
```

- `Walk.Visit` / `Walk.Done` 是**内建的标签联合构造器**，类型参数全部从实参推导，不开放用户泛型。
- 同一帧可以多次返回 `Visit`，依次访问多个子节点。每个子节点完成后，它的值追加到本帧的 `frame.values`，然后**再次调用同一帧的 `step`**。因此“右操作数的期望类型取决于左操作数的结果”这类依赖可以直接表达：`match frame.values.length { 0 => Visit(left), 1 => Visit(right, ctx = frame.values[0]...), _ => Done(...) }`。
- 按节点种类分派时，直接在 `step` 内 `match` 节点种类，调用本文件私有函数（Part A）或已导入的模块，不需要拆状态机文件。

### B.3 语义

1. 初始时压入根帧（`local` = 初值，`values` = 空）。
2. 每轮取栈顶帧调用 `step`：
    - 返回 `Visit(child)`：保存本帧更新后的 `local`，压入子帧（子帧 `local` = 初值）；
    - 返回 `Done(v)`：弹出本帧，把 `v` 追加到父帧的 `values`；如果弹出的是根帧，结束并返回 `{ state, value: v }`。
3. `state` 在所有帧之间单线程传递，同一时刻只有一个所有者，所以 uniqueness 分析可以证明它能原地更新。
4. `step` 遵守 `loop` 回调的全部约束：纯函数、只读访问外层依赖、不修改外层绑定、不逃逸。
5. **终止性**与 `loop` 相同，由业务数据保证。可选字段 `limit: u64` 设定最大栈深，超出时作为运行时错误 `WalkDepthExceeded` 走 Runtime 错误通道，**禁止**被宿主重映射为 OOM。
6. 源码层面仍然**没有递归**，函数调用图仍然是 DAG，“零递归”宪法不变。

### B.4 实现路线

- **B-1（零新 IR，试点）**：分析器识别内建 `walk`。在 `state/context/local/node` 和 `Done` 载荷类型推导完成后，合成等价的 Iteration IR，也就是与 `loop` 相同的 IR：
    - loop 状态为 `{ state, frames: { node, context, local, base }[], values: V[], result?: V }`；
    - `values` 是**扁平值栈**，每帧记录 `base` 偏移，`frame.values` 用零拷贝 `slice(base)` 提供，帧弹出时截断到 `base` 再压入结果；
    - 帧类型、联合类型追加到类型表 delta，不新增 `ExpressionKind`。下游的所有权、genz、验证 VM 都复用 `loop` 的现有路径。
- **B-2（可选，按实测收益决定）**：如果 B-1 生成的代码有可观的复制或分配开销，再引入专用 IR，在 genz 中直接生成 Zig 的 `ArrayList` 帧栈和值栈，并接入 scratch arena。这一步属于性能波，必须与功能波分离。
- **类型规则**：`Done` 的载荷在所有分支中类型必须一致（可以借助可选或联合统一）；`Visit` 的 `context` 必须与根 `context` 同类型；`node` 必须与根 `node` 同类型。
- **诊断**：栈顶 `step` 永远不返回 `Done` 属于业务死循环，与 `loop` 同等对待；类型不一致时给出指向 `Visit`/`Done` 实参的精确 span。
- **验证 VM / 硬件后端**：B-1 降级为 `loop` 之后自然继承它们对 `loop` 的支持（或拒绝）策略。

### B.5 存量迁移原则

- 一次只迁移**一个完整状态机目录**，做到端到端迁移：删除对应的 `Action`/`Phase` 枚举、帧类型、入栈和出栈文件，物理 `git rm`，**不保留双轨**。
- 推荐顺序：先试点纯 ZX 目录 `zx/ir/canonical/scopes`（35 文件 / 2,859 行、`17` 变体 `Phase` + `Frame`/`Frames` 四列栈；原列 `compiler/src/zx/analysis/analyzer/statements/traversal` 因 `step.rx:20` 需在每条表达式处让渡给 RX `../../expressions/traversal/advance` 而不属于纯 ZX 状态机），再依次迁移 `zx/frontend/parser/body`、`rx/syntax/document`、`genz/src/analysis/uniqueness/order`、`genz/src/printer` 等目录，最后处理 `analyzer/expressions/traversal`（7,342 行，收益最大，风险也最高，单独占一波）。
- 含 RX `Loop` 编排的遍历（如 `rx/analysis/program/statements/traversal` 里的 `loop.rx`/`step.rx`），迁移时让 ZX `walk` 端到端吸收，同时删除对应的 RX 跳板。
- 每个目录都要量化：文件数、行数、帧类型数、`smoke_stage1.py` 指标、`ZXC_CHECK_OWNERSHIP` 计数（**不得增加**）、生成体积。

---

## 2. 自举顺序硬约束

自举源码（`compiler`/`genz`/`core`/`lint`/`cli`）由固定 `stage0` 编译，而当前 `stage0` 两项能力都不认识：

```mermaid
flowchart LR
    A1["A-1 私有函数: 前端/分析/genz/缓存指纹 + 测试 (Tier 1)"]
    B1["B-1 walk: 分析器合成 Iteration IR + 测试 (Tier 1)"]
    T2["Tier 2 三阶段不动点 + 晋升新 stage0"]
    A2["A-2 私有函数试点吸收 1 个目录"]
    B2["B-2 walk 试点迁移 1 个状态机目录"]
    EX["逐目录扩面 + 规范与 skills 更新"]
    A1 --> B1 --> T2
    T2 --> A2
    T2 --> B2
    A2 --> EX
    B2 --> EX
```

- A-1、B-1 期间，**自举源码严禁使用这两项能力**，只能在 `packages/test` 新增的测试源码中验证。
- 晋升新 `stage0` 之后，才能在自举源码中试点。

---

## 3. 测试与验收

**Part A 测试套件 `private-functions`**

- 正例：单/多私有函数、私有函数调用私有函数（无环）、私有函数中使用 `loop`/`match`/集合/导入函数、私有函数被内联后结果正确、只改私有函数时依赖方缓存不失效。
- 反例：`export function`、跨文件导入私有函数、RX `Call fn` 指向私有函数、自调用、互相调用、私有函数使用 Store setter/句柄、私有函数写在默认函数之前（fmt 修正、lint 报错）、未使用的私有函数。

**Part B 测试套件 `walk`**

- 正例：二叉表达式树求值（右子节点上下文依赖左子节点结果）、N 叉树后序汇总、DAG 带去重的 `state`、`limit` 生效、`Done` 返回可选值、`step` 内调用私有函数分派。
- 反例：`Done` 载荷类型不一致、`Visit` 上下文类型不一致、`step` 捕获并修改外层绑定。
- 等价性：同一遍历分别用手写栈版和 `walk` 版实现，结果逐项一致；生成代码中不出现额外的整份复制（用 `ZXC_CHECK_OWNERSHIP` 和生成物检查锁定）。

**每波门禁**

- `smoke_stage1.py` 默认红线（两项都触及前端、分析器和 genz，**必须通过**，严禁 `--allow-perf-regression`）。
- 按本项登记口径执行 `audit_wave.py`，以及 `check_repo_rules.py`、`packages/compiler` 与 `packages/test` 定向套件。
- 四类越界零新增，`unref == 0`。
- 任一波相对固定基线出现 RSS > 1.5x 或墙钟 > +3s，立即回退并重新设计，严禁带病扩面。

---

## 4. 落地后必须同步的文档

- [zx_design_doc.md](zx_design_doc.md)：§3.1 文件结构（增加私有函数位置）、§14.4 删除“多个函数”禁令并改写为“文件内私有纯函数允许、禁止导出与递归”、§15 第 2 条检查项、增加 `walk` 章节（放在 §8 集合变换之后）。
- [deepthink_optimization.md](deepthink_optimization.md)：宪法措辞改为“一文件一公开函数”；S3 的“欧拉序显式工作栈遍”改为“由内建 `walk` 生成”；S4 注明私有函数与跨文件内联并存。
- [rules/代码规范.md](../rules/代码规范.md) ZX 部分：私有函数位置、参数、命名、未使用、文件内无环规则；**保留**“短 helper 留在 owner 内”，它现在可以真正遵守了。
- [rules/RX开发约定.md](../rules/RX开发约定.md)：`Call fn` 不能指向私有函数。
- [packages/skills/rx/编码约定.md](../packages/skills/rx/编码约定.md)：面向用户说明私有函数和 `walk` 的用法与限制，不写内部实现。

---

## 5. 与已排期方案的衔接与推荐顺序

推荐总体顺序（主控可以根据实际情况调整，但必须遵守 §2 自举顺序）：

1. 当前 P0 Step B 收口；
2. ergonomics Wave A；
3. 整数拓宽 Phase 1、Phase 2（[zx_integer_widening_plan.md](zx_integer_widening_plan.md)）；
4. RX 联合分派、字符/字节串字面量、集合查找 C1 → C2 → C3（[zx_union_switch_literals_find_plan.md](zx_union_switch_literals_find_plan.md)）；
5. **本方案 A-1（私有函数）→ B-1（`walk`）**；
6. **合并 Tier 2**：ergonomics Wave B、整数拓宽、C1–C3、本方案 A-1/B-1 一起晋升新 `stage0`（队列过长时可拆成两次 Tier 2，但不能连续两波都是 Tier 2）。每项功能都已在各自的 Tier 1 波中独立验收，Tier 2 只做不动点验证和晋升，避免连续多次 Tier 2；
7. ergonomics Wave C；
8. 本方案 A-2/B-2 试点，与整数拓宽存量清理、ergonomics Wave D1/D2 **按目录错开**推进，同一目录同一波只做一种改造，便于归因。**A-2/B-2 开始前，先完成 [zx_package_root_imports_plan.md](zx_package_root_imports_plan.md) 的 `@/` 改写**，减少搬迁文件时的连锁 import 改动。

---

## 6. 完成判据

- [x] A-1：私有函数语法、语义、genz 生成、缓存指纹隔离落地，`private-functions` 正反例全绿。
- [x] B-1：`walk` 分析器合成 Iteration IR 落地，`walk` 正反例和等价性测试全绿。
- [x] Tier 2 三阶段逐比特不动点通过，新 `stage0` 晋升。
- [x] A-2：私有函数试点目录吸收完成（基于入度 = 1 候选），指标无回退。
- [x] B-2：`walk` 试点状态机目录端到端迁移完成，原帧栈、枚举和文件物理删除，指标无回退。
- [x] 扩面：可迁移的纯 ZX 树/文档/控制流状态机目录已端到端迁移完成（`zx/ir/canonical/scopes`、`rx/syntax/document`、`genz/analysis/statements/traversal`、`rx/analysis/program/statements/traversal`；§1 其余 4 目录按性质评估保留显式平栈或 RX 协程编排：`zx/frontend/parser/body` 与 `parser/expressions` 双向互让协程、`analyzer/statements/traversal` 与 `analyzer/expressions/traversal` 每步让渡给 RX 编排、`genz/printer` 与 `genz/uniqueness/order` 为热路径逆序扁平工作队列）；§4 全部 5 份规范与 skills 文档已同步。
