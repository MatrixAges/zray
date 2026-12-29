# ZX `const expression` 列表语法、`match` 表达式 Lint 优化与短容器自动折叠方案

> **定位**：（1）参照 `const condition` 的竖向列表语法，新增 `const expression` 列表（`const value_name = ( - ... - add ... )`），支持算术、位运算与空合并连接原语，配合格式化与 Lint 消除丑陋的多行二元运算折行；（2）在 `zxc lint` 层面禁止 `match value { value == true => ... }` 这类冗余/恒真陷阱，并将同主体等值条件式 `match` 收敛为 `match value { ... }`；（3）修复格式化器对原本已换行但未超 90 列的 2–3 项短数组/对象/调用参数不会自动折叠回单行的问题；（4）禁止无括号混用 `&&` 与 `||`（如 `a || b && c` 必须显式加括号），在 `zxc lint` 层面禁止跨行多条件布尔逻辑表达式并强制改用 `condition` 列表、将 `condition` 列表单项宽度限制放宽至 60 列（超宽提示扁平化拆分），且对条件式 `match { a && b => ... }` 多条件换行或超 60 列时**优先直接在 `match` 分支内层使用内联条件列表 `(\n - a\n - and/or b\n) => ...`**（仅当单项超 60 列或为单条件超 60 列/跨行时才扁平拆分至外层 `const`）。
> **核心原则**：纯语法糖与格式化/Lint/语法边界收紧规范（零新 IR 节点种类、零运行时开销、不改变 `genz` 代码生成逻辑）；遵循 `stage0` 安全协议与单一事实源（所有规则全部由 `packages/compiler`、`packages/lint` 与 `packages/cli/src/cli/lint` 自身实现）。
> **排期阶段**：`EX-1..3`（语言能力 + `stage0` + Lint）、`ML-1..2`（纯 Lint、零新语法、免 `stage0`、可独立推进）、`FM-1..2`（纯格式化/Lint 修复、零新语法、免 `stage0`、可独立推进）与 `CL-1..2`（`&&`/`||` 混用强制括号 + 跨行布尔/`match` 分支扁平化 Lint + 60 列放宽与存量清理）。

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

---

## 4. Part D：禁无括号混用 `&&`/`||`、跨行布尔强制 `condition` 列表（60 列上限）与 `match` 分支条件外提扁平化（`CL-1..2`）

> **边界说明**：本部分仅收紧运算符混用括号约束与 Lint 规范，不新增任何新语法（存量源码补括号、拆外层 `const` 或改写 `( - ... )` 条件列表均 100% 兼容现有 pinned `stage0`），与删 Zig 迁移分轨独立推进。

### 4.1 问题根因与实测基线

当前编译器解析器、格式化器与 `zxc lint` 在布尔逻辑表达式上存在四处空白：

1. **允许无括号混用 `&&` 与 `||`（隐式优先级易读错）**：`binary.zx:95-143` 已禁止无括号混用 `??` 与 `&&`/`||`、位运算与算术/逻辑，但 `prepare/{model,operator}.zx` 将 `&&` 与 `||` 归为同一 `Family.Logical`，放行了 `a || b && c` / `a && b || c` 无括号混写（全仓 `.zx`/`.rx` 含跨行在内共 **48 处**，含旧正向用例 `packages/test/tests/language/expressions/logical_or/nested_and.zx`），既容易产生阅读歧义，又会在向自上而下左结合的 `condition` 列表改写时埋下优先级翻转隐患。
2. **只按项数（`> 3` 项）拦截，不按“是否跨行折行”拦截**：`packages/lint/src/condition/{const,check}.zx` 对普通布尔表达式仅在 `terms > 3`（`if` 直接条件 `terms > 2`）时报错；`EX-3` 落地的 `multiline_binary.zx` 仅拦截算术、位运算与 `??`，跳过了 `&&` / `||`（全仓 `.zx` 中 `&&`/`||` 行尾折行达 **2,960 处** / 1,436 文件）。
3. **`=` 等引导符后整串折行漏检**：如 `packages/lint/src/semantic/pitfalls/source/json_key_usage.zx:179-180`：
    ```zx
    const bad_lam =
        ce.kind != ExprKind.Field || a0.kind != ExprKind.Lambda || !a0.count.is_positive
    ```
    单行共 100 列超出 90 列上限，被 `zxc format` 在 `=` 后断行，下一行 88 列刚好放下 3 个逻辑项，既未触发 `terms > 3`，两个 `||` 本身也未换行（全仓 `const x =` 后换行接 `&&`/`||` 多条件组合达 **1,129 处**）。
