# RX 联合分派 + 字符/字节串字面量 + 集合查找原语 执行计划

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **性质**：三项低风险的**语言能力补齐**，外加一组存量推广。**不新增 RX 标签、不新增 RX 属性、不新增运行库**，守住 [deepthink_optimization.md](deepthink_optimization.md) 宪法。
> **决策来源（用户 2026-12-10 确认）**：RX 联合分派**沿用 `Case value`，不引入 `as`**，载荷通过“开关主体 + 变体名”的流敏感收窄访问；“追加并取行号”选定方案 A，即 `xs.append(v)` 返回 `[T[], u32]`，并入 C3（见 C3.4–C3.6）。
> **排期约束**：每一项都是独立的**功能实现波**，与 P0 生命周期、ABI、性能波分离，三项之间也分波实施。与已排期方案的衔接见 §6。
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「语言能力补齐专项」与 [HANDOFF.md](自举执行计划/HANDOFF.md) §4，由 `/goal` 主控自行安排波次。

---

## 1. 背景与证据（2026-12-10 全仓审计）

| 项                  | 证据                                                                                                                                                                                                                                                                                                            |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| RX 不能分派标签联合 | facade 分发靠 `request_op.zx` 先把联合映射成枚举，再 `Switch`，然后每个变体一个 `unwrap_*.zx`（227 个）加一个 `wrap_*.zx`（207 个），外加一个“不可能为 null”的 `If`（205 处）。例如 [dispatch_lowering.rx](../packages/genz/src/analysis/facade/dispatch_lowering.rx)                                           |
| 没有字符字面量      | 241 处 `case 48:` 这类写法，例如 [digit.zx](../packages/compiler/src/zx/analysis/integer/digit.zx) 用 10 个分支写 `b - '0'`；104 处字节魔数比较。[core/ascii/const.zx](../packages/core/src/ascii/const.zx) 已有 55 个公共常量（151 处引用），但各包仍分散定义了 88 个、而且有重复（如 `ascii_dot` 定义了两次） |
| 没有字节串字面量    | `bytes.fromText(...)` 3,267 次，其中 1,086 次参数是字符串字面量。[bytes.zig](../packages/std/src/bytes.zig) 中 `fromText` 只是 `return text;`，string 与 `u8[]` 在 Zig 侧本来就是同一个 `[]const u8`                                                                                                            |
| 没有查找原语        | 集合变换只有 `Map/Filter/Reduce/Every/Some/Sort`。`.find/.findIndex/.indexOf/.includes` 0 处；147 个“找到即停”的 `loop` 靠 `found` 标志和手动 `index += 1` 手写，例如 [append.zx](../packages/cli/src/cli/abi/plan/append.zx)                                                                                   |

已核实的语言事实：

- ZX 字符串只用双引号（见 lexer [begin.zx](../packages/compiler/src/zx/frontend/lexer/begin.zx) / [string.zx](../packages/compiler/src/zx/frontend/lexer/string.zx)），单引号 `'` 目前没有任何用途，全仓 0 处，可以直接用作字符字面量。
- ZX `match` 已经支持用常量作为值模式，例如 [template/advance.zx](../packages/compiler/src/zx/frontend/lexer/template/advance.zx) 里的 `ascii_double_quote => Mode.Interpolation`。
- 集合 lambda 允许只读捕获外层值，例如 `ordered.map(position => in.exports.callees[position])`；`.some(...)` 直接返回 `bool`。
- RX 已支持在 `If on={$ctx.x != null}` 中把可选值收窄后作为 `in` 使用（见 `dispatch_lowering.rx` 的现有用法）。

---

## Part C1：RX 标签联合分派（沿用 `Case value`）

### C1.1 写法

```xml
<Switch on={$in}>
    <Case value={Request.StableNames}>
        <Call module="../names/analyze" in={$in.StableNames} />
        <Return value={Response.StableNames($ctx.analyze)} />
    </Case>
    <Case value={Request.InlinePrepare}>
        <Call module="../inline/prepare" in={$in.InlinePrepare} />
        <Return value={Response.InlinePrepare($ctx.prepare)} />
    </Case>
</Switch>
```

### C1.2 语义

