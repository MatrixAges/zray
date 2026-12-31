# 可嵌套容器式 `<Provider>`、能力叠加包装与 ZX 第二参数 `Context` 注入方案（`PW-1..4`）

> **定位**：在不引入运行时调度、不新增 RX 标签、不要求业务函数手写 `needs`、也不污染 ZX 第一参数 `in: Input` 的前提下，将 RX `<Provider>` 升级为**支持多层嵌套与出块自动恢复的包裹式作用域容器**（保留自闭合顶层写法兼容），支持 **`capability="cap.method"` 单方法直绑**、**内层覆盖外层且实现内调用同能力自动串接外层的洋葱叠加组合**，以及通过 `<Provider ... args={{ ... }}>` 向 **ZX 默认导出函数第二个只读对象参数 `(in: Input, ctx: Context)`** 零成本注入上下文。
> **核心原则**：100% 编译期分层单态化（Zero Runtime）、结构化 IR 降级（严禁源码字符串模板拼接重解析）、保持 `in: Input` 原业务签名不变、保留 `capability="cap"` 整组能力替换对测试沙箱完整性的严格校验；遵循 `stage0` 引导窗口纪律（`PW-3` 晋升新 `stage0` 前自举源码严禁使用新语法）与工具链单一事实源（格式化与 Lint 全部落点 `packages/lint` 与 `packages/cli`）。
> **排期阶段**：`PW-1..4`（紧随当前在途未提交工作树完成后独立推进，与性能/回退修复及删 Zig 迁移严格分离）。

---

## 1. 背景与核心定案

对标 Blood 语言的 `Wrapping layers`，zray 原有的 `<Provider capability="..." with="..." />` 存在四项结构性短板：

1. **仅支持自闭合叶子标签**：作用域只能延续至整个 `<Module>` 或 `<If>` 结束，想在同一模块局部包裹一两个 `<Call>` 被迫拆分子 `.rx` 文件。
2. **多层同能力只会扁平遮蔽，无法叠加组合**：`cap_effective_pairs.zx` 从内向外扫描遇到同名能力直接丢弃外层，且替身内部调原能力会跳过外层 `<Provider>` 直落底层默认实现，无法串成 `[api] [db] connected`。
3. **缺少单方法直绑**：只想拦截 `std:log` 的 `error` 方法时，若 `info` 在别处也被调用，替身模块必须手工补齐整组方法。
4. **缺少层实例私有参数注入**：`<Provider capability=... with=...>` 无法传参，同一包装模块无法以不同配置（如 `{ name: "api" }` 与 `{ name: "db" }`，或动态 `$in.tenant`）嵌套复用。

### 1.1 用户定案的四大设计决策

1. **包裹式嵌套容器 `<Provider> ... </Provider>`**：直接包裹需要注入的 `<Call>` 或子流程，支持任意层嵌套，内层覆盖外层，出 `</Provider>` 立即恢复外层；作用域对数据流（`$ctx.*`）完全透明；保留无子节点的自闭合 `<Provider ... />` 兼容（作用于当前外围块剩余步骤）。
2. **统一 `with` 语义（内层覆盖外层 + 按调用自然区分截断与叠加）**：不新增 `wrap` 属性。被包裹节点永远命中**最内层** `<Provider>`；若内层 `with` 实现内部**调用了**同能力，因其本身处在外层 `<Provider>` 作用域内，编译期自动串接到外层实现（洋葱叠加）；若内层实现**未调用**同能力（如静默实现或 `std:test/log`），外层自然不可达（彻底覆盖截断）。
3. **支持 `capability="cap.method"` 单方法直绑**：写 `capability="logger.error"` 时，`with` 直接指向单个标准 `.zx` 函数模块，仅覆盖 `error` 方法，其余 `debug`/`info`/`warn` 自动透传外层；写 `capability="logger"` 时保持整组能力覆盖（漏实现已调用方法照常编译报错，守护测试沙箱）。
4. **ZX 默认函数第二参数承接只读注入对象 `Context`**：在旧 `{ $store }` 下线后腾出的第二参数位置，允许写 `export type Context = { ... }` 与 `export default function (in: Input, { name }: Context): Output`（或 `(in: Input, ctx: Context)`），由 `<Provider ... args={{ ... }}>` 静态对齐注入，绝不用元组污染第一参数 `in: Input`。

---

