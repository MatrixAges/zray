# ZX 整数无损隐式拓宽（Lossless Implicit Integer Widening）执行计划

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **性质**：语言能力补齐（类型规则 + IR 一元原语 + 代码生成），**不新增语法、不新增运行库**；变窄（narrowing）保持显式。
> **排期约束**：属于**功能实现波**，必须与当前 P0 严格无标注生命周期（Step B Pilot 3e…）以及任何 ABI/性能修复波**分离**，不得混入同一未提交工作树。与 [zx_ergonomics_and_builtin_properties_plan.md](zx_ergonomics_and_builtin_properties_plan.md) 的衔接见 §7。
> **登记与排期**：已登记至 [todos_self_hosted.md](todos_self_hosted.md)「语言能力补齐专项」及 [HANDOFF.md](自举执行计划/HANDOFF.md) §4 后续排期，由 `/goal` 主控按 §6/§7 自行安排波次。
> **启动前置**：按 §7 修订 ergonomics 方案中与本计划重叠的条目后再开始实施（AGENTS.md：发现清单不合理先修订文档再实施）。

---

## 1. 问题

### 1.1 现象

```ts
const id = in.frame.id            // u32：列式表行号
const row = integers.widen(id)    // 仅为把 u32 变成 u64
const value = arms.value[row]     // 下标要求 u64
```

ZX 类型检查只接受**完全相同的标量类型**，而且语言里**没有任何类型转换语法**（没有 `as`、`@intCast`、`u64(x)`）。结果是每个 `u32` 行号拿去做下标、和 `.length` 比较、传给 `u64` 参数之前，都要手写一次 `integers.widen(...)`。

### 1.2 已核实的根因（源码证据）

| 位置                                                                                                                                                     | 行为                                                                                                                                                                                                        |
| -------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [coerce.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx)                                                                         | 唯一的自动转换是 `T → T?`（反复剥掉 expected 的 Optional，再追加 `ValueKind.Some` 包装节点）。只要 `expected != actual` 且不是 Optional，就报 `type_mismatch: expression type does not match its context`。 |
| [traversal/projection.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/projection.zx)（`Action.IndexTarget` 分支，`expected: 5`） | 列表/字符串下标的 expected 固定为 `scalar_u64`（=5），所以 `u32` 下标一定失败。                                                                                                                             |
| [operators/right.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/operators/right.zx)                                                       | 二元运算右操作数的 expected 等于**左操作数类型**，于是 `id32 < xs.length`（u64）失败，而 `xs.length > id32` 也同样失败（右侧被要求为 u64）。                                                                |
| [operators/binary.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx)                                                     | 结果类型取左操作数类型（比较/逻辑为 `bool`）。                                                                                                                                                              |
| [core/type_table/const.zx](../packages/core/src/type_table/const.zx)                                                                                     | 标量 ID：`u8=2, u16=3, u32=4, u64=5, i32=6, i64=7, f32=8, f64=9`。                                                                                                                                          |

### 1.3 `std:integer` 的现状

[integer.d.zx](../packages/std/interfaces/integer.d.zx) / [integer.zig](../packages/std/src/integer.zig) 里的 `widen*` 系列，Zig 实现只有 `return value;`，完全依赖 Zig 自身的无损整数提升。它存在的唯一原因就是 ZX 缺少这项语言能力。

| 函数                                  | 签名                                         | `packages/` 源码调用次数（不含 `.zig-cache`） |
| ------------------------------------- | -------------------------------------------- | --------------------------------------------- |
| `widen`                               | `u32 → u64`                                  | **5634**                                      |
| `widenByte`                           | `u8 → u64`                                   | 109                                           |
| `widenShort`                          | `u16 → u64`                                  | 29                                            |
| `widenSigned`                         | `u32 → i64`                                  | 27                                            |
| `narrow*`（参照，不在本计划删除范围） | `u64 → u32` 等，`throws { IntegerOverflow }` | 1305 + 66                                     |

全仓 `.zx`（含 `docs/` 草稿与缓存副本）共有 14631 处 `integers.widen(`。面向用户的 [编码约定.md](../packages/skills/rx/编码约定.md) 目前写的是“需要转换数值类型时显式转换”。