1. **`Switch on` 接受标签联合**：`Case value={联合.变体}` 匹配变体标签，写法与现在按枚举值分支完全一样。
2. **穷尽检查**：沿用枚举 `Switch` 现有的穷尽规则。所有变体都要覆盖，或者提供 `Default`；同一变体重复写 `Case` 报错。
3. **载荷访问（流敏感收窄）**：在命中的 `Case` 内，开关主体收窄为该变体，`<主体>.<变体名>` 就是载荷，类型由编译器推导。主体可以是任意 RX 值路径（`$in`、`$ctx.result`、`$in.request` 等），访问时写 `$ctx.result.Ok` 这样的形式。嵌套 `Switch` 时各自按自己的主体路径访问，不会混淆。
4. **越界访问报错**：在对应 `Case` 以外写 `<主体>.<变体名>` 会编译失败，诊断指向该访问的 span。联合类型本身没有字段，变体名访问不会和普通字段冲突。无载荷（unit）变体不能用这种方式访问。
5. **变体构造是数据构造**：`联合.变体(值)` 加入 RX 值白名单（与对象、列表构造同级），不算普通函数调用。只允许在**通过 `<Type ... as>` 引入的联合类型**上构造，载荷必须满足 RX 值边界。无载荷变体写成 `联合.变体`，和枚举值一样。
6. **不改 ZX 侧**：ZX 继续用 `match x { U.V(v) => … }` 绑定载荷。是否也给 ZX 增加 `x.V` 收窄访问，不在本计划范围内。

### C1.3 实现要点

- **RX 解析**：语法不变（`Case value` 和字段访问都是现有语法）。
- **RX 值边界**：[rx/analysis/value_rules](../packages/compiler/src/rx/analysis/value_rules/) 中，`Call` 节点当前统一走 `selection`（只放行 `pick`/`omit`）。增加一条判定：如果 callee 是“`Type` 别名.变体”且该别名解析为标签联合，就放行为数据构造。
- **RX 推导**：`Switch` 主体为联合时，在每个 `Case` 作用域内为主体路径登记收窄事实；字段访问解析时，如果是“联合路径.变体名”，只有存在收窄事实才合法，结果类型取载荷类型。复用 `If` 可选值收窄的同一条 refinement 通道，**不新增第二套机制**。
- **IR 与生成**：`Switch` on 联合降级为 ZX 侧已有的 `UnionMatch`；载荷访问降级为对应的载荷投影；构造降级为已有的 `UnionValue`。**零新 `ExpressionKind`**。
- **lint/fmt**：不需要改动。

### C1.4 存量迁移

- 逐个 facade 目录做端到端迁移：把 `request_op` + `unwrap_*` + `wrap_*` + `If != null` 改写为 C1.1 的写法，物理 `git rm` 胶水文件，删除不再需要的 `Op` 枚举。
- 先拿一个 facade 试点（推荐 `genz/src/analysis/facade/dispatch_lowering.rx`，5 个变体），确认生成代码、`smoke_stage1.py`、编译耗时和 RSS 都没有回退后再扩面。预计总共删除约 430 个文件。

---

## Part C2：字符字面量、字节串字面量、区间模式、string → `u8[]` 视图

### C2.1 语法与语义

| 能力                   | 写法                                                                       | 类型 / 语义                                                                                                                                                                                                           |
| ---------------------- | -------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 字符字面量             | `'a'`、`'0'`、`'\n'`、`'\''`、`'\\'`、`'\x7f'`                             | `u8`，只允许 ASCII（0–127）；非 ASCII 或多字符报错。转义集合与字符串一致，外加 `\'` 和 `\xNN`                                                                                                                         |
| 字节串字面量（已退役） | `b"GET "`、`b"\r\n"` → 改用普通 `"..."` / `: u8[]` / `.bytes`              | **2026-12-14 `H-B` 已正式退役并移除该语法**，统一由零拷贝 `string -> u8[]` 视图、`: u8[]` 与 `.bytes` 替代（详见 [zx_code_hygiene_retire_b_comments_lines_plan.md](zx_code_hygiene_retire_b_comments_lines_plan.md)） |
| 区间模式               | `match b { '0'..'9' => …, 'a'..'f' => … }`；`switch` 中写 `case 'a'..'z':` | **两端都包含**；端点必须是同类型编译期常量，且左端 ≤ 右端；区间之间或与单值重叠时报 `duplicate pattern`                                                                                                               |
| 常量模式               | `case ascii_space:`                                                        | `match` 已经支持。`switch case` 如果尚不支持就补齐，与 `match` 一致                                                                                                                                                   |
| string → `u8[]` 视图   | 把 string 直接传给 `u8[]` 参数或字段                                       | 只在**有目标类型的位置**（与整数拓宽方案同一个 coercion 框架）做零拷贝视图转换，不复制。**反向 `u8[]` → string 不做隐式转换**（UTF-8 合法性无法保证）                                                                 |

> 这一节**取代** [zx_match设计.md](zx_match设计.md) “Edges”中“不采纳区间”的旧结论。落地时同步修订该文档。

