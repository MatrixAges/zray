# 代码卫生治理与 `b"..."` 退役执行方案（`H-clean`）

> **目标读者**：`/goal` 主控与执行者  
> **创建日期**：2026-12-14  
> **决策来源（用户 2026-12-14 确认）**：
>
> 1. 彻底退役 `b"..."` 字节串字面量语法，全仓改用普通 `"..."`（依赖 `string -> u8[]` 零拷贝隐式转换，无目标类型处用显式类型标注 `: u8[]` 或 `.bytes`），并在新 `stage0` 窗口后从编译器和 `lint` 移除 `ByteString`；
> 2. 不允许任何形式的注释（代码即注释），在 `zxc lint` 中实现**可配置**的禁止注释规则（默认面向用户可配、本仓默认开启 + 仓规门禁硬拦截），并清零全仓存量注释；
> 3. 保持 `.zx` 360 行默认硬上限（2026-12-14 由 240 行上调至 360 行；严禁常规验收传 `--max-lines` 绕过），清零全仓超 360 行 `.zx` 文件；
> 4. 三项排在 `S3` 与 `T-clean` 完成之后、`S2-rev` 之前执行。  
>    **登记位置**：[todos_self_hosted.md](todos_self_hosted.md) 与 [HANDOFF.md](自举执行计划/HANDOFF.md)。

---

## 1. 全仓实测基线（2026-12-14 审计，不含 `packages/{test,skills,website}`）

| 治理项                        | 实测存量与分布                                                                                                                                                           | 现状归因                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| :---------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`b"..."` 字节串字面量**     | 共 **`2,220`** 处（`genz: 1,917`、`compiler: 176`、`lint: 121`、`cli: 6`），含 `\xHH` 转义 **`0`** 处                                                                    | 绝大多数位于有明确 `u8[]` 目标类型的字段值（`1,463`）与调用/列表实参（`602`）；无目标类型标注的 `const x = b"..."` 仅 `46` 处（含 `b"."[0]` 等可直接改 `'.'` 的写法），可由 `string -> u8[]` 零拷贝视图直接承载                                                                                                                                                                                                                            |
| **源码注释存量**              | 含 `//` 或 `/*` 注释的 `.zx`（含 `.d.zx`）共 **`404`** 个（`genz: 360`、`compiler: 29`、`cli: 7`、`core: 4`、`std: 3`、`lint: 1`）；含 `<!--` 注释的 `.rx` 为 **`0`** 个 | `genz` 内大量文件残留早期生成目标 Zig 伪代码对照注释，其余包存在解释性行/块注释，偏离“代码即注释”原则且放大文件行数                                                                                                                                                                                                                                                                                                                        |
| **`.zx` 行数超标（`> 360`）** | 不含 `.d.zx` 共 **`30`** 个（`genz: 17`、`compiler: 11`、`lint: 2`）                                                                                                     | 最长文件含 `packages/genz/src/analysis/store/epoch/promote.zx`（`1,442L`）、`packages/compiler/src/backends/hardware/construction/lower/expr.zx`（`1,072L`）、`packages/genz/src/analysis/store/epoch/promote_slice.zx`（`1,010L`）、`packages/compiler/src/backends/hardware/construction/lower/block.zx`（`898L`）、`packages/genz/src/analysis/store/epoch/reader.zx`（`887L`）等；历史验收长期传 `--max-lines 2000` 绕过硬上限导致积压 |

---

## 2. 执行顺序与依赖

- **总体排期**：`S3` → `T-clean` → **`H-C`（可配置禁注释 + 全仓清注释）→ `H-B`（退役 `b"..."`）→ `H-L`（`.zx` 360 行硬上限收口）** → `S2-rev` → `S4–S6`。
- **先 `H-C` 后 `H-L` 的原因**：清掉 `genz` `360` 个文件（尤其 `epoch/`、`json_codec/`）内大段 Zig 伪代码对照注释后，部分超长 `.zx` 文件行数会自然回落或显著瘦身，可避免先拆分再删注释造成的返工与无谓碎片。
- **波次隔离**：`H-C`、`H-B1`、`H-B2`、`H-L` 各自作为独立、可单独归因的清理/功能波次推进，严禁与 `S2-rev`、`S4–S6` 或性能波混编。

---

## 3. Track `H-C`：可配置的禁止注释规则与全仓注释清零

### 3.1 配置与 CLI 设计