---

## 2. 目标与非目标

**目标**

1. 在**有明确目标类型的位置**（coercion site），允许整数按 §3.1 的无损格自动拓宽。
2. 二元算术/比较运算的两个整数操作数按“无损上确界”统一类型（§3.3）。
3. 分析器显式插入一元 `Widen` IR 节点，后端结构化生成 `@as(T, x)`，不依赖 Zig 在下游（内联/SROA/loop_copy 替换之后）是否还能隐式转换。
4. 晋升新 `stage0` 后，全仓删除冗余的 `integers.widen*`，最终从 `std:integer` 删掉 `widen` / `widenShort` / `widenByte` / `widenSigned`。

**非目标（明确不做）**

- 任何**变窄**或**有损**转换：`u64 → u32`、`i64 → i32`、`u64 → i64`、`i32/i64 → 任意无符号`、`u32 → i32`。这些继续使用 `integers.narrow*`。
- 整数 ↔ 浮点、`f32 → f64`。这需要另行决策，不在本计划内。
- **复合类型的逐元素转换**：`u32[] → u64[]`、`Map<u32, _> → Map<u64, _>`、元组元素、对象字段结构类型、联合载荷。这类转换必然需要整份复制，违反 Zero copy 契约，永远禁止。
- 可选载荷之间的转换：`u32? → u64?`（需要先解包再重新包装，语义上属于 map，不属于 coercion）。注意 `u32 → u64?` **允许**（先拓宽，再包 `Some`）。
- 泛型类型参数推导、重载决议：一律保持精确匹配，避免推导歧义。
- 新语法、新 lint/fmt 规则。本计划不涉及词法、语法、格式化变更。

---

## 3. 语义规范

### 3.1 无损拓宽格（唯一真源）

`widens(from, to)` 为真，当且仅当 `from != to` 且 `to` 能表示 `from` 的全部取值：

| from \ to     | u16 | u32 | u64 | i32 | i64 |
| ------------- | --- | --- | --- | --- | --- |
| **u8**        | ✓   | ✓   | ✓   | ✓   | ✓   |
| **u16**       | —   | ✓   | ✓   | ✓   | ✓   |
| **u32**       | —   | —   | ✓   | ✗   | ✓   |
| **i32**       | —   | —   | ✗   | —   | ✓   |
| **u64 / i64** | —   | —   | —   | —   | —   |

`std:integer` 的四个 `widen*` 函数（`u32→u64`、`u16→u64`、`u8→u64`、`u32→i64`）全部被这张表覆盖。

### 3.2 Phase 1：单向 coercion 位置

只要某个位置存在 expected 类型，并且实际走的是 `coerce` 流程，就按 §3.1 自动拓宽：

- 函数调用实参：ZX 函数、`.d.zx` 声明函数（含 `std:*`）。
- 对象/结构字面量字段值，以及 `...spread` 覆盖字段。
- `return` 值（含 `throws` 返回类型的成功载荷）。
- 带类型注解的绑定：`const x: u64 = id`。
- 赋值与复合赋值：`current.index = id`、`total += id`（目标更宽时）。
- 列表/字符串下标（expected 固定为 u64）。
- 列表字面量元素（已有 expected 元素类型时）、`push`/`splice` 插入值。
- 二元运算的右操作数在**左侧更宽**时，例如 `x64 + id32`、`count > id32`。这一条由现有“右侧 expected = 左侧类型”的机制自然得到。
- 与 Optional 组合：`u32 → u64?` 先插 `Widen`，再插 `Some`。

### 3.3 Phase 2：二元运算对称统一（peer join）

| 运算                               | 规则                                                                                                                                                                                    |
| ---------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 算术 `+ - * / %`                   | 若 `widens(L, R)` 则左侧插 `Widen` 到 R，结果为 R；若 `widens(R, L)` 则右侧插 `Widen` 到 L，结果为 L；若两侧都不能拓宽到对方（如 `u64` 与 `i32`、`u64` 与 `i64`），报 `type_mismatch`。 |
| 比较 `== != < <= > >=`             | 操作数按同样规则统一，结果为 `bool`。                                                                                                                                                   |
| **字面量操作数**                   | **维持现状**：未定型的整数字面量继续由另一侧类型决定其类型，不参与上确界计算。也就是说 `id32 + 1` 仍然是 `u32`，绝不能因为字面量默认 u64 就把结果提成 u64。                             |
| `??`、逻辑运算、相等比较的聚合类型 | 不变。                                                                                                                                                                                  |