### C2.2 实现要点

- **lexer**：单引号进入字符模式，只允许一个字符或一个转义，产出整数 token（类型标记为 `u8`）。`b` 后面紧跟 `"` 时识别为字节串 token（`b` 后有空格时仍按标识符处理）。
- **parser / 分析器**：字符字面量就是带 `u8` 类型的整数字面量，可以参与算术运算（`b - '0'`）和比较。字节串字面量的类型为 `u8[]` 静态切片。区间模式在 `match`/`switch` 中新增一种模式节点，降级为 `lo <= x && x <= hi`，或者生成 Zig `switch` 的 `'a'...'z'` 区间分支（结构化 genz 节点）。
- **coercion**：string → `u8[]` 加入 `coerce` 规则；和整数拓宽一样插入显式转换节点，或者在 IR 层直接复用同一表示（Zig 侧都是 `[]const u8`，由实现者选择，但必须保证零拷贝）。
- **fmt/lint**：`zxc fmt` 保持字符和字节串原样输出。新增 lint 提示（语义级，先作为 warning）：
    - `bytes.fromText("字面量")` 改用 `b"..."`；
    - 字节变量与 ASCII 可打印魔数比较或作为 `case` 时，改用字符字面量；
    - 包内重复定义的 ASCII 常量，改用字符字面量或 `core/ascii/const`。

### C2.3 存量迁移

- 由 lint 驱动、**按 span 结构化改写**，不用正则：`case 48:` → `case '0':`，`byte == 45` → `byte == '-'`（只在变量类型为 `u8` 时），`bytes.fromText("x")` → `b"x"`。连续的 `case` 可以合并成区间，例如 `digit.zx` 改成 `'0'..'9' => b - '0'`。
- 分散的 ASCII 常量：消费点全部改用字符字面量后，删除包内重复定义；`core/ascii/const.zx` 视剩余引用情况保留或逐步退役。
- 不改变任何运行时语义。每个包改写后用 `zxc fmt --write`、定向测试和 `smoke_stage1.py` 验证。

---

## Part C3：集合查找原语 + 追加并取行号 `append`

> 2026-12-10 补充：用户在“追加并取行号”的 A/B/C 方案中选定 **A**，并入本节（C3.4–C3.6）。证据：全仓有 **515 处** `integers.narrow(xs.length)`，是全部 `narrow` 调用中最大的一类，用于“追加一行，并用追加前的长度作为新行 id（u32）”。每一处都是 `throws { IntegerOverflow }` 的隐藏失败路径，宿主层还会把这类溢出重映射成 OOM。

### C3.1 API

| 方法                      | 签名         | 语义                                                            |
| ------------------------- | ------------ | --------------------------------------------------------------- |
| `xs.find(x => pred)`      | `T[] → T?`   | 返回第一个满足条件的元素（借用视图，零拷贝），没有则返回 `null` |
| `xs.findIndex(x => pred)` | `T[] → u64?` | 返回第一个满足条件的下标                                        |
| `xs.indexOf(v)`           | `T[] → u64?` | 按值相等查找，`T` 必须是可比较类型（标量、string、枚举）        |
| `xs.includes(v)`          | `T[] → bool` | 等价于 `indexOf(v) != null`                                     |

- 与 `.some` 一致：**直接返回值，不返回二元组**；lambda 规则与现有集合 lambda 相同（只读捕获、不逃逸、无 effect）。
- 字符串上提供 `s.indexOf(b)` / `s.includes(b)`（字节级），与 `std:bytes` 的 `indexOfScalar` 语义对齐；子串查找仍然用 `bytes.indexOfText`，不在本计划范围内。

### C3.2 实现要点

- 在分析器内部以 `TransformOp`（`collections/model.zx`）扩展 `Find`、`FindIndex`，并通过 `calls/list/{plan,finish,finish_search,search_step,search_init,search_cond}.zx` 处理 `indexOf`/`includes`（含 `string` 字节查找），**全部在分析器内直接降级为既有 `Scope` + `Iteration` + `Index` + `Length` + `Some`/`None` IR**，零分配、零新增 `core` `TransformKind`/`CollectionKind` 枚举变体、零 `genz` 改动（仅 `append` 为 C3.4–C3.5 新增 `CollectionKind.Append`）。
- 作用域、所有权与 `ZXC_CHECK_OWNERSHIP` 直接复用集合元素借用与 `Iteration` 语义，无需升级查找专用的 memo / fingerprint 版本。
- 新增测试套件 `test-collections-find-append`（`packages/test/tests/collections/find_append_test.zig`）：命中/不命中/空列表、捕获外层值、嵌套可选 `u32?[]` 查找 `null`、借用元素后的生命周期（`ZXC_CHECK_OWNERSHIP` 零冲突）、`enum` / 拓宽 / `string` 字节版与不可比较类型诊断。