4. **条件式 `match { a && b => ... }` 超长/跨行缺乏外提扁平化约束，且旧 30 列单项限制过紧**：
    - 全仓条件式 `match { ... }` 分支条件中，存在 **32 处** `> 60` 列多条件分支、**28 处** `> 2` 逻辑项分支、**17 处** `&&`/`||` 在分支条件内跨行折行及 **10 处** `> 60` 列单条件分支；在 `match` 分支内折行或塞多行条件列表会严重破坏 `match` 扁平对齐。
    - 同时旧 `condition` 单项 30 列限制过紧，常规字段比较（如 `in.frames[in.frames.length - 2].kind == FrameKind.Group`，55 列）普遍落在 31–60 列；放宽至 **60 列**后，即便在 3–4 层缩进（12–16 空格）加 `- and `（6 列）下，整行总宽仍为 78–82 列（`<= 90` 列），不会触发二次折行。

### 4.2 规则设计与精确边界（单一事实源）

1. **禁止无括号混用 `&&` 与 `||`（编译器解析器 ZX/RX 共用入口 + `zxc lint`）**：
    - 在 `packages/compiler/src/zx/frontend/parser/expressions/prepare/{model,operator}.zx` 将原 `Family.Logical` 拆分为 `Family.LogicalAnd` 与 `Family.LogicalOr`（RX `fast_path/parse_expr.zx:139-145` 遇到不同逻辑算符已自动回退至该 ZX 解析器，单点修改同时覆盖 ZX 与 RX）。
    - 在 `packages/compiler/src/zx/frontend/parser/expressions/grammar/binary.zx:95-112` 中，当同一括号层级内混用 `LogicalAnd` 与 `LogicalOr`（如 `a || b && c`、`a && b || c`，以及 `condition` 列表单个 bullet 内部如 `- and b || c`）时，直接报语法错误：`"&& cannot be mixed with || without parentheses"`（保留混用 `Coalesce` 时的既有报错 `"?? cannot be mixed with && or || without parentheses"`）；显式加括号 `a || (b && c)` / `(a && b) || c`、拆分为前置具名 `const`、或在 `condition` 列表不同 bullet 行按显式顺序书写均合法。
    - 在 `packages/lint/src/syntax/style/` 同步兜底校验未加括号直连的 `&&`/`||` 混用，确保新编译器晋升前后 `zxc lint` 均一致阻断。
2. **`condition` 列表单项宽度放宽至 60 列并提示扁平化拆分（`packages/lint/src/condition/{const,check}.zx`）**：
    - 将 `expression_width` 由 `30` 调整为 **`60`**（按单项表达式 `span.start..span.end` UTF-8 字符列宽计，不含前导缩进、`-` bullet 与 `and`/`or`/`xor`/`nand`/`nor` 连接词）。
    - 超出 60 列或单项内部跨多行时，诊断文案明确提示**扁平化拆分为前置独立具名绑定**：
        - `wide_condition`: `"condition items must fit in 60 columns; flatten into separate named bindings"`
        - `multiline_condition`: `"condition items must stay on one line; flatten into separate named bindings"`
    - 保持 `nested_condition`（禁嵌套列表）、`complex_condition`（单项最多 3 个逻辑子项）与 `single_item_list`（至少 2 项）不变。
3. **`match-arm-complex-condition`（条件式 `match { ... }` 分支条件：多条件换行/超 60 列优先内联 `(\n - ...\n - ...\n) =>`，单项超 60 列才拆外层扁平 `const`）**：
    - 针对无主体条件式 `match { <cond> => <result>, ... }`（`ExprKind.Match && node.first.is_zero`，排除 `_` 默认分支）的分支条件 `arm.condition`：
        - **直接允许并推荐内联 `condition` 列表**：解析器与 `zxc format` 已原生支持直接在 `match` 分支左侧写：
            ```zx
            match {
                (
                    - a
                    - and b
                ) => result,
                _ => fallback
            }
            ```
            当 `node.condition_list == true` 时，`match_arm_condition.zx` **直接放行**（不报错），由 `expression.zx`（`Mode.Item`）自动对列表内每个 bullet 项执行“单行且 `<= 60` 列”校验——一旦某个 bullet 子项超过 60 列或跨多行，自动报 `wide_condition` / `multiline_condition` 要求将该超长子项扁平拆分至 `match` 外层 `const`。
        - **非列表分支条件的合法范围**：单行、宽度 `<= 60` 列、`<= 3` 个逻辑项（`> 3` 项已由 `Mode.Shortcut` 要求改用 `condition` 列表）、且非算术/位运算 `expression_list`（短小单行如 `a && b => 1` 正常放行）。
        - **非列表分支超限时的两级精准引导**：
            - **多条件组合（`condition_terms >= 2`，含 `&&` / `||`）发生跨行折行或宽度 `> 60` 列**：优先引导直接在 `match` 分支内层改写为内联 `condition` 列表 `(\n - a\n - and/or b\n) => ...`（若拆成列表后某子项仍 `> 60` 列再拆外层扁平 `const`）：
              `"match arm condition wraps or exceeds 60 columns; use an inline condition list '( - a - and/or b ) => ...' (flatten items over 60 columns into outer const bindings)"`
            - **单条件（`condition_terms == 1`，无 `&&`/`||`，或误用 `expression_list`）发生跨行折行或宽度 `> 60` 列**（因单条不能写成 `( - x )` 列表）：引导扁平拆分至 `match` 外层 `const`：
              `"match arm condition wraps or exceeds 60 columns; flatten into an outer const binding"`
