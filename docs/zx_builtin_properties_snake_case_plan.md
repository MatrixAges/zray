# 内建/扩展属性全面下划线风格（`snake_case`）迁移方案

> **定位**：将 zray 中全部含大写字母的无括号内建/扩展属性（共 **67 项**）统一迁移为 `snake_case`，消除与语言“属性下划线风格”契约的割裂；同步覆盖 ZX/RX 编译器前端、类型推导、条件收窄、State Hooks AST 合成、`zxc lint` 提示、全仓 `.zx`/`.rx` 源码、测试、基准脚本与规范文档。
> **核心原则**：纯前端命名统一与零运行时开销（零新 IR、零额外堆分配、不改变生成 Zig 机器码）；严格遵守自举两阶段安全协议（先双名兼容并晋升过渡 `stage0`，再迁移全仓源码，最后移除旧驼峰兼容并锁死报错）。
> **排期阶段**：`BP-1`–`BP-5`（置顶优先，紧随当前在途提交收口后独立执行，不与删 Zig 迁移混编）。

---

## 1. 背景与命名契约

### 1.1 问题根因

zray 语言契约明确规定：

- **变量与属性**：统一使用 `snake_case`（仅允许 ASCII 小写字母、数字与非首尾/非连续下划线）；
- **函数、方法与 Hook**：统一使用 `camelCase`；
- **类型、枚举与联合变体**：统一使用 `PascalCase`。

但早期在 `docs/zx_ergonomics_and_builtin_properties_plan.md` 与后续扩展中，一批零成本无括号内建/扩展属性（如 `.isEmpty`、`.isNotNull`、`.lastIndex`、`.bitWidth`、`.reduceMax` 等）沿用了 `camelCase` 写法，与普通对象字段及变量下划线风格直接冲突。本方案将全部 **67 项**含大写字母的无括号内建/扩展属性一次性统一为 `snake_case`。

### 1.2 改与不改的严格边界

| 类别                                | 处理策略                     | 具体范围                                                                                                                                                                                                                                                                                                |
| :---------------------------------- | :--------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 含大写字母的无括号内建/扩展属性     | **全部改为 `snake_case`**    | 下方 §2 全量 67 项（含标量类型级常量 `.bitWidth`/`.byteSize` 与 SIMD 向量规约 `.reduce*`）                                                                                                                                                                                                              |
| 已是纯小写单词的内建属性            | **保持不变**                 | `.length`、`.len`、`.size`、`.value`、`.part`、`.first`~`.sixth`、`.last`、`.tail`、`.init`、`.bytes`、`.trimmed`、`.not`、`.sign`、`.abs`、`.floor`、`.ceil`、`.round`、`.trunc`、`.fract`、`.sqrt`、`.bits`、`.ordinal`、`.name`、`.count`、`.min`、`.max`                                            |
| 带括号的方法、函数与 Hook           | **保持不变（`camelCase`）**  | `.findIndex(...)`、`.indexOf(...)`、`.parallelMap(...)`、`.startsWith(...)`、`.sameStorage(...)`、`floats.isFinite(x)`、`strings.trimStart(s)`、`strings.trimEnd(s)`、`bytes.fromText(s)`、`utils.isNil(x)`、`utils.isNotNil(x)`、`Vec.splat(...)`、`useState(...)` 等                                  |
| `packages/genz` 发射给 Zig 的原生名 | **严禁修改**                 | `@tagName`、`@byteSwap`、`@bitReverse`、`std.math.isPowerOfTwo`、`std.math.isFinite`（落点：`packages/genz/src/printer/text/token/names/const.zx`、`packages/genz/src/analysis/expressions/evaluate/builtin_unary_result.zx`、`packages/genz/src/analysis/host/{json_codec,node/napi/codec}/const.zx`） |
| 内部 IR 枚举变体                    | **严禁修改（`PascalCase`）** | `UnaryOperator.IntBitReverse`、`UnaryOperator.FloatIsFinite`、`UnaryOperator.VecReduceMax` 等                                                                                                                                                                                                           |

---

## 2. 67 个扩展属性全量映射表

