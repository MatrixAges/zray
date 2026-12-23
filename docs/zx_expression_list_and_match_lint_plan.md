# ZX `const expression` 列表语法、`match` 表达式 Lint 优化与短容器自动折叠方案

> **定位**：（1）参照 `const condition` 的竖向列表语法，新增 `const expression` 列表（`const value_name = ( - ... - add ... )`），支持算术、位运算与空合并连接原语，配合格式化与 Lint 消除丑陋的多行二元运算折行；（2）在 `zxc lint` 层面禁止 `match value { value == true => ... }` 这类冗余/恒真陷阱，并将同主体等值条件式 `match` 收敛为 `match value { ... }`；（3）修复格式化器对原本已换行但未超 90 列的 2–3 项短数组/对象/调用参数不会自动折叠回单行的问题。
> **核心原则**：纯语法糖与格式化/Lint 规范（零新 IR 节点种类、零运行时开销、不改变 `genz` 代码生成逻辑）；遵循 `stage0` 安全协议与单一事实源（所有规则全部由 `packages/lint` 与 `packages/cli/src/cli/lint` 自身实现）。
> **排期阶段**：`EX-1..3`（语言能力 + `stage0` + Lint）、`ML-1..2`（纯 Lint、零新语法、免 `stage0`、可独立推进）与 `FM-1..2`（纯格式化/Lint 修复、零新语法、免 `stage0`、可独立推进）。

---

## 1. Part A：`const expression` 列表语法、格式化与 Lint 约束（`EX-1..3`）

### 1.1 背景与实测现状

当前在 `zxc format` 90 列换行约束下，当二元算术/位运算/空合并表达式两侧成员路径较长时，会被折行成运算符挂在行尾的形式：

```zx
const first = context.source.statement_base +
    context.statements.tags.length
```

全仓 `.zx` 文件实测此类二元运算符行尾折行共 **2,741 处**（其中 `packages/compiler/src` 与 `packages/genz/src` 合计 **335 处**：`+` 251、`&` 28、`??` 18、`-` 18、`|` 15、`%` 4、`>>` 1）。`const condition` 已通过 `( - item1 - and item2 )` 解决了长布尔组合的可读性问题，本特性将同一视觉心智模型扩展到通用值表达式。

### 1.2 语法形式与支持原语

```zx
const value_name = (
    - context.source.statement_base
    - add context.statements.tags.length
)
```

- **复用括号 + `-` bullet 结构**：外层使用 `(` 与换行后的 `- <首项>` 开头，与 `const condition` 保持一致（`primary.zx` 已在 `allow_condition` / `FrameKind.Group` 边界检测 `(` 后紧接换行 `-`）。
- **连接原语表（按运算符家族严格隔离）**：仅接受纯小写单词原语（不设 `- +` / `- -` 等符号别名，避免与一元负号 `-` 产生视觉混淆）：

| 家族                    | 连接原语                                      | 等价中缀运算符             | 对应 `Operator`                                            | 备注                                  |
| :---------------------- | :-------------------------------------------- | :------------------------- | :--------------------------------------------------------- | :------------------------------------ |
| **逻辑族（已有）**      | `and`（`&&`）、`or`（`                        |                            | `）、`xor`、`nand`、`nor`                                  | `&&`、`\|\|` 等                       | 既有逻辑组合 | 保持既有短路、`condition_list` 与 `condition_terms` 语义 |
| **算术族（新增）**      | `add`、`sub`、`mul`、`div`、`rem`             | `+`、`-`、`*`、`/`、`%`    | `Add` / `Subtract` / `Multiply` / `Divide` / `Remainder`   | 常规算术                              |
| **算术族（回绕/饱和）** | `wrap_add`、`wrap_sub`、`wrap_mul`、`sat_sub` | `+%`、`-%`、`*%`、`-\|`    | `WrapAdd` / `WrapSub` / `WrapMul` / `SatSub`               | 与 `prepare/operator.zx` 已有算符对齐 |
| **位运算族（新增）**    | `bit_and`、`bit_or`、`bit_xor`、`shl`、`shr`  | `&`、`\|`、`^`、`<<`、`>>` | `BitAnd` / `BitOr` / `BitXor` / `ShiftLeft` / `ShiftRight` | 遵循 Test262 与 `binary.zx` 家族隔离  |
| **空合并族（新增）**    | `coalesce`                                    | `??`                       | `Coalesce`                                                 | 对齐 `Operator.Coalesce`              |

### 1.3 求值语义、家族隔离与零成本降级