> `match` / 三元 / `if` 表达式分支之间的类型统一**不在**本计划范围；如需要，另立条目。

### 3.4 重要语义提示：先运算后拓宽

拓宽只发生在 coercion 位置，**不会改变运算本身的位宽**：

```ts
const a: u64 = x32 * y32 // 先按 u32 相乘（可能溢出 panic），再拓宽
const b: u64 = integers.widen(x32) * integers.widen(y32) // 按 u64 相乘
```

两者语义不同。这一点直接约束 §5 的存量清理：**位于算术运算内部的 `widen` 不能机械删除**。

### 3.5 诊断改进

如果 `expected` 与 `actual` 都是整数但方向有损，诊断信息改为可操作的提示，例如：`u64 cannot be implicitly narrowed to u32; use integers.narrow(...)`（错误码仍为 `type_mismatch`，避免破坏既有断言）。

---

## 4. 实现方案

### 4.1 共享判定：唯一真源

新增纯 ZX 判定 `packages/core/src/type_table/widens.zx`（`Input = { from: u32, to: u32 }`，`Output = bool`，查 §3.1 表）。下列位置全部只能调用它，**禁止各自硬编码**：

- ZX 分析器 coercion（[coerce.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx)）与二元统一（[binary.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx) / [right.zx](../packages/compiler/src/zx/analysis/analyzer/expressions/operators/right.zx)）。
- 常量折叠（`packages/compiler/src/zx/analysis/constants/scalar/unary.zx`）。
- §5 的冗余 `widen` 语义检测。
- （Phase 3 可选）RX 属性推导统一（`packages/compiler/src/rx/analysis/inference/graph/unify_pub.zx` 等）。

### 4.2 IR：新增 `UnaryOperator.Widen`，不新增 `ExpressionKind`

- 在 [function_descriptors.d.zx](../packages/core/interfaces/memory/function_descriptors.d.zx) 的 `UnaryOperator { Negate, Not, Copy }` 后面追加 `Widen`。目标类型直接取该节点 metadata 的 `type_id`，因此**一个枚举值就能覆盖全部宽度组合**，不必为每种宽度各设一个变体。
- 为什么用显式节点，而不是“只放宽类型检查、让 Zig 自己隐式转换”：
    1. genz 的内联、SROA、`loop_copy` 槽位替换会把实参表达式代入函数体，原来的 coercion 点就消失了，生成的 Zig 局部变量可能被推成 `u32`，与 ZX 声明的 `u64` 不一致（后续 `var` 赋值、溢出行为都会出错）；
    2. 验证 VM（`packages/compiler/src/verification/execution/`）和硬件后端（`packages/compiler/src/backends/hardware/construction/lower/unary.zx`）需要明确的零扩展/符号扩展语义；
    3. 指纹与语义缓存需要能看见这个转换，保证增量编译确定性。
- 复用现有 `Unary` 节点的全链路管道（缓存编解码、指纹、所有权、VM、genz 求值），改动面远小于新增 `ExpressionKind`。逐项排查的依据是 `UnaryOperator.Copy` 的消费点清单（`grep -rln "UnaryOperator.Copy"`），主要包括：
    - `packages/core/src/expression_table/decode/unary_operator.zx`、`expression_table/model.zig`、`error_effects/expression/intrinsic.zx`
    - `packages/compiler/src/zx/ir/canonical/expressions/rules/operators.zx`
    - `packages/compiler/src/zx/analysis/constants/scalar/unary.zx`（Widen 视为值不变、类型改变）
    - `packages/compiler/src/zx/ownership/**`（标量，按 `Negate` 同类处理即可）
    - `packages/compiler/src/zx/modules/semantic_cache/**`、`packages/compiler/src/backends/zig/fingerprint/**`（**必须升级 memo / fingerprint 版本号**）
    - `packages/compiler/src/verification/execution/{expression,engine/ops}/unary.zx`
    - `packages/compiler/src/backends/hardware/construction/lower/unary.zx`
    - `packages/genz/src/analysis/expressions/evaluate/unary_result.zx` 及 `loop_copy` / `growth` / `string_append` 中枚举一元运算符的位置