### C3.3 存量迁移

- 只改写“纯线性查找”型 `loop`，即循环体只做“判断 → 置 `found` → 推进下标”。循环体里还有其他状态更新的（例如 `append.zx` 中同时写 `conflicts`）要逐个评估，不机械替换。候选由语义 lint 识别（先作为 warning）。

### C3.4 `append` API

| 方法           | 签名               | 语义                                                                                                                                        |
| -------------- | ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `xs.append(v)` | `T[] → [T[], u32]` | 在末尾追加 `v`，返回新列表和**追加前的长度**（即新元素下标，类型 `u32`）。如果追加前的长度已经超过 `u32` 最大值，抛出运行时错误 `TableFull` |

```ts
const [rows, id] = in.table.rows.append(row)
```

- **与 `push` 的区别**：`push` 返回 `[T[], void]`，不关心下标；`append` 专门服务于“列式表追加并取行号”。两者共存。
- **错误语义**：`TableFull` 走 Runtime 错误通道，并纳入错误效果推导。**严禁宿主把它重映射成 `OutOfMemory`**，新增的宿主处理必须原样透出或映射为携带位置的内部错误码。
- **命名**：列表上目前没有 `append` 方法（全仓唯一的 `.append(` 是 `URLSearchParams` 的方法，属于不同类型，不冲突）。
- **下标宽度**：固定为 `u32`，与全仓列式表 id 惯例一致。日后类型化 id（S5 单字段包装）落地时，可以再扩展为按目标 id 类型返回，本计划不做。

### C3.5 `append` 实现要点

- 在 `CollectionKind` 中增加 `Append`。分析器、所有权、语义缓存编解码、指纹、验证 VM、genz 都**仿照 `Push` 的现有路径**扩展，只多一步“取追加前长度并做一次 u32 范围检查”。生成的 Zig 是 `if (len > maxInt(u32)) return error.TableFull;` 加原地 push，零额外分配；列表独占时原地写入，与 `push` 相同。
- 升级 memo / fingerprint 版本号。
- 测试并入 `collections/find` 套件，或新建 `collections/append`：返回下标正确、连续追加、列表独占时原地写入（`ZXC_CHECK_OWNERSHIP` 无新增冲突）、`TableFull` 错误路径（用小上限的测试钩子或 VM 层模拟，不实际分配 4G 元素）、宿主不把 `TableFull` 映射为 OOM。

### C3.6 `append` 存量迁移

- 新 `stage0` 晋升后，由语义 lint 识别“`const id = integers.narrow(xs.length)` 后紧接 `xs.push(v)`（或等价的 `concat([v])`）”的配对，按 span 结构化改写为 `const [xs2, id] = xs.append(v)`。**严禁正则**。
- 只是读取长度、没有紧接追加的 `narrow(xs.length)`（例如计数、预分配），不在本次迁移范围内，保持原样或等 ergonomics 的 `.tryU32` 处理。
- 每个包迁移后，`narrow` 调用数和宿主 `IntegerOverflow → OutOfMemory` 重映射点应当同步下降，在波次记录中登记两项数字。

---

## Part D：存量推广（已有能力，未采用）

以下能力当前 `stage0` **已经支持**（实施前先用测试确认），不需要等引导器晋升，可以和对应包的其他改造合并成同一波：

| 能力                                                                                            | 存量                                                        | 动作                                                                         |
| ----------------------------------------------------------------------------------------------- | ----------------------------------------------------------- | ---------------------------------------------------------------------------- |
| 点路径展开 `{ ...s, a.b: v }`（S2，测试见 `packages/cli/tests/runtime/cases/spread_nested.zx`） | 1,282 处 ≥2 层嵌套展开，198 处 ≥3 层                        | 语义 lint 识别后按 span 结构化改写；改写前后生成代码一致（不能引入额外复制） |
| string `==`                                                                                     | 12 处 `bytes.equals(bytes.fromText(a), bytes.fromText(b))`  | 改为 `a == b`                                                                |
| `scalar_*` 类型 ID 常量                                                                         | 65 处魔数，如 `operand >= 2 && operand <= 9`、`expected: 5` | 改用常量或常量区间（C2 落地后可以写 `scalar_u8..scalar_f64` 区间模式）       |

---

## 2. 自举顺序硬约束

C1、C2、C3 都需要新编译器支持。自举源码（`compiler`/`genz`/`core`/`lint`/`cli`）在**新 `stage0` 晋升前严禁使用**，只能先在 `packages/test` 中验证。Part D 使用的是现有能力，不受这条限制。