1. **自上而下清晰求值与结合性**：逻辑、算术与位运算族严格从上到下左结合组合 `((item_0 op_1 item_1) op_2 item_2) ...`，与 `const condition` 完全一致，无需记忆跨步优先级；`coalesce` 族复用解析器 `scratch` 栈右结合组合为 `item_0 ?? (item_1 ?? ... ?? fallback)`（仍严格自上而下短路求值，同时匹配 ZX `T? ?? T -> T` 的可选解包类型契约，支持多级 `T?` 链落到最终 `T` 兜底）；单个 bullet 项内部仍按常规表达式优先级计算（如 `- add b * c` 项内先算 `b * c` 再加）。
2. **禁止跨家族混用**：同一列表内严禁混用不同家族原语（例如 `and` 与 `add`、`add` 与 `bit_and`、`coalesce` 与 `and`），解析阶段直接报明确语法错误，与 `packages/compiler/src/zx/frontend/parser/expressions/grammar/binary.zx:90-143` 一致。
3. **零新 IR 与零运行时开销**：直接构建标准 `ExprKind.Binary` AST 节点序列，不新增 `core/expression_table` 表达式类型、不修改 `genz` 代码生成逻辑，生成 Zig 代码与普通中缀二元表达式完全相同。

### 1.4 编译器与格式化实现落点

1. **解析准备 (`packages/compiler/src/zx/frontend/parser/expressions/prepare/model.zx`)**：
    - 扩展 `Connector` 枚举纳入算术、位运算与空合并原语，并补充 `ConnectorFamily` 判定。
2. **条件/表达式列表解析器 (`packages/compiler/src/zx/frontend/parser/expressions/grammar/condition/{const,connector,fold,resume,start}.zx`)**：
    - **关键坑点**：现有 `fold.zx:17-19` 在 `count == 0`（首项）时无条件调用 `negate(negate(in.state))`（等价于 `!!first`），若不拆除，非布尔首项（如 `u64`）将直接报类型错误。
    - **改法**：首项先以原始 `ExprNode` 存入 `frame.first`，直到读取第 2 项连接原语确定列表属于逻辑族还是表达式族后再分别折叠（逻辑族延续现有 `condition_list`、短路与 `nand`/`nor`/`xor` 取反；表达式族直接生成对应 `Operator.*` 的 `ExprKind.Binary`）；同步确认单 bullet 列表 `( - x )` 的兼容与拒绝策略。
    - 将相关目录命名及错误信息（如 `const.zx`、`primary.zx` 中的 `allow_condition`）合理泛化，保留 `condition` 语义不变。
3. **AST 标记与排版 (`state/{model,node}.zx`、`parse.zig`、`module_result.zig`、`syntax_marks.zx`、`packages/lint/src/layout/`)**：
    - 在 `ExprNode` 中新增或泛化列表标记（如 `expression_list: bool` 或列表类别标记），同步检查所有直接构造 `ExprNode` 的点（`rx/analysis/state_hooks/ast_lower/*.zx`、`rx/analysis/expression/fast_path/*.zx`、`zx/analysis/expression_program/syntax.zx`）。
    - `syntax_marks.zx` 对表达式列表同样发射 `Kind.Condition`（或泛化 bullet 列表标记），`packages/lint/src/layout/projection/condition.zx` 与 `breaks.zx` 复用同一套缩进与换行规则（`(` 换行、每项 4 空格缩进、`- op operand` 同行、`)` 独立成行），确保 `zxc format` 幂等。

### 1.5 Lint 限制与提示（单一事实源）

全部规则落点在 `packages/lint/src/`，经 `packages/cli/src/cli/lint/` 统一暴露：

1. **`multiline-binary-expression`（禁止二元运算跨行折行）**：
    - 当普通中缀二元算术、位运算或空合并表达式在运算符处发生跨行折行（左操作数结束行 != 右操作数起始行，如 `a +\n    b`）时报错/提示，引导改写为 `const expression` 列表 `( - a\n - add b )` 或拆分具名变量以保持单行。
2. **`expression-list` 自身约束（参照 `packages/lint/src/condition/`）**：
    - **每项单行且遵守常规 90 列宽**（不可沿用 `condition` 的 30 列限制，因成员访问如 `context.statements.tags.length` 本身已超 30 字符）；
    - **禁止嵌套列表**（`nested_expression_list`，嵌套复杂片段应提取具名 `const`）；
    - **禁止单条退化列表**（至少包含 2 条 bullet）；
    - **禁止单条内夹带多行子结构或冗余复杂二元链**。

### 1.6 分期实施路线