> 全部 67 项新名称均已核对满足 `packages/lint/src/naming/check.zx` `NameKind.Value` 规则（仅 ASCII 小写字母/数字/下划线，无首尾下划线、无连续下划线）。

### 2.1 可空类型 `T?`（6 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型           | 编译器主要落点                                                                                                                                                                    |
| :------------------ | :------------------- | :----------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `.isNull`           | `.is_null`           | `T?`               | `builtin/{resolve,optional}.zx`、`traversal/projection.zx`、`inference/fields/{builtin,plan}.zx`、`rx/analysis/condition/walk.zx`、`state_hooks/{memo_deps_field,ast_lower/*}.zx` |
| `.isNotNull`        | `.is_not_null`       | `T?`               | 同上                                                                                                                                                                              |
| `.orZero`           | `.or_zero`           | `Num?`             | `builtin/optional.zx`、`inference/fields/builtin.zx`、`state_hooks/memo_deps_field.zx`                                                                                            |
| `.orEmpty`          | `.or_empty`          | `string?` / `T[]?` | `builtin/optional.zx`、`inference/fields/builtin.zx`                                                                                                                              |
| `.orFalse`          | `.or_false`          | `bool?`            | `builtin/optional.zx`、`inference/fields/builtin.zx`                                                                                                                              |
| `.orTrue`           | `.or_true`           | `bool?`            | `builtin/optional.zx`、`inference/fields/builtin.zx`                                                                                                                              |

### 2.2 序列 / 集合 / 字符串（9 项）

| 旧名（`camelCase`） | 新名（`snake_case`）  | 适用类型                         | 编译器主要落点                                                                             |
| :------------------ | :-------------------- | :------------------------------- | :----------------------------------------------------------------------------------------- |
| `.isEmpty`          | `.is_empty`           | `T[]` / `string` / `Map` / `Set` | `builtin/sequence.zx`、`inference/fields/builtin_seq.zx`、`state_hooks/memo_deps_field.zx` |
| `.isNotEmpty`       | `.is_not_empty`       | `T[]` / `string` / `Map` / `Set` | 同上                                                                                       |
| `.isSingle`         | `.is_single`          | `T[]` / `string`                 | `builtin/sequence.zx`、`inference/fields/builtin_seq.zx`                                   |
| `.lastIndex`        | `.last_index`         | `T[]` / `string`                 | `builtin/sequence.zx`、`inference/fields/builtin_seq.zx`                                   |
| `.unsafeUtf8String` | `.unsafe_utf8_string` | `u8[]`（`std/src/` 内部限定）    | `builtin/{sequence,const}.zx`                                                              |
| `.trimmedStart`     | `.trimmed_start`      | `string`                         | `builtin/string_builtin.zx`、`inference/fields/builtin_seq.zx`                             |
| `.trimmedEnd`       | `.trimmed_end`        | `string`                         | `builtin/string_builtin.zx`、`inference/fields/builtin_seq.zx`                             |
| `.isBlank`          | `.is_blank`           | `string`                         | `builtin/string_builtin.zx`、`inference/fields/builtin_seq.zx`                             |
| `.isNotBlank`       | `.is_not_blank`       | `string`                         | `builtin/string_builtin.zx`、`inference/fields/builtin_seq.zx`                             |

### 2.3 数值谓词（13 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型          | 编译器主要落点                                                   |
| :------------------ | :------------------- | :---------------- | :--------------------------------------------------------------- |
| `.isZero`           | `.is_zero`           | 整数 / 浮点       | `builtin/scalar.zx`、`inference/fields/builtin_scalar.zx`        |
| `.isNotZero`        | `.is_not_zero`       | 整数 / 浮点       | 同上                                                             |
| `.isPositive`       | `.is_positive`       | 整数 / 浮点       | 同上                                                             |
| `.isNegative`       | `.is_negative`       | 有符号整数 / 浮点 | 同上                                                             |
| `.isNonNegative`    | `.is_non_negative`   | 有符号整数 / 浮点 | 同上                                                             |
| `.isNonPositive`    | `.is_non_positive`   | 有符号整数 / 浮点 | 同上                                                             |
| `.isEven`           | `.is_even`           | 整数              | 同上                                                             |
| `.isOdd`            | `.is_odd`            | 整数              | 同上                                                             |
| `.isNaN`            | `.is_nan`            | 浮点              | 同上                                                             |
| `.isNotNaN`         | `.is_not_nan`        | 浮点              | 同上                                                             |
| `.isFinite`         | `.is_finite`         | 浮点              | `builtin/float_builtin.zx`、`inference/fields/builtin_scalar.zx` |
| `.isInfinite`       | `.is_infinite`       | 浮点              | 同上                                                             |
| `.isInteger`        | `.is_integer`        | 浮点              | 同上                                                             |