## 2. 定稿表面语法与典型用法

### 2.1 多层嵌套叠加 + 出块自动恢复

`log_connected.zx`（业务代码零感知、零修改）：

```zx
import log from "std:log"

export type Input = void

export type Output = void

export default function (in: Input): Output {
    log.error("connected")
}
```

`tag_error.zx`（`in: Input` 保持原签名 `string`，第 2 参数接收只读对象 `Context`）：

```zx
import log from "std:log"

export type Input = string

export type Context = { name: string }

export type Output = void

export default function (in: Input, { name }: Context): Output {
    log.error(`[${name}] ${in}`)
}
```

`main.rx`（无需拆分子 `.rx`）：

```xml
<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
        <Provider capability="logger.error" with="tag_error" args={{ name: "db" }}>
            <Call fn="log_connected" />
        </Provider>

        <Call fn="log_connected" />
    </Provider>

    <Call fn="log_connected" />
</Module>
```

运行输出：

```text
[api] [db] connected
[api] connected
connected
```

### 2.2 内层直接覆盖截断外层

`silent_error.zx`（函数体内不调用 `log.error`，直接截断外层与默认输出）：

```zx
export type Input = string

export type Output = void

export default function (in: Input): Output {
}
```

`override_demo.rx`：

```xml
<Module>
    <Args in={void} out={void} />

    <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
        <Call fn="log_connected" />

        <Provider capability="logger.error" with="silent_error">
            <Call fn="log_connected" />
        </Provider>

        <Call fn="log_connected" />
    </Provider>
</Module>
```

运行输出：

```text
[api] connected
[api] connected
```

### 2.3 动态参数注入（`$in` / `$state`）、`Input = void` 包装与沙箱组合测试

`offset_clock.zx`（原方法 `Input = void` 时签名同样自然对齐）：

```zx
import clock from "std:time"

export type Input = void

export type Context = { offset_ns: u64 }

export type Output = u64

export default function (in: Input, { offset_ns }: Context): Output {
    return clock.monotonicNs() + offset_ns
}
```

`sandbox_wrap_test.rx`（外层 `std:test/log` 截断真实 I/O，内层叠加动态标签，`context` / `state` `<Provider>` 同样支持容器包裹，内部 `$ctx.*` 透明向块外暴露）：

```xml
<Module>
    <Type from="std:test/log" as="TestLog" />

    <Args in={{ tenant: string }} out={TestLog.LogEntry[]} />

    <Provider capability="logger" with="std:test/log">
        <Provider capability="logger.error" with="tag_error" args={{ name: "api" }}>
            <Provider capability="logger.error" with="tag_error" args={{ name: $in.tenant }}>
                <Call fn="log_connected" />
            </Provider>
        </Provider>

        <Call fn="std:test/log.entries" />
    </Provider>

    <Return value={$ctx.entries} />
</Module>
```

---

## 3. 精确语义契约与边界规则

### 3.1 容器式 `<Provider>` 作用域与数据流规则

1. **适用模式全统一**：`<Provider context="..." value={...}>`、`<Provider state={...}>` 与 `<Provider capability="..." with="..." args={...}>` 全部支持容器包裹形态 `<Provider ...> ...steps... </Provider>`。
2. **自闭合兼容**：当 `<Provider ... />` 无子节点（`children.len == 0`）时，保持现行块级延续语义（从声明点起生效直至所在 `<Module>` / `<If>` / `<Case>` / `<Task>` / 外层 `<Provider>` 结束）；当含子节点（`children.len >= 1`）时，仅对所包裹的子树生效，离开 `</Provider>` 立即弹出栈帧恢复外层绑定。
3. **数据流透明**：`<Provider>` 不新建隔离变量命名空间，块内 `<Call>` / `<Task>` 产出的 `$ctx.<step>` 在 `</Provider>` 之后仍可直接引用，且允许块内包含 `<Return>`、`<If>`、`<Switch>`、`<Parallel>`、`<Transaction>`、`<Loop>`、`<Dispatch>`、`<Emit>` 及嵌套 `<Provider>`（`<Transaction>` 与 `<Parallel>` 的既有嵌套禁令穿透 `<Provider>` 照常生效）。

### 3.2 分层链式单态化与跨模块封口契约