- **代码生成**：genz 用结构化 builtin 调用节点生成 `@as(<T>, <operand>)`，严守结构化生成红线（禁止模板、拼接、`RawCode`）。`@as(u64, x_u32)`、`@as(i64, x_u32)`、`@as(i64, x_i32)` 都是 Zig 的合法无损转换，没有运行时开销。

### 4.3 Phase 1 分析器改动（coerce.zx）

在现有循环“`expected != actual` 时剥掉 Optional”之前或之中，增加一个分支：若当前 `expected` 和 `actual` 都是整数标量，并且 `widens(actual, expected)` 为真，就先追加一个 `Unary(Widen)` 节点（`type_id = expected`），再按原逻辑从内到外追加 `Some` 包装。顺序固定为“先拓宽、后包装”。

### 4.4 Phase 2 分析器改动（二元运算）

- 右操作数为**未定型整数字面量**时，维持现有的“expected = 左类型”。
- 否则，当左类型为整数时，右操作数进入“整数 peer 模式”：允许它的实际类型比左侧更宽，不在 coerce 阶段报错。然后在 `binary.zx` 按 §3.3 计算上确界，给较窄的一侧追加 `Widen` 节点，并把二元节点的 `left`/`right` 指向包装后的 id（追加式表结构支持这种做法）。
- 具体用哨兵 expected 还是标志位由执行者决定，但必须满足：字面量行为不变、规则对称、结果类型与 Zig 对等类型解析一致。

### 4.5 验证 VM 与常量折叠

- VM 遇到 `Widen` 时，按源类型做零扩展（无符号）或符号扩展（`i32 → i64`）。
- 常量折叠支持 `Widen`，保证 `export const k: u32 = 7` 在 u64 上下文中仍能作为编译期常量。

---

## 5. 存量清理策略（必须由类型驱动，严禁正则硬删）

### 5.1 冗余判定（语义级）

只有同时满足以下全部条件，一处 `integers.widen*(E)` 调用才算“冗余”，可以删除：

1. 调用结果类型等于它所在 coercion 位置的 expected 类型，或者处于 §3.3 的 peer 比较/算术中且另一侧是**非字面量的更宽整数**；
2. 它**不是**算术运算（`+ - * / % <<`）的直接操作数，或者虽然是，但另一侧已经是同宽的非字面量 u64/i64（也就是删掉后运算位宽不变）；
3. `E` 的类型按 §3.1 能拓宽到目标类型。

`widen(x) + 1`、`widen(a) * widen(b)`、`widen(lhs[payload]) + 2 + arm` 这类会改变运算位宽的调用**必须保留**。只有当另一侧本来就是 u64 非字面量时才可以删除。

### 5.2 实现方式

- 在 CLI 语义 lint（`packages/cli/src/cli/lint/semantic.zig`，它消费已分析的 `TypeTable` + `ExpressionTable`，也是 ergonomics 方案 E6 计划使用的落点）新增 `redundant-widen` 规则，输出每个冗余调用的精确 span。
- 改写工具只按 span 做结构化删除：把 `integers.widen(E)` 替换为 `E`，必要时补括号。删完之后清理变成未使用的 `import integers from "std:integer"`（`unref == 0`），再统一执行 `zxc fmt --write`。
- 规则先以 warning 上线，存量清零后再升为默认硬门禁，防止新代码回流。

### 5.3 退役 `std:integer` 拓宽函数

全仓 `widen` / `widenShort` / `widenByte` / `widenSigned` 调用清零之后，从 `integer.d.zx` 和 `integer.zig` 中物理删除这四个函数。`narrow*`、位运算、哈希函数保留。

---

## 6. 分波执行路线

### 6.1 自举顺序硬约束（最关键）