### 2.4 整数位操作与二次幂（6 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型              | 编译器主要落点                                                            |
| :------------------ | :------------------- | :-------------------- | :------------------------------------------------------------------------ |
| `.isPowerOfTwo`     | `.is_power_of_two`   | 无符号整数            | `builtin/scalar_builtin.zx`、`inference/fields/builtin_scalar.zx`         |
| `.leadingZeros`     | `.leading_zeros`     | 无符号整数            | 同上                                                                      |
| `.trailingZeros`    | `.trailing_zeros`    | 无符号整数            | 同上                                                                      |
| `.onesCount`        | `.ones_count`        | 无符号整数            | 同上                                                                      |
| `.byteSwap`         | `.byte_swap`         | `u16` / `u32` / `u64` | `builtin/{scalar_builtin,const}.zx`、`inference/fields/builtin_scalar.zx` |
| `.bitReverse`       | `.bit_reverse`       | 无符号整数            | `builtin/scalar_builtin.zx`                                               |

### 2.5 标量转换（15 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型                 | 编译器主要落点                                                                    |
| :------------------ | :------------------- | :----------------------- | :-------------------------------------------------------------------------------- |
| `.toU8`             | `.to_u8`             | `bool`                   | `builtin/scalar_builtin.zx`、`inference/fields/builtin_scalar.zx`                 |
| `.toU64`            | `.to_u64`            | `bool`                   | 同上                                                                              |
| `.toF32`            | `.to_f32`            | 整数 / 浮点              | `builtin/{scalar_builtin,float_builtin}.zx`、`inference/fields/builtin_scalar.zx` |
| `.toF64`            | `.to_f64`            | 整数 / 浮点              | 同上                                                                              |
| `.toF32Bits`        | `.to_f32_bits`       | `u32`                    | `builtin/{scalar_builtin,const}.zx`                                               |
| `.toF64Bits`        | `.to_f64_bits`       | `u64`                    | `builtin/{scalar_builtin,const}.zx`                                               |
| `.tryU8`            | `.try_u8`            | 更宽整数 / 浮点          | `builtin/{scalar_builtin,float_builtin}.zx`、`inference/fields/builtin_scalar.zx` |
| `.tryU16`           | `.try_u16`           | 更宽整数 / 浮点          | 同上                                                                              |
| `.tryU32`           | `.try_u32`           | 更宽整数 / 浮点          | 同上                                                                              |
| `.tryU64`           | `.try_u64`           | 有符号整数 / 浮点        | 同上                                                                              |
| `.tryI32`           | `.try_i32`           | `u32`/`u64`/`i64` / 浮点 | 同上                                                                              |
| `.tryI64`           | `.try_i64`           | `u64` / 浮点             | 同上                                                                              |
| `.truncU8`          | `.trunc_u8`          | 非 `u8` 整数             | `builtin/scalar_builtin.zx`、`inference/fields/builtin_scalar.zx`                 |
| `.truncU16`         | `.trunc_u16`         | `>= u32` 整数            | 同上                                                                              |
| `.truncU32`         | `.trunc_u32`         | `u64` / `i64`            | 同上                                                                              |