1. **词法前缀环境单态化（静态无环）**：
    - 设进入第 `k` 层 `<Provider capability=... with=M>` 前，外围已激活的有效函数重映射表为 `env_{k-1}`（扁平映射 `orig_cap_fn_id -> target_fn_id`）。
    - 编译器先在 `env_{k-1}` 环境下对 `M` 提供的实现函数（及其可达纯 ZX 辅助子图）执行一次单态化克隆，得到已静态绑定了 `env_{k-1}`（及本层 `args` 槽位）的新函数 `M_k`。
    - 随后生成第 `k` 层环境 `env_k`：被本层覆盖的方法映射为 `orig_cap_fn_id -> M_k`，未被本层覆盖的方法（如 `capability="logger.error"` 下的 `logger.info`）直接继承 `env_{k-1}`。
    - 因为每层仅能看见严格外围 `0 .. k-1` 的环境，且嵌套深度由源码静态决定，编译期展开严格单调有界、绝不产生自环递归。
2. **单方法 vs 整组能力校验**：
    - `capability="cap"`（无点号）：`with` 模块必须导出该能力所有在可达调用图中被调用的方法，签名一致；缺失已调用方法继续报 `missing method '...'`。
    - `capability="cap.method"`（含单个点号）：静态校验 `cap` 为已知能力且 `method` 为该能力真实声明的方法（拼错方法名直接报 `unknown method '...' for capability '...'`）；`with` 可指向默认导出单函数的 `.zx` 文件（按默认导出函数匹配 `method`），也可指向导出同名 `method` 成员的模块。
3. **跨子模块自底向上编译的封口（Sealing）语义**：
    - 子模块 `<Call module="sub" />` 先于父模块编译。若子模块内部某调用已被子模块自己的 `<Provider>` 重写为 `M_sub`：
        - 当 `M_sub` 内部仍保留有对原始能力函数 `orig_cap_fn_id` 的调用（即 `M_sub` 自身显式调用了下一层同能力）时，父模块的外层 `<Provider>` 在克隆 `sub` 时会自然将 `M_sub` 末端的 `orig_cap_fn_id` 串接到父模块提供的实现上，保证**跨 `.rx` 模块边界同样能正确叠加组合**（如 `main.rx` 包 `api` → 调 `sub.rx` 包 `db` → 输出 `[api] [db]`）。
        - 当子模块使用的是不调用原能力的截断替身（如 `silent_error` 或 `std:test/log`）时，子模块克隆体中已不存在 `orig_cap_fn_id`，父模块不会误穿透。

### 3.3 ZX 默认函数第二参数 `Context` 与 `args` 契约

1. **ZX 语法约束**：
    - 可执行 `.zx` 文件的默认导出函数支持两种固定头签名：
        - 无注入上下文：`export default function [name](in: Input): Output`
        - 带注入上下文：`export default function [name](in: Input, ctx: Context): Output` 或对象解构 `export default function [name](in: Input, { a, nested: { b } }: Context): Output`
    - 类型名固定为当前文件显式导出的 `export type Context = { ... }`，且底层解析类型**必须是对象（Struct）类型**（非对象类型报 `Context must be an object type`）。
    - 第二参数为纯只读值绑定（不可加 `mut`）；生成器函数（`Seq` / `Cursor`）与 `export extern "c"` 函数禁止声明第二参数 `Context`。
    - 顺手物理移除 `signature.zx` 及前端/模块签名表里早已废弃的旧 `{ $store }` / `has_store` 死状态机分支。
2. **RX `<Provider>` 匹配校验**：
    - `args` 属性仅允许与 `capability` + `with` 同时出现（与 `context`/`value` 或 `state` 混用报错）。
    - `with` 目标函数声明了 `Context` 第二参数时，`<Provider>` 必须提供 `args={...}` 且表达式类型与 `Context` 兼容；目标函数未声明 `Context` 时，传 `args` 报错（整组能力模块中允许部分方法声明同类型 `Context`、其余方法不声明 `Context`）。
    - 带第二参数 `Context` 的 `.zx` 模块若被普通 RX `<Call fn="..." />` 直接调用，编译期报明确契约错误（提示 `Context` 第二参数由 `<Provider ... with="..." args={...}>` 注入）。