1. **CLI 与项目配置开关**：
    - 在 `packages/cli/src/arguments/{const,model,initial,options,lint_options,scan}.zx` 新增 `--no-comments` / `--allow-comments` 开关。
    - 在项目配置（`pkg.yaml` `lint` 节或 workspace lint 配置，如 `lint.no_comments: true`）支持持久化声明，命令行参数显式覆盖配置文件。
2. **`packages/lint/src/` 规则实现**：
    - 复用 ZX 词法阶段已产出的 `comments: Span[]` 与 RX `rx/gap.zx` 的 `<!-- ... -->` 注释扫描（零额外词法扫盘开销），统一拦截任意形式的 `//`、`/* ... */` 与 `<!-- ... -->`。
    - 启用该规则时，按精确 `path:line:col` 输出阻断诊断（定位首条或全部注释）；严格依赖词法/扫描结果，绝不误报字符串、字符或模板字面量内部包含的 `//`、`/*` 文本。
3. **测试覆盖**：
    - 在 `packages/test` 新增回归测试，覆盖默认关闭、开启 `--no-comments` 及开启项目配置后的正反例（单行注释、块注释、行尾注释、RX `<!-- -->` 注释、字符串内伪注释文本）。

### 3.2 全仓存量清零与门禁

- 分批清理 `cli`/`core`/`lint`/`std` → `compiler` → `genz` 共 `404` 个 `.zx`（含 `.d.zx`）文件中的所有注释。
- **质量红线（代码即注释）**：遇到原本靠注释解释意图的晦涩逻辑、位掩码或状态流转时，必须同步通过具名常量、清晰标识符、提炼文件内私有纯函数或职责拆分使代码自解释；严禁只机械删掉注释而留下难以理解的魔数或隐晦状态机。
- **仓规硬门禁**：在 `scripts/check_repo_rules.py` 新增核心包 `.zx`/`.rx` 零注释硬检查（词法感知，跳过引号/模板字面量内部）；验收确认 6 清单生成物逐字节等价、`smoke_stage1.py` 与 `zxc lint --no-comments` 全绿。

---

## 4. Track `H-B`：彻底退役 `b"..."` 字节串字面量语法

### 4.1 阶段 `H-B1`（当前 `stage0` 下可执行：补齐视图边界 + 更新 lint + 全仓 2,220 处清零）

1. **补齐 `string -> u8[]` 隐式转换边界**：
    - 核查并补齐 `packages/compiler/src/zx/analysis/analyzer/expressions/{coerce.zx,hints/conditional.zx}` 中空值合并 `??`、三元 `? :`、列表字面量 `[bytes_val, "a"]`、局部 `const` 传递等上下文下的 `string -> u8[]` 零拷贝隐式视图，并在 `packages/test/tests/language/literals_patterns_test.zig` 补充回归用例。
2. **改造 `packages/lint/src/syntax/style/shortcut/`**：
    - 将 `byte_literal.zx` 改为过渡期废弃规则：拦截源码中的 `b"..."`，提示改用普通 `"..."`（有目标类型位置）或显式 `: u8[]` / `.bytes`（无目标类型位置）；待 `H-B2` 彻底删除语法后再物理删除该过渡规则。
    - 更新 `std_call.zx` 中 `fromTextMessage`：不再提示 `use b"..."`，对字符串字面量实参提示直接写 `"..."`（有目标类型）或显式类型标注/省略 `bytes.fromText`，对动态 `string` 变量维持提示 `.bytes`。
    - 同步更新 `packages/test/tests/ergonomics/shortcut_lint_test.zig`。
3. **先试点后扩面全仓清零**：
    - 先试点 `cli`（`6` 处）+ `lint`（`121` 处），再按诊断 span 结构化扩面迁移 `compiler`（`176` 处）+ `genz`（`1,917` 处）：
        - 有 `u8[]` 目标类型的字段、参数、返回与集合字面量：直接去掉 `b` 前缀；
        - `b"."[0]` 这类字节下标字面量：直接改写为字符字面量 `'.'`；
        - 无目标类型的局部 `const` 绑定：若仅传递给期望 `u8[]` 的位置直接改为普通 `string`，若确需 `u8[]` 则写显式标注 `const x: u8[] = "..."`。
    - 验收：6 清单生成物逐字节等价、`ZXC_CHECK_OWNERSHIP=1` `total=0`、`smoke_stage1.py` 耗时与 RSS 无回退。

### 4.2 阶段 `H-B2`（编译器/lint 移除 `ByteString` 语法 + 新 `stage0` 晋升）