### 2.6 `u8` ASCII 字节属性（10 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型 | 编译器主要落点                                                      |
| :------------------ | :------------------- | :------- | :------------------------------------------------------------------ |
| `.isAscii`          | `.is_ascii`          | `u8`     | `builtin/{byte,byte_name}.zx`、`inference/fields/builtin_scalar.zx` |
| `.isDigit`          | `.is_digit`          | `u8`     | 同上                                                                |
| `.isHexDigit`       | `.is_hex_digit`      | `u8`     | 同上                                                                |
| `.isAlpha`          | `.is_alpha`          | `u8`     | 同上                                                                |
| `.isAlnum`          | `.is_alnum`          | `u8`     | 同上                                                                |
| `.isUpper`          | `.is_upper`          | `u8`     | 同上                                                                |
| `.isLower`          | `.is_lower`          | `u8`     | 同上                                                                |
| `.isWhitespace`     | `.is_whitespace`     | `u8`     | 同上                                                                |
| `.toLower`          | `.to_lower`          | `u8`     | 同上                                                                |
| `.toUpper`          | `.to_upper`          | `u8`     | 同上                                                                |

### 2.7 标签联合（1 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型      | 编译器主要落点                                                                           |
| :------------------ | :------------------- | :------------ | :--------------------------------------------------------------------------------------- |
| `.tagName`          | `.tag_name`          | `TaggedUnion` | `builtin/tagged.zx`、`inference/fields/builtin.zx`、`inference/expr/comp/union_field.zx` |

### 2.8 SIMD 向量 `Vec<T, N>` 规约（5 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型      | 编译器主要落点                                      |
| :------------------ | :------------------- | :------------ | :-------------------------------------------------- |
| `.reduceMax`        | `.reduce_max`        | 数值向量      | `builtin/vector.zx`、`expressions/hints/project.zx` |
| `.reduceMin`        | `.reduce_min`        | 数值向量      | 同上                                                |
| `.reduceAdd`        | `.reduce_add`        | 数值向量      | 同上                                                |
| `.reduceOr`         | `.reduce_or`         | 整数/布尔向量 | 同上                                                |
| `.reduceAnd`        | `.reduce_and`        | 整数/布尔向量 | 同上                                                |

### 2.9 标量类型级常量（2 项）

| 旧名（`camelCase`） | 新名（`snake_case`） | 适用类型                               | 编译器主要落点             |
| :------------------ | :------------------- | :------------------------------------- | :------------------------- |
| `.bitWidth`         | `.bit_width`         | `u8`..`i64` / `f32` / `f64` / `number` | `builtin/type_constant.zx` |
| `.byteSize`         | `.byte_size`         | `u8`..`i64` / `f32` / `f64` / `number` | `builtin/type_constant.zx` |

---

## 3. 全仓影响面实测盘点

### 3.1 编译器与 Lint 实现落点

1. **编译器 ZX 属性解析、诊断与提示（15 文件）**：
    - `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/{resolve,const,optional,scalar,scalar_builtin,float_builtin,byte,byte_name,sequence,string_builtin,tagged,vector,type_constant}.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/projection.zx`（第 199 行 `isNull`/`isNotNull` 诊断拦截）
    - `packages/compiler/src/zx/analysis/analyzer/expressions/hints/project.zx`（第 105–109 行 `reduce*` 类型提示）
2. **编译器 RX 推导、条件收窄与 State Hooks AST 降级（12 文件）**：
    - `packages/compiler/src/rx/analysis/inference/fields/{builtin,builtin_scalar,builtin_seq,plan}.zx`
    - `packages/compiler/src/rx/analysis/inference/expr/comp/union_field.zx`（第 49 行 `tagName`）
    - `packages/compiler/src/rx/analysis/condition/walk.zx`（第 89–90 行 `isNull`/`isNotNull` 流敏感非空收窄）
    - `packages/compiler/src/rx/analysis/state_hooks/memo_deps_field.zx`（第 29–33 行 `isNull`/`isNotNull`/`orZero`/`isEmpty`/`isNotEmpty`）
    - `packages/compiler/src/rx/analysis/state_hooks/ast_lower/{hit_or_init,memo_stmt,memo_unkeyed,memo_unkeyed_deps,mru_touch}.zx`（合成 AST 节点 `field: "isNull"` / `"isNotNull"`）
3. **Lint 快捷属性文案（2 文件）**：
    - `packages/lint/src/syntax/style/shortcut/{const,std_call}.zx`