4. **`multiline-logical-expression`（其余跨行多条件布尔表达式强制使用 `condition` 列表）**：
    - **拦截场景 A（逻辑运算符跨行或含多行操作数）**：非 `condition_list`（且不属于已由规则 3 报错的 `match` 分支条件根）的逻辑二元表达式（`Operator.LogicalAnd` / `Operator.LogicalOr`）自身跨多行（如 `a &&\n    b`、`a && helper(\n...\n)`）。
    - **拦截场景 B（值槽引导符后折行接多条件布尔组合）**：非 `condition_list` 的多条件布尔根表达式（顶层为 `&&` / `||`，`condition_terms >= 2`）在其宿主值槽引导符（`const x =` / 赋值 `=`、`return`、对象字段 `:`、箭头函数或 `match` 分支右侧结果 `=>`、`if (` 条件或普通分组括号 `(`）与表达式起始位置之间存在换行（如 `const bad_lam =\n    a || b || c`、`return\n    a && b`、`{ ok:\n    a && b }`、`while: s =>\n    s.a && s.b`、`if (\n    a && b\n)`）。
    - **诊断文案**：`"avoid line-wrapped logical expression; use a condition list '( - a - and/or b )' (flatten items over 60 columns into separate named bindings)"`。
    - **精确豁免与去重**：
        - **豁免单条件折行（`terms == 1`）**：非 `match` 分支的不含 `&&`/`||` 单个长比较或长调用（如 `const eq =\n    sameText(...)`、`a ==\n    b`、`a !=\n    b`）不能写成单条退化列表 `( - x )`，合法放行；
        - **豁免多行数组/多参调用的项首换行**：多行数组/元组 `[\n    a && b,\n ...]`、多参换行调用 `fn(\n    a && b,\n    c,\n ...)` 中换行属于外层容器排版，若 `a && b` 自身单行且未超限则放行（`match { ... }` 分支条件统一由上方规则 3 管辖）；
        - **根节点单次报错**：同一条跨行逻辑链仅在最外层根报 1 次，且与 `complex_if` / `complex_shortcut` / `match-arm-complex-condition` 互斥不重复叠报同一 span。

### 4.3 存量清理与实施路线

- **单文件 360 行上限协同**：将存量无括号 `&&`/`||` 混用、超限 `match` 分支条件及跨行布尔表达式重构为扁平外层 `const` 与竖向 `condition` 列表后，若 `.zx` 文件超过 360 行上限，须按职责提取内聚私有纯函数或拆分子模块（严禁机械切片与纯转发微包装）。
- **`CL-1`（解析器 `&&`/`||` 禁无括号混用 + `zxc lint` 三项规则实现与正反例单测）**：
    1. 先清理全仓 **48 处**无括号混用 `&&` 与 `||` 的存量表达式（补显式括号或拆为扁平 `const`，并将旧正向用例 `packages/test/tests/language/expressions/logical_or/nested_and.zx` 更新为带括号正例 + 补无括号反例），随后在 `packages/compiler/src/zx/frontend/parser/expressions/{prepare/model,prepare/operator,grammar/binary}.zx` 落地 `"&& cannot be mixed with || without parentheses"` 语法阻断（同步在 `packages/lint` 兜底）及解析器正反例测试；
    2. 在 `packages/lint/src/condition/{const,check}.zx` 将 `expression_width` 放宽至 `60` 并更新扁平化提示，在 `packages/lint/src/syntax/style/` 落地 `match-arm-complex-condition`（条件式 `match` 分支超 60 列/跨行/> 2 项/内联列表强制外提扁平 `const`）与 `multiline-logical-expression`（跨行 `&&`/`||` 及 `=`/`:`/`=>`/`return`/`if (` 后折行多条件组合强制用 `condition` 列表），更新 `shortcut_lint_test.zig`、`expression_list_test.zig` 与 `options_test.ts`。
- **`CL-2`（全仓存量跨行布尔与超限 `match` 分支清理、阻断收口及文档同步；与 `CL-1` 保持提交点全仓 `zxc lint` 0 报错）**：按严格互斥包轨道（2–3 路 `invoke_subagent` 并发）清理全仓约 4,000 处跨行布尔逻辑与超限条件式 `match` 分支至 `zxc lint` 0 报错（**`match` 多条件分支换行或超 60 列时优先直接在 `match` 里层写成 `(\n - a\n - and/or b\n) => ...` 内联条件列表**，仅当单个子项仍 `> 60` 列或分支本身为无 `&&`/`||` 的单条件超 60 列/跨行时才扁平拆至外层 `const`；同步验证 `smoke_stage1.py` / 三阶段不动点）；同步更新 `SKILL.md`、`rules/代码规范.md`、`docs/zx_design_doc.md`、官网 `packages/website/content/docs/{en,zh,ja,ko}/` 及 `doc_examples_drift_test.ts` 全绿。