- **`EX-1`（语法与格式化能力落地，严禁在自举源码使用新语法）**：完成词法/解析、`ExprNode` 标记、`zxc format` 排版支持，并在 `packages/test/` 补齐语法、左结合求值顺序、跨家族拒收、类型错误与格式化幂等测试。
- **`EX-2`（`stage0` 晋升；前置：`EX-1` `[x]`）**：执行三阶段不动点（`stage1 == stage2 == stage3`）并晋升新 `stage0`。
- **`EX-3`（Lint 启用、全仓清理与文档同步；前置：`EX-2` `[x]`）**：在 `packages/lint/src/` 落地全部 `const expression` 约束并补齐正反例测试 → 分批迁移 `packages/*/src` 中 335+ 处丑陋二元折行 → 升格为阻断规则 → 同步更新 `rules/代码规范.md`、`docs/zx_design_doc.md`、`packages/skills/rx/编码约定.md`、`SKILL.md` 与 `doc_examples_drift_test.ts`。

---

## 2. Part B：`match` 表达式 Lint 限制与优化（`ML-1..2`）

> **边界说明**：本部分不涉及任何新语法，不依赖 `EX-1..2` 与新 `stage0`，可独立优先推进。

### 2.1 规则 1：`match-redundant-subject-compare`（值匹配分支重复比较主体）

- **目标场景**：带主体的 `match value { ... }`（`ExprKind.Match && node.first.is_positive`）中，分支模式顶层出现：
    - `value == true`、`true == value`、`value == false`、`false == value`
    - `value == expr`、`expr == value`、`value != expr`、`expr != value`
    - 或分支模式直接冗余写出主体本身 `value => ...`
- **关键语义陷阱（严禁静默自动改写）**：
    - 在 `match value { value == true => A, _ => B }` 中，若 `value` 为 `bool`，当前编译器允许通过，实际求值语义是 `value == (value == true)`——当 `value == true` 时 `true == true` 为真；当 `value == false` 时 `false == false` **同样为真**！导致该分支**恒为真**，`_ => B` 成为死代码；而 `value == false` 则恒为假。
    - 若由 `zxc format` 自动改成 `true => A` 会静默翻转程序语义；因此必须由 `zxc lint` 在 `packages/lint/src/syntax/style/` 直接报错阻断，明确提示改写为 `match value { true => ... }`（或对应模式值）。
- **结构等价判定**：比较模式中的操作数与 `match` 主体 AST 结构一致（如同一标识符 `value` 或同一纯成员访问链 `in.state.kind`）。

### 2.2 规则 2：`match-prefer-subject`（同主体等值条件式 `match` 收敛为值匹配）

- **目标场景**：无主体条件式 `match { ... }`（`ExprKind.Match && node.first.is_zero`）中：
    - 至少包含 **2 个**非默认 `_` 分支；
    - 全部非默认分支顶层均为同一纯无副作用主体 `S` 的等值比较（`S == a` 或对称的 `a == S`，且分支模式中不含 `&&`、`||`、`!=`、大小比较或区间模式）；
    - 提示收敛为值匹配：`match S { a => ..., b => ..., _ => ... }`。
- **关键类型边界（必须走语义 Lint，禁止纯语法误报）**：
    - 核查 `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/subject.zx:54-71`：ZX 值匹配主体仅支持 `Scalar`（含 `string`）、`Enumeration`、`ErrorSet`（与 `TaggedUnion`），**不支持 `Optional`（`T?`）、`List`（`u8[]`）、`Object`、`Tuple` 或 `Capability`**。
    - 因此本规则必须落点在 `packages/lint/src/semantic/`，读取主体 `S` 的已解析类型并过滤非法主体类型（同时排除含函数调用等非纯主体的场景），确保每条 Lint 建议改写后 100% 可编译，并可配合 `DX-28` 枚举穷举检查与 Zig `switch` 跳转表优化。
- **存量基线**：全仓 `packages/*/src` 内含 `>= 2` 分支的同主体等值条件式 `match` 实测约 **30 处**（例如 `packages/cli/src/cli/configuration/explicit_layout.zx`、`packages/cli/src/cli/lint/policy/evaluate.zx`、`packages/cli/src/cli/lint/semantic/stage_report.zx`、`packages/cli/src/package/manifest/write/json/escape_byte.zx`、`packages/compiler/src/zx/analysis/analyzer/expressions/traversal/projection.zx` 等）。

### 2.3 分期实施路线