### 3.2 全仓 `.zx`/`.rx` 消费源码实测规模（5,439 文件 / 14,738 行）

| 包 / 目录                         | 受影响 `.zx`/`.rx` 文件数 |   匹配行数 |
| :-------------------------------- | ------------------------: | ---------: |
| `packages/compiler`               |                     2,569 |      7,059 |
| `packages/genz`                   |                     1,379 |      3,048 |
| `packages/cli`                    |                       691 |      1,487 |
| `packages/std`                    |                       479 |      2,174 |
| `packages/lint`                   |                       145 |        552 |
| `packages/core`                   |                        78 |        180 |
| `packages/pkgs`                   |                        51 |        107 |
| `packages/test`                   |                        37 |        118 |
| `skills/simd-json-benchmark`      |                         2 |          3 |
| `skills/simd-toolchain-benchmark` |                         8 |         10 |
| **合计**                          |                 **5,439** | **14,738** |

> 另：最高频前 8 项为 `isNotNull`（4,029）、`isNull`（2,373）、`isZero`（1,321）、`isNotZero`（1,102）、`isNotEmpty`（985）、`isEmpty`（938）、`orZero`（576）、`orEmpty`（526）。

### 3.3 测试、脚本与文档影响面

- **测试套件（共 93 个测试文件）**：重点含 `packages/test/tests/ergonomics/{builtin_properties_test.zig,shortcut_lint_test.zig}` 及各模块单元测试夹具。
- **仓库脚本**：`scripts/test_repo_rules.py:341`。
- **规范与用户文档**：`rules/代码规范.md`、`rules/定时巡检与瓶颈分析规范.md`、`docs/zx_design_doc.md`、`docs/rx_design_doc.md`、`packages/skills/rx/编码约定.md`、`packages/skills/rx/语法与检查速查.md`、`packages/website/`（复核零残留）。

---

## 4. 自举两阶段安全协议

当前固定 `stage0` 引导器仅识别旧驼峰扩展属性。若在同一个步骤里既删掉旧驼峰名又把编译器自身的 `.zx`/`.rx` 源码改成下划线名，`stage0` 将无法编译新编译器。因此必须严格按两阶段推进：

1. **阶段一（`BP-1`）**：先让 ZX/RX 编译器前端、类型推导、条件收窄与 `memo_deps_field` **双名兼容**（同时识别旧驼峰与新 `snake_case`），完成三阶段不动点（`stage1 == stage2 == stage3`）并晋升**过渡 `stage0`**；
2. **阶段二（`BP-2`–`BP-5`）**：基于新过渡 `stage0` 完成全仓源码、Lint 提示、测试、脚本与文档迁移，确认零旧名残留后移除旧驼峰兼容分支并锁死报错，再完成终局三阶段不动点并晋升**终局 `stage0`**。

---

## 5. 五阶段分步实施与并发轨道（`BP-1`–`BP-5`）

### `BP-1`：双名兼容接入与过渡 `stage0` 晋升（纯语言能力兼容，不迁 Zig）

- 在 `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/` 抽出共享属性名规范化函数 `normalize_name.zx`（将全部 67 项旧驼峰映射到规范 `snake_case`，未知名称原样透传），保持零新 IR、零额外堆分配；
- 同步接入 §3.1 全部 ZX（15 文件）与 RX（7 文件，含 `inference/fields/*`、`union_field.zx`、`condition/walk.zx`、`memo_deps_field.zx`）位置；`state_hooks/ast_lower/*.zx` 的 5 处合成节点暂留 `BP-2` 与源码同步切换（在过渡 `stage0` 下旧名和新名均可被解析）；
- 在 `packages/test/tests/ergonomics/builtin_properties_test.zig` 补齐 67 项 `snake_case` 属性、RX `<If>` 条件非空收窄与对象同名字段 `is_null` 优先正反例测试；
- 验收与晋升：先过 `smoke_stage1.py` 默认红线（`<= 12.0s / <= 1200 MB`），再执行一次清缓存三阶段不动点（`stage1 == stage2 == stage3`）并晋升过渡 `stage0`；
- 门禁：`audit_wave.py --base HEAD --diagnosis-gate --check-serve`（合并为本阶段第 1 笔里程碑提交）。