---

## 3. 测试与门禁

- **C1 测试**：`rx/union-switch` 套件。正例：多变体分派、`$ctx.x.V` 主体、嵌套 `Switch`、`Default`、unit 变体、RX 构造联合并 `Return`。反例：漏覆盖变体、`Case` 外访问载荷、对非联合类型调用构造器、构造器参数不满足 RX 值边界、重复 `Case`。
- **C2 测试**：`language/literals` 扩展。字符、转义、非 ASCII 报错、`b"..."` 零拷贝、区间模式（重叠、逆序报错）、`switch case` 常量模式、string → `u8[]` coercion，以及反向转换报错。
- **C3 测试**：见 C3.2。
- **每波门禁**：`smoke_stage1.py` 默认红线（必须通过，严禁 `--allow-perf-regression`）、按本项登记口径执行的 `audit_wave.py`、`check_repo_rules.py`、受影响包的定向测试；四类越界零新增，`unref == 0`；任一波相对固定基线出现 RSS > 1.5x 或墙钟 > +3s，立即回退并重新设计。

---

## 4. 落地后必须同步的文档

- [rx_design_doc.md](rx_design_doc.md)、[rules/RX开发约定.md](../rules/RX开发约定.md)：`Switch` 联合分派、载荷收窄访问、变体构造进入值白名单。
- [zx_design_doc.md](zx_design_doc.md) §6.1 字面量、§6.3 操作符/模式、§8 集合变换。
- [zx_match设计.md](zx_match设计.md)：区间模式改为“已采纳”。
- [packages/skills/rx/编码约定.md](../packages/skills/rx/编码约定.md)：面向用户说明上述写法，不写内部实现。

---

## 5. 风险与对策

| 风险                                | 对策                                                                                                                                                           |
| ----------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| RX 收窄事实与 ZX `match` 语义不一致 | 两者都降级为同一个 `UnionMatch` IR；用等价性测试锁定                                                                                                           |
| `b` 前缀与已有标识符冲突            | 只有 `b` 后**紧邻** `"` 才识别为字节串。2026-12-10 已核查：全仓 `.zx`/`.rx` 中 `b"` 的 16 处匹配全部位于字符串字面量内部（如 `"\\b"`、`"b"`），字符串外部 0 处 |
| `find` 借用元素后的生命周期         | 复用集合元素借用的现有所有权规则，`ZXC_CHECK_OWNERSHIP` 计数不得增加                                                                                           |
| 存量改写误改语义                    | 只做 lint 识别 + span 级结构化改写；每包定向测试；不用正则                                                                                                     |

---

## 6. 与已排期方案的衔接与推荐顺序

1. 当前 P0 Step B 收口；
2. ergonomics Wave A；
3. 整数拓宽 Phase 1、Phase 2；
4. **本方案 C1 → C2 → C3**（各占一个 Tier 1 功能波，彼此不混）；
5. 私有函数 A-1 → `walk` B-1（[zx_private_helpers_and_walk_plan.md](zx_private_helpers_and_walk_plan.md)）；
6. **合并 Tier 2**：已完成 Tier 1 验收的各项功能一起做三阶段不动点并晋升新 `stage0`。如果队列过长，主控可以拆成两次 Tier 2（例如 C1–C3 和整数拓宽先晋升一次），但**不能连续两波都是 Tier 2**；
7. 晋升后按目录推进存量迁移：C1 facade、C2 字面量、C3 查找、Part D 推广与其他方案的存量清理**按目录错开**，同一目录同一波只做一种改造。

---

## 7. 完成判据

- [x] C1：RX `Switch` 联合分派、载荷收窄访问、变体构造落地，`rx/union-switch` 正反例全绿。
- [x] C2：字符字面量、字节串字面量、区间模式、`switch` 常量模式、string → `u8[]` 视图落地，测试全绿。
- [x] C3：`find`/`findIndex`/`indexOf`/`includes` 与 `append`（`TableFull`，不映射为 OOM）落地，测试全绿。
- [x] 新 `stage0` 晋升（与其他方案合并的 Tier 2）。
- [x] C1 facade 胶水全部迁移（`unwrap_*`/`wrap_*`/`request_op`/`Op` 物理删除）。
- [x] C2 魔数、`fromText` 字面量、分散 ASCII 常量存量清零，lint 升为默认硬门禁。
- [x] C3 纯线性查找 `loop` 存量清零；“`narrow(xs.length)` + 追加”配对全部改写为 `append`。
- [x] Part D 推广完成；§4 文档全部同步。