- **`ML-1`（规则实现与测试）**：在 `packages/lint/src/syntax/style/` 落地 `match-redundant-subject-compare`，在 `packages/lint/src/semantic/` 落地 `match-prefer-subject`，同步接入 `packages/lint/src/facade/cli.rx` 与 `packages/cli/src/cli/lint/` 单一事实源，补齐正反例测试（覆盖 `bool` 恒真陷阱、对称 `a == value`、`u8[]`/`T?` 豁免、混合守卫/多主体豁免）。
- **`ML-2`（存量清理、阻断启用与文档同步；前置：`ML-1` `[x]`）**：清理全仓约 30 处存量写法，将两条规则设为 `zxc lint` 阻断报错，同步更新 `rules/代码规范.md`、`docs/zx_design_doc.md`、`packages/skills/rx/编码约定.md`、`SKILL.md` 与 `doc_examples_drift_test.ts`。

---

## 3. Part C：格式化器短容器自动折叠修复（`FM-1..2`）

> **边界说明**：本部分不涉及任何新语法，不依赖 `EX-1..2` 与新 `stage0`，可独立推进。

### 3.1 问题根因与实测现状

目前即使语言规范已放宽为 0–3 项在 90 列内不强制换行，已经按旧风格拆成多行的短容器（例如 [candidates.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/abi/names/candidates.zx#L51-L59) 中的 `strings.join("", [view_prefix, state])`）在跑 `zxc format` 后仍无法自动收回到单行，根因有两处：

1. **只拆不收（`packages/lint/src/layout/breaks.zx:201,266-279`）**：当前仅纯数字表（`numeric_table`）路径会主动发射 `replace: true, newline: false` 去掉旧换行；其余场景只要输入源码带 `token.newline`，一律保留换行并仅重排缩进。
2. **输入换行被误判为“含多行子节点”（`packages/lint/src/layout/scan.zx:155-157,211-220` + `forced_wrap.zx:35-37`）**：`scan.zx` 把输入里原有的任何 `token.newline` 都记入 `vertical_count` 并作为 `children`（`inner_vertical`）传给 `forced_wrap.zx`，使 `is_list && item_count >= 2 && children` 自我锁死为多行，外层短函数调用也随之继续锁死在多行状态。

全仓 `packages/*/src` 实测因此滞留约 **1,959 处**可折叠的 2–3 项短多行数组，以及至少 **258 处**很短的 2–3 参数多行函数调用（尚未计入嵌套调用与短对象）。

### 3.2 核心改法与防坑边界

1. **自底向上判定“真正必须多行的子结构”**：
    - 在 `packages/lint/src/layout/scan.zx` 与 `forced_wrap.zx` 中按闭合后序追踪真实多行子节点，仅当内部包含块结构（`token.block`）、`enum`、bullet 列表（`token.multiline`）、注释、多行字符串/模板、`>= 4` 项容器或因超 90 列而必须换行的子容器时才视为多行子结构，不再把输入源码残留的 `token.newline` 当作强制换行的依据。
2. **短容器单行折叠发射（`breaks.zx` + `edits.zx`）**：
    - 对 **0–3 项、非块、非 `multiline`、无注释、无必多行子结构**，且折叠后扁平宽度（含当前缩进与尾部标点）**不超过 90 列**的 `[...]`、`fn(...)` 与 `{ ... }`，在进入该容器时对其内部原有的 `token.newline` 发射 `replace: true, newline: false` 折叠为单行。
    - 严格对齐 `rules/代码规范.md` 空格与边缘约束：`[a, b]` 与 `fn(a, b)` 内侧无空格、`{ a: 1, b: 2 }` 内侧保留单空格、`,` 后保留单空格；保持单项多行子结构（如 `foo({ ... })`）外括号紧贴内层不外拆；妥善处理原多行容器末尾的多余尾逗号，避免折叠后留下 `[a, b,]`。
3. **`zxc format` 与 `zxc lint` 单一引擎联动**：
    - `zxc lint` 的排版检查复用同一套 `packages/lint/src/layout/` 引擎；规则生效后须同步完成全仓批量格式化清理，保证零新增告警与幂等性。

### 3.3 分期实施路线

- **`FM-1`（格式化/排版引擎修复与单测）**：改造 `packages/lint/src/layout/{scan,forced_wrap,measure,should_wrap,breaks,edits}.zx` 的多行子节点判定与短容器单行折叠发射；在 `packages/test/` 补齐短数组、短对象、短函数调用、嵌套 `strings.join("", [view_prefix, state])`、超 90 列保持换行、含注释/≥4 项保持换行、尾逗号清理、单项多行紧贴与 `zxc format` 幂等性回归测试。
- **`FM-2`（全仓存量清理与验收；前置：`FM-1` `[x]`）**：对全仓 `.zx`/`.rx` 源码执行 `zxc format --write` 自动折叠存量冗余折行，核验 `zxc format --check`、`zxc lint` 与 `doc_examples_drift_test.ts` 全绿。