### `BP-2`：确定性迁移全仓 `.zx`/`.rx` 源码（先试点再 3 轨并发）

- 先在 scratch 目录编写确定性词法/AST 迁移脚本，严格遵守 4 条防误伤规则：
    1. 跳过字符串、字符与模板字面量内部文本；
    2. 跳过紧跟 `(` 的方法/函数调用（如 `floats.isFinite(x)`、`strings.trimStart(s)`）；
    3. 跳过对象类型与字面量字段声明键（如 `{ is_empty: bool }` 与普通用户字段）；
    4. 精确识别 RX XML 属性中的 `{...}` ZX 表达式边界，绝不修改 XML 标签名或静态字符串属性值。
- **小范围试点**：先对 `packages/core`（78f / 180L）运行脚本，人工核验 `git diff` 零误伤、定向编译单测与 `zxc format --write` 二次幂等后再全仓铺开。
- **3 条严格互斥 `--owns` 并发轨道**（使用 `invoke_subagent`，显式传 `Model="Gemini Helium (High)"`，`Workspace="inherit"`，子代理严禁跑 `zig build` 或无路径参数的全局 `zxc format --write`）：
    - **轨 A**：`packages/core`、`packages/lint`、`packages/pkgs`、`packages/std`（753 文件）
    - **轨 B**：`packages/genz`、`packages/cli`（2,070 文件）
    - **轨 C**：`packages/compiler`（2,569 文件，同步将 `rx/analysis/state_hooks/ast_lower/{hit_or_init,memo_stmt,memo_unkeyed,memo_unkeyed_deps,mru_touch}.zx` 合成 `field` 切换为 `"is_null"` / `"is_not_null"`）
- 每轨完成迁移后对 `--owns` 内已修改文件运行 `zxc format --write <路径>`（吸收名称增加 1–3 字符触发的 90 列换行）；全部子代理完成后立即清理子会话，由主控串行跑构建与 `smoke_stage1.py`。

### `BP-3`：Lint 提示升级 + 测试/基准/脚本/文档同步迁移（3 轨并发）

- **3 条严格互斥 `--owns` 并发轨道**（`Model="Gemini Helium (High)"`，`Workspace="inherit"`）：
    - **轨 A**：`packages/lint/src/syntax/style/shortcut/{const,std_call}.zx` 与 `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/const.zx` 诊断文案全面切为 `snake_case`（如 `"use .is_empty instead of ..."`、`".is_null/.is_not_null requires an optional type"`）；
    - **轨 B**：`packages/test/`（93 个测试文件 + 37 个 `.zx`/`.rx` 夹具）、`skills/simd-json-benchmark/`、`skills/simd-toolchain-benchmark/` 与 `scripts/test_repo_rules.py:341`；
    - **轨 C**：`rules/代码规范.md`、`rules/定时巡检与瓶颈分析规范.md`、`docs/zx_design_doc.md`、`docs/rx_design_doc.md`、`packages/skills/rx/{编码约定,语法与检查速查}.md`、`packages/website/`（复核并更新），并在历史设计文档 `docs/zx_ergonomics_and_builtin_properties_plan.md` 顶部补充“后续已按本方案统一为 `snake_case`”的简短标注（不重写历史正文）。
- 主控串行验证 `shortcut_lint_test`、`builtin_properties_test`、`doc_examples_drift_test.ts` 与 `test_repo_rules.py` 全绿。

### `BP-4`：正式下线旧驼峰兼容分支并锁死报错

- 全仓扫描非历史归档目录确认 67 项旧驼峰扩展属性残留 `== 0`；
- 移除 `normalize_name.zx` 及 ZX/RX 全部 67 项旧驼峰兼容映射（不再接受 `.isEmpty` 等旧名）；
- 可选在未知属性错误路径补充清晰迁移提示（例如 `unknown property '.isEmpty'; use snake_case '.is_empty'`）；
- 在 `builtin_properties_test.zig` 补充负向测试锁定全部代表性旧驼峰名必报错，杜绝后续回流。