3. **零运行时穿透降级（不污染 `Input`）**：
    - 函数的 `input_type` 始终保持为 `Input`（绝不打包改写 `Input` 类型）。
    - **编译期常量特化**：当 `args={{ name: "api" }}` 完全由字面量或编译期常量组成时，在 `cap_rewrite` 克隆 `with` 函数体时直接将该函数的隐式 `Context` 符号引用重写为结构化常量对象 IR 表达式，**零额外参数、零 `stores` 槽位**。
    - **运行期动态值冒泡**：当 `args={{ name: $in.tenant }}` 含运行期表达式时，为该 `<Provider>` 调用点分配唯一只读证据槽 `$__zx_pctx_<site_id>`（记入克隆体的只读 `stores` 表），直接复用 `build_cap_clones.zx` 的 `mergeStores` 自动沿任意深度的纯 ZX 中间辅助函数链向上冒泡至所在 RX 步骤处求值绑定，中间纯 ZX 辅助函数签名与类型表零改动。

### 3.4 延迟副作用与测试分级缓存规则

1. **`useEffect` vs `createListener`**：处理函数体内的 `useEffect` 合成函数归属该 `<Call>` 词法调用图，自动继承该 `<Call>` 所在的 `<Provider>` 包装链；独立 `*.listener.zx` 全局监听器仅受入口根部 `<Provider>` 约束。
2. **`TestTier` 保序摘要**：扩展 `test_tier/model.zx` 的 `ProviderBinding` 记录作用域层级/顺序、目标（含 `.method`）及 `args` 表达式摘要，移除破坏洋葱顺序的无序混排。

---

## 4. 编译器与工具链实现落点地图

| 子系统                            | 具体文件落点                                                                                                                                                                                                                                  | 关键改动内容                                                                                                                                                                                         |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **ZX 函数头与废弃 `$store` 清理** | `packages/compiler/src/zx/frontend/lexer/`、`parser/header/{signature,model,initial}.zx`、`parser/program/`                                                                                                                                   | 移除旧 `{ $store }` 状态机，新增第二参数 `ctx: Context` / `{ ... }: Context` 解析，生成顶层只读符号与解构投影 AST（零源码拼接）。                                                                    |
| **ZX 语义与模块签名导出**         | `packages/compiler/src/zx/analysis/analyzer/signature/`、`zx/modules/{source_signature,project/exports}/`                                                                                                                                     | 校验 `export type Context` 为对象类型，在模块表面签名发布可选 `context_type: TypeId?`，保持 `input_type` 原样不变。                                                                                  |
| **RX Schema 与容器流展开**        | `packages/compiler/src/rx/schema/tree/validate/{spec,admit_child,model}.zx`、`rx/steps.zig`、`rx/analysis/project/prepare/{flow,synthetic}/`                                                                                                  | `<Provider>` 允许 `"args"` 属性及 `0..N` 个 `Body` 子节点；在流准备阶段将带子节点的 `<Provider>` 展开为带精确 `saved_providers` 边界的作用域帧（兼容 `0` 子节点自闭合）。                            |
| **单方法解析与分层单态化**        | `packages/compiler/src/rx/analysis/context/{capability_descriptors,collect_cap_methods,validate_cap_provider,cap_step_call,plan_cap_rewrite,plan_cap_clones,build_cap_clones,widen_cap_captures}.zx`、`project/mixed/{ahead,cap_rewrite}.zig` | 支持 `cap.method` 单方法定位与防拼错校验；入栈时先用外围 `active` 单态化当前层实现以打通任意层洋葱组合；接入 `args` 常量 IR 内联与动态只读槽冒泡；联动 `effect_hooks.zig` 与 `test_tier/digest.zx`。 |
| **格式化与 Lint 单一事实源**      | `packages/lint/src/layout/`、`packages/lint/src/`、`packages/cli/src/cli/lint/`                                                                                                                                                               | 支持容器式 `<Provider>...</Provider>` 多层嵌套缩进排版（无子节点时保持自闭合 `<Provider ... />`）及 ZX `(in: Input, { ... }: Context): Output` 90 列换行幂等排版。                                   |

---

## 5. 分期实施计划与并发子代理轨道拆分（`PW-1..4`）

> **执行纪律**：实施前须先在 `docs/自举执行计划/plans/` 建立独立 `plan-NNN.md`；当 `CODEX_DELEGATION=off` 时，严格按下方互斥 `--owns` 边界通过 `invoke_subagent`（显式传 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，Prompt 中要求先通读根目录 `SKILL.md`，严禁子代理运行 `zig build`）并发调度 2–3 路子代理推进，主控串行构建验证并在每阶段结束后立即 `manage_subagents(Action="kill")` 清理。