`compiler` / `genz` / `core` / `lint` 等自举源码由**固定 `stage0` 引导器**编译，而当前引导器不认识隐式拓宽。因此：

```mermaid
flowchart LR
    W1["W1 试点: widens.zx + Unary Widen + coerce Phase 1 + genz 生成 + 测试 (Tier 1)"]
    W2["W2: Phase 2 二元统一 + 诊断改进 (Tier 1)"]
    W3["W3: Tier 2 三阶段不动点 + 晋升新 stage0"]
    W4["W4: redundant-widen 语义 lint + 先清非自举包"]
    W5["W5+: 自举包分包清理 + 退役 std:integer widen* + lint 升硬门禁"]
    W1 --> W2 --> W3 --> W4 --> W5
```

- **W1 与 W2 期间严禁在自举源码中使用隐式拓宽**（否则用旧 `stage0` 构建 `stage1` 必然失败）。试点只用 `packages/test` 下的新测试源码。
- 只有 W3 晋升的新 `stage0` 支持该特性之后，才能开始清理自举源码中的 `widen`。

### 6.2 各波内容与验收

**W1：Phase 1 试点（Tier 1，功能波）**

- 实现 §4.1–§4.3、§4.5，以及 genz 的 `@as` 生成和语义缓存/指纹版本号升级。
- 在 `packages/test` 新增 `integer-widening` 套件。正例：§3.2 每类位置至少 1 例，覆盖 `u8/u16/u32 → u64`、`u32 → i64`、`i32 → i64`、`u32 → u64?`、`throws` 返回、`.d.zx` 实参、下标、复合赋值、常量折叠、被 genz 内联的调用实参。反例：变窄、`u32 → i32`、`i32 → u64`、`u64 → i64`、`u32[] → u64[]`、`u32? → u64?` 均报 `type_mismatch`。生成物检查：只出现 `@as(...)`，不出现 `integer.widen` 调用。
- 门禁：`smoke_stage1.py` 默认红线（改动涉及分析器和 genz lowering，**必须通过**，严禁 `--allow-perf-regression`）、按本项登记口径执行的 `audit_wave.py`、`check_repo_rules.py`、`packages/compiler` 与 `packages/test` 定向套件。

**W2：Phase 2 二元统一（Tier 1，功能波）**

- 实现 §4.4 和 §3.5。新增正例 `id32 < xs.length`、`id32 + x64`、`x64 == id32`。新增字面量回归例：`id32 + 1` 结果仍为 `u32`。反例：`x64 + i32v`。
- 门禁同 W1。

**W3：Tier 2 里程碑（引导器晋升）**

- 清缓存三阶段自编译 `stage1 == stage2 == stage3` 逐比特不动点、多清单零差异、3 轮冷 `main` 基准，晋升新 `stage0` 并更新 `.zig-cache/.cleanup-keep`。
- 按 AGENTS.md“严禁连续多波 Tier 2”的要求，**优先与 ergonomics 方案 Wave B 的引导器晋升合并为同一次 Tier 2**（见 §7）。

**W4：语义 lint + 非自举包清理**

- 落地 §5.2 的 `redundant-widen`（先作为 warning），先清理不经 `stage0` 编译的包与测试源码。

**W5+：自举包分包清理与收口**

- 按 `core → lint → genz → compiler → cli` 分包推进（每包 1 波，或按目录切片），每波都必须通过 `smoke_stage1.py` 与定向测试。
- 最后执行 §5.3 退役 `widen*`，把 `redundant-widen` 升为 `zxc lint` 默认硬门禁并全仓清零，同时更新 [编码约定.md](../packages/skills/rx/编码约定.md)：只写面向用户的规则，说明“无损整数自动拓宽，变窄须显式 `integers.narrow*`”，以及 §3.4 的“先运算后拓宽”提示，不写内部实现。

### 6.3 性能预期与红线

- 预期编译期中性或略有改善：清理后，每处 `Call` 节点、模块导入解析和 `.d.zx` 外部调用被一个 `Unary` 节点替代。运行期零变化（`@as` 无开销，原 `widen` 本来也会被内联）。
- 任一波相对固定基线出现 RSS > 1.5x 或墙钟 > +3s，立即回退并重新设计，严禁带病扩面。