1. **彻底移除 `ByteString` 词法、语法、分析与 lint 路径**：
    - 词法：`packages/compiler/src/zx/frontend/lexer/{advance,begin,const,finish,model,string,token_kind,token_model}.zx`
    - 语法与 AST：`packages/compiler/src/zx/frontend/{parse.zig,module_result.zig}`、`packages/compiler/src/zx/frontend/parser/expressions/{grammar/literal,state/model}.zx`、`packages/compiler/src/zx/frontend/syntax/program/view/expression.zx`
    - 分析与推导：`packages/compiler/src/zx/analysis/analyzer/{expressions/{byte_string,leaf,hints/conditional},source/literal}.zx`（物理删除 `byte_string.zx`）、`packages/compiler/src/rx/analysis/inference/expr/leaf/leaf_prepare.zx`
    - Lint：`packages/lint/src/syntax/atom.zx` 及过渡期的 `byte_literal.zx`
2. **测试与文档同步**：
    - 更新 `packages/test/tests/language/literals_patterns_test.zig`：断言 `b"..."` 触发词法/语法错误拒绝，并全面验证 `string -> u8[]` 零拷贝视图与 `@as([]const u8, ...)` 发射（绝不发射 `fromText`）。
    - 同步更新 `docs/zx_design_doc.md`、`docs/zx_union_switch_literals_find_plan.md`、`packages/skills/rx/编码约定.md`、`rules/代码规范.md`。
3. **固定点晋升**：执行 Tier 2 三阶段逐比特不动点测试并晋升新 `stage0`（在晋升前全仓源码禁止残留任何 `b"..."`）。

---

## 5. Track `H-L`：`.zx` 360 行硬上限清零与禁用 `--max-lines` 绕过

1. **守住默认硬上限**：保留 `packages/cli/src/cli/lint/const.zx` 中 `default_maximum_lines = 360`，禁止修改或调大默认值。
2. **分批按职责拆分超标文件**：在 `H-C` 清零注释后重新盘点剩余超过 360 行的非 `.d.zx` `.zx` 文件（当前基线 `30` 个），按职责拆入同名目录或提取高内聚子模块：
    - 批次 1：`lint`（`2` 个）+ `compiler` 非 hardware 目录文件；
    - 批次 2：`compiler/src/backends/hardware/construction/`（`expr.zx`、`block.zx`、`simplify.zx`、`binary.zx` 等）；
    - 批次 3：`genz/src/analysis/store/epoch/`（`promote.zx`、`promote_slice.zx`、`reader.zx`、`evacuate.zx`、`promote_fields.zx`、`types.zx`、`needs_promotion.zx`）；
    - 批次 4：`genz/src/analysis/host/json_codec/decode/` 及 `genz` 其余超 360 行文件。
3. **拆分质量约束**：严格遵守 [代码规范](../rules/代码规范.md)——按真实职责拆分，严禁机械切片、制造纯转发层或删空行压缩排版；每批必须保证 `unref == 0`、`ZXC_CHECK_OWNERSHIP=1` `total=0`、生成物行为等价且墙钟/峰值 RSS 无回退。
4. **门禁封口**：全仓清零后，常规验收统一执行默认 `zxc lint --no-comments`（严禁传 `--max-lines` 参数），并在 `scripts/check_repo_rules.py` 新增核心包非 `.d.zx` 的 `.zx` 物理行数 `≤ 360` 硬门禁，从脚本层彻底堵死 `--max-lines 2000` 绕过通道。

---

## 6. 验收标准清单

1. **H-C 验收**：`zxc lint --no-comments` 与项目 `lint.no_comments` 配置单测全绿；全仓核心包 `.zx`/`.rx` 注释存量 `= 0`；`scripts/check_repo_rules.py` 零注释门禁启用并通过；6 清单生成物逐字节等价、`smoke_stage1.py` 通过。
2. **H-B 验收**：全仓源码 `b"..."` 存量 `= 0`；编译器与 `lint` 中 `ByteString` / `kind_byte_string` 符号清零；`b"..."` 拒绝测试与 `string -> u8[]` 零拷贝测试全绿；Tier 2 三阶段不动点晋升新 `stage0` 通过。
3. **H-L 验收**：全仓核心包非 `.d.zx` 的 `.zx` 文件物理行数全部 `≤ 360`；不带 `--max-lines` 运行 `zxc lint --no-comments` 全包 `exit=0`；`scripts/check_repo_rules.py` `.zx ≤ 360` 行门禁通过；`unref 0f/0e`、`ZXC_CHECK_OWNERSHIP=1` `total=0`、`smoke_stage1.py` 与 `packages/test` 全绿。