### `PW-1`：容器式 `<Provider>...</Provider>`、`capability="cap.method"` 单方法直绑与无参多层叠加单态化

- **并发轨道拆分（3 轨严格互斥 `--owns`）**：
    - **轨道 A（RX Schema、解码与流作用域帧）** `--owns`: `packages/compiler/src/rx/schema/`、`packages/compiler/src/rx/steps.zig`、`packages/compiler/src/rx/analysis/project/prepare/`
    - **轨道 B（单方法解析、分层链式单态化与 `TestTier` 保序摘要）** `--owns`: `packages/compiler/src/rx/analysis/context/`、`packages/compiler/src/rx/analysis/project/mixed/{ahead,cap_rewrite}.zig`
    - **轨道 C（RX 容器 `<Provider>` 格式化与集成测试夹具）** `--owns`: `packages/lint/src/`（RX XML 排版相关）、`packages/test/tests/state/`
- **验收**：多层嵌套容器式 `<Provider>`（`capability`/`context`/`state`）内层覆盖外层、出 `</Provider>` 自动恢复、无参多层叠加洋葱链、内层不调下层直接截断、跨 `.rx` 子模块叠加、`cap.method` 拼错报错、`$ctx` 跨块透明读取及全部存量自闭合 `<Provider ... />` 测试 100% 通过。

### `PW-2`：ZX 第二对象参数 `(in: Input, ctx: Context)`、`<Provider args={{ ... }}>` 常量内联与动态槽穿透（前置：`PW-1` `[x]`）

- **并发轨道拆分（3 轨严格互斥 `--owns`）**：
    - **轨道 A（ZX 前端函数头第二参数解析、解构降级与废弃 `$store` 清理）** `--owns`: `packages/compiler/src/zx/frontend/`、`packages/compiler/src/zx/analysis/`、`packages/compiler/src/zx/modules/`
    - **轨道 B（RX `args` 类型校验、常量内联与动态只读槽冒泡）** `--owns`: `packages/compiler/src/rx/analysis/`、`packages/compiler/src/backends/zig/`（如需适配只读上下文槽发射）
    - **轨道 C（ZX 第二参数 `zxc format`/`lint` 支持与端到端运行单测）** `--owns`: `packages/lint/src/layout/`、`packages/test/tests/`
- **验收**：完整跑通 `Tag("api") + Tag("db")` 复刻用例、`$in`/`$state` 动态 `args` 穿透多层纯 ZX 辅助函数链、`Input = void` 方法带 `Context` 包装、`useEffect` 继承包装栈、非对象 `Context` / 漏传或多传 `args` / 普通 `<Call>` 误调带 `Context` 函数等负向诊断，且 `zxc format` 幂等、`smoke_stage1.py` 耗时与 RSS 曲线无退化（注意：本阶段自举编译器源码自身严禁使用新语法）。

### `PW-3`：三阶段自编译不动点与新 `stage0` 晋升（前置：`PW-2` `[x]`）

- 清缓存执行完整三阶段自编译（`stage0 -> stage1 -> stage2 -> stage3`），确认 `stage2 == stage3` 逐字节一致，并在空闲无干扰环境下单独运行 `smoke_stage1.py` 确认耗时、体积与 RSS 曲线健康后晋升新 `stage0`，正式解锁全仓源码使用容器式 `<Provider>` 与 ZX 第二参数 `Context`。

### `PW-4`：规范、技能与官网四语种文档同步及防漂移闭环（前置：`PW-3` `[x]`）

- **并发轨道拆分（2 轨严格互斥 `--owns`）**：
    - **轨道 A（仓库规范与设计文档）** `--owns`: `SKILL.md`、`rules/{代码规范,RX开发约定}.md`、`docs/{zx_design_doc,rx_design_doc,zx_state_hooks_plan,blood_as_teacher}.md`
    - **轨道 B（官网四语种文档与防漂移校验）** `--owns`: `packages/website/content/docs/{en,zh,ja,ko}/`、`packages/test/tests/ergonomics/doc_examples_drift_test.ts`
- **验收**：所有文档示例通过 `zxc format --check`、`zxc lint` 与 `doc_examples_drift_test.ts` 真实编译检查。