### `BP-5`：终局三阶段不动点、终局 `stage0` 晋升与全量验收

- 清缓存执行 `stage0 -> stage1 -> stage2 -> stage3`，核验 `stage2 == stage3` SHA-256 逐字节一致并晋升终局 `stage0`；
- 独立空闲环境下运行 `smoke_stage1.py`（核验稳态 `<= 12.0s / <= 1200 MB` 无退化）；
- 运行完整 `verify_tier1.py`、`zxc lint` 全仓零告警、`zxc format --check` 二次幂等、`unref == 0`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`；
- 提交节奏：建议 `BP-1` 为第 1 笔里程碑提交，`BP-2`–`BP-5` 合并为第 2 笔里程碑提交（或 `BP-2`+`BP-3`、`BP-4`+`BP-5` 两笔），严禁拆成零碎小提交。

---

## 6. 关键风险与防坑清单

1. **90 列换行联动**：新属性名普遍加长 1–3 个字符（如 `.isNotNull` 10 → `.is_not_null` 12），会让原本 88–90 列的语句超宽，必须随迁移同步运行 `zxc format --write <路径>`，避免 `zxc lint` 大面积报行宽错误。
2. **同名函数/方法误伤**：`floats.isFinite(x)`、`strings.trimStart(s)`、`strings.trimEnd(s)`、`bytes.fromText(s)` 等紧跟 `(` 属于方法/函数调用，迁移脚本必须严格排除。
3. **`packages/genz` Zig 发射词法误伤**：`@tagName`、`@byteSwap`、`@bitReverse`、`std.math.isFinite`、`std.math.isPowerOfTwo` 是发射给 Zig 编译器的标识符，严禁修改。
4. **State Hooks AST 合成隐式依赖**：`rx/analysis/state_hooks/ast_lower/*.zx` 与 `memo_deps_field.zx` 直接硬编码 `"isNull"` / `"isNotNull"` / `"orZero"` / `"isEmpty"` / `"isNotEmpty"`，若漏改会在 `BP-4` 撤除旧兼容后导致 `useMemo` / `useState` 全部报错。
5. **文档与仓规测试漂移**：`packages/test/tests/ergonomics/doc_examples_drift_test.ts` 与 `scripts/test_repo_rules.py` 会直接拿真实 `zxc` 编译文档/夹具代码片段，必须在 `BP-3` 与源码同步更新。
6. **性能零退化**：属性名解析仅发生在编译器前端语义期，不改变生成的 Zig 代码、分配器行为或运行库；`BP-1` 与 `BP-5` 仍须在空闲环境下单独跑通 `smoke_stage1.py` 确认无退化。

---

## 7. 验收清单

- [ ] 全部 67 项 `snake_case` 内建/扩展属性在 ZX、RX 表达式及 RX `<If>` 条件收窄中均通过编译与语义测试；
- [ ] 对象存在同名字段（如 `is_null: bool`）时用户字段优先于内建属性；
- [ ] 旧驼峰扩展属性（如 `.isEmpty`、`.isNotNull`、`.lastIndex`、`.bitWidth`、`.reduceMax`）在 `BP-4` 后一律编译期报错，并给出清晰提示；
- [ ] 方法/函数调用（`floats.isFinite(x)`、`strings.trimStart(s)` 等）与 `packages/genz` Zig 原生名（`@tagName`、`@byteSwap`、`@bitReverse`、`std.math.isFinite`、`std.math.isPowerOfTwo`）保持不变且无误伤；
- [ ] 非历史归档目录（`packages/`、`rules/`、`docs/{zx,rx}_design_doc.md`、`scripts/`、`skills/simd-*`）旧驼峰扩展属性残留 `== 0`；
- [ ] `zxc lint` 全仓零告警、`zxc format --check` 二次幂等、`unref == 0`、`doc_examples_drift_test.ts` 与 `test_repo_rules.py` 全绿；
- [ ] `BP-1` 与 `BP-5` 三阶段自编译 `stage2 == stage3` 逐字节一致，且 `smoke_stage1.py` 空闲隔离稳态达标（`<= 12.0s / <= 1200 MB`）。