---

## 7. 与现有方案的衔接

[zx_ergonomics_and_builtin_properties_plan.md](zx_ergonomics_and_builtin_properties_plan.md) 中与本计划重叠的条目，**启动前须先修订该文档**：

| ergonomics 方案条目                                                                                      | 处理                                                                                                               |
| -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| E4 表格中的 `integers.widen(x)` → `x.toU64`                                                              | 删除，改为“由隐式拓宽取代，见本计划”                                                                               |
| §快捷属性表 `.toU64`（`u8`/`u16`/`u32` → `u64`，`@as(u64, x)`）                                          | 删除（没有 coercion 位置的场景改用带类型注解的绑定 `const r: u64 = x`）                                            |
| 存量替换表 `integers.{widen,widenShort,widenByte}(x)`、`integers.widenSigned(x)` → `x.toU64` / `x.toI64` | 改为“按本计划 §5 语义 lint 删除冗余调用”                                                                           |
| §8.2 `IntWidenU32` / `IntWidenU64` / `IntWidenI64`                                                       | 合并为本计划的单一 `UnaryOperator.Widen`（目标类型取 `type_id`）；`IntTry*`、`IntToF64` 等保留在 ergonomics 方案中 |
| Wave B 晋升引导器                                                                                        | 与本计划 W3 合并为同一次 Tier 2                                                                                    |
| Wave D1 / D2 中“`integers.widen*` 等冗长写法改造”                                                        | 改为执行本计划 W4–W5 的 `redundant-widen` 清理                                                                     |

推荐的总体顺序是：**当前 P0 Step B 收口 → ergonomics Wave A → 本计划 W1、W2 → 合并 Tier 2（ergonomics Wave B + 本计划 W3）→ ergonomics Wave C → 本计划 W4、W5 与 ergonomics Wave D1、D2 同步推进**。

---

## 8. 风险与对策

| 风险                                 | 对策                                                                                                      |
| ------------------------------------ | --------------------------------------------------------------------------------------------------------- |
| 存量清理改变运算位宽，导致溢出 panic | §5.1 由类型驱动判定，算术内部默认保留；W4/W5 每包跑定向测试与 `smoke_stage1.py`                           |
| 内联/替换后 Zig 侧类型漂移           | 显式插入 `Widen` 节点并生成 `@as`（§4.2），W1 加入“被内联调用实参”用例                                    |
| 新旧引导器不兼容                     | §6.1 自举顺序硬约束：W3 之前自举源码零使用                                                                |
| 语义缓存命中旧结果                   | 升级 memo / fingerprint 版本号，W1 用冷缓存验证                                                           |
| ZX 与 RX 推导规则不一致              | Phase 3（可选）让 RX 推导也调用 `widens.zx`；在此之前 RX 端口绑定保持精确匹配，并在 skills 文档中如实说明 |
| 规则被各处重复实现、逐渐漂移         | §4.1 唯一真源；`check_repo_rules` / 代码评审核查不得出现第二份拓宽表                                      |
| 推导歧义                             | 泛型参数推导与重载决议保持精确匹配（§2 非目标）                                                           |

---

## 9. 完成判据（Definition of Done）

- [x] W1：Phase 1 coercion 拓宽 + `Unary(Widen)` + `@as` 生成落地，`integer-widening` 正反例全绿，`smoke_stage1.py` 默认红线通过。
- [x] W2：Phase 2 二元统一落地，字面量回归例通过。
- [ ] W3：Tier 2 三阶段逐比特不动点通过，新 `stage0` 晋升。
- [ ] W4：`redundant-widen` 语义 lint 上线，非自举包冗余调用清零。
- [ ] W5：自举包冗余调用清零；`std:integer` 的 `widen` / `widenShort` / `widenByte` / `widenSigned` 物理删除；lint 升为默认硬门禁；`packages/skills/rx/编码约定.md` 已更新。
- [ ] 全程：四类越界零新增、`unref == 0`、`REPO_RULES=PASS`、对应 `audit_wave.py` 口径 `AUDIT=PASS`，性能无回退。
