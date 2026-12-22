# zray 架构深度诊断报告（2026-12-21）

> 诊断本身是只读的：没有改任何代码，也没碰另一个会话正在改的 1,043 个文件。所有数字均为当下实测，标了“推测”的是判断，不是测量结果。
>
> 配套的逐条修复方案见 [zx_architecture_remediation_plan.md](zx_architecture_remediation_plan.md)（`AR-1..31`），已登记到 [todos_self_hosted.md](todos_self_hosted.md)（`DX-22..24` 与 `AR-1..31`）。
>
> **用户已确认方向（2026-12-21）**：“简单、单向”是设计思想，整改只补全原语、守住核心边界；极简泛型在保持极简且收益特别大的前提下先试点量化（`AR-14`）；“满 3,000 行才提交”的规则已经移除（`AR-30`）。

## 0. 结论

**`genz` 和 `compiler` 还有一批值得优先补齐的通用能力：核心痛点集中在所有权用户诊断落在后端且信息偏少、编译器里存在按路径/源码文本/方法名的特判、调试构建栈帧偏大、部分 `genz` 领域代码生成耦合与克隆样板，以及多处文档滞后。** 把这些底层短板补齐、按通用机制收口后，业务代码与自举代码可以明显减少绕写和返工。

---

## 1. 架构层面的主要问题

### 1.1 所有权用户诊断落在后端，前后端分层不清

| 位置                                                                                                                | 规模（实测）  | 实际作用                                                  |
| ------------------------------------------------------------------------------------------------------------------- | ------------- | --------------------------------------------------------- |
| [compiler/src/zx/ownership](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/ownership/check.rx) | **9,794 行**  | 前端单文件所有权/仿射检查，每次只报第一条错误、无源码片段 |
| `genz/src/analysis/loop_copy/`                                                                                      | **4,233 行**  | 实际面向用户输出 `error[ownership-conflict]` 的诊断层     |
| `genz/src/analysis/{uniqueness,heap}`                                                                               | **41,847 行** | 全程序唯一性布局、槽位复用、arena 生命周期与堆来源优化    |
| `genz/src/analysis/{growth,capture}`                                                                                | **11,841 行** | 可增长容器与错误捕获的 Zig AST 代码生成                   |

- [genz README](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/README.md) 约定“只负责 lowering，不替代编译器语义检查”，但用户看到的 `error[ownership-conflict]` 实际由后端 [loop_copy/format.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/loop_copy/format.zx#L106-L130) 报出。
- 后果：
    1. 前端只做单文件检查、后端全程序才拦截跨模块/循环冲突，错误暴露偏晚；前移到前端时需要补齐跨模块所有权摘要，保持分离编译与增量缓存正常。
    2. [assume_capacity.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/collections/workflow/assume_capacity.zx#L57-L74)、[collections/update/reuse.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/collections/update/reuse.zx#L55-L77) 与 [aligned_slice.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/expressions/system_op/aligned_slice.zx#L50-L55) 把所有权冲突变成生成 Zig 里的 `@compileError`，丢失 ZX 行号。
    3. [find_subsequent_ref.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx#L73-L115) 仅按字节偏移查找后续引用，不看控制流，把 `<If>`/`<Else>` 互斥分支里的引用当成冲突证据（`DX-23(1)`）。
    4. `format.zx` 每条报错都从文件头扫两遍算行列，且对几乎所有冲突原因都一律建议 `move shared state to <State>`。

### 1.2 编写复杂算法时的实际痛点

- **调试构建栈帧偏大**：`qualify.zx` 历史递归版在调试构建下单帧吃掉 128 KB 导致爆栈，使编译器源码即使在默认导出支持具名自递归后也不敢使用递归，需要从 `genz` 通用层压低栈帧（`AR-8`）。
- **扁平表遍历与显式栈**：[bounds/prove.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/bounds/prove.zx#L69-L197)、[describe_type.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/describe_type.zx#L40-L93) 等都在扁平 `u32` 下标数组表上维护显式栈；全仓 `walk` 调用 38 次、使用 `Walk.Visit` 的仅 4 个文件，对于简单的纯自底向上树遍历可评估提供更轻量的 `fold` 补充（`AR-9`）。
- **存量错误码绕写**：`loop`/`walk` 内已支持直接 `throw`，但存量代码如 [zstd/decompress.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/std/src/zlib/zstd/decompress.zx#L24-L110) 仍在循环里写 `s.err = 1/2/3`、出循环再抛（`AR-11`）。
- **私有函数 3 参数上限导致的元组凑参**：例如 [adapt_argument.zx:13](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/invocation/execution/adapt_argument.zx#L13) 用三元组 `[Invocation, BorrowedOperand?, u32?]` 绕过参数上限（`AR-12`）。
- **平行数组与通用槽位**：例如 [parser/expressions/state/model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/parser/expressions/state/model.zx#L101-L146) 的 `first/second/third + extra_data` 与 [bounds/model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/bounds/model.zx#L42-L50) 的 `a/b/c/flag`，值得评估列式性能与可读性权衡（`AR-13`）。
- **状态连续传递的样板负担**：另一个在途会话改动的 1,043 个文件（+19,399/−14,740）主要是把 `AstWriter` 改为纯 ZX `EmitState` 进、`{ emit, value }` 出（见 [borrowed_field.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/aggregate/execute/borrowed_field.zx)）。该痛点真实存在，但在不破坏不可变语义、零拷贝与 `throw` 原子性的前提下如何消除样板，需要单独做完整语言设计后再决定，不混入本次编译器整改。

### 1.3 `genz` 职责边界、命名债与样板

- **宿主/领域静态代码生成耦合在 `genz` 内**：`gateway/`（146 文件）与 `host/{cli,node,wasm,json_codec}`（401 文件）共 547 个文件，本质是编译期遍历 `TypeTable` 输出专用 Zig AST 的静态代码生成器。待 `SH-2` 收口且 `genz` 稳定公开 AST/printer 接口后，应拆出为独立的宿主代码生成包（`AR-20`）。
- **`store/` 目录与枚举的旧命名债**：`packages/genz/src/analysis/store/`（422 文件 / 57,985 行）承载的是现役生产 `<State>` 的三纪元无锁快照、事务提交、引用生命周期与增量疏散回收代码生成（见 [store/state/build.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/store/state/build.rx)），与负责函数/循环值布局分析的 `packages/genz/src/analysis/state/` 完全不同。应将其重命名为 `app_state/` 并清理 `StatementKind.Store*` 等旧名，保留全部现役子目录（`AR-21`）。
- **`*_runtime` 构造样板偏长**：`mem_runtime`/`map_runtime`/`arena_runtime`/`vector_runtime`/`page_region_runtime`/`parallel_map_runtime` 逐节点构造大量底层 Zig AST，适合在 `genz` 内部继续抽取结构化 AST 组合辅助函数减重（`AR-22`）。

### 1.4 规模与重复代码

- `genz/src/analysis`：约 **5,564 个 `.zx`/`.rx` 文件、529 个代码目录、约 37.7 万行**；`compiler` 加 `genz` 合计约 **77.1 万行** ZX/RX。
- 精确克隆文件：`compiler/src` + `genz/src` 实测有 **22 组完全相同文件**（全仓 29 组），其中 `host/node/*/guard.zx` 存在 **4 份字节级完全一致**的副本、`add_const.zx` 3 份（`AR-24`）。
- 大型重复编排：[tasks/parallel/execute/run.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/tasks/parallel/execute/run.rx) 长达 **2,065 行**，包含 23 个 `<Call>` 与 28 处 `resume.state.pending` 重复分支（`AR-27`）。

---

## 2. 按名字、路径、源码文本特判的实证与修法

已登记到 [todos_self_hosted.md](todos_self_hosted.md) 的 `DX-24`（`AR-15`）：

**A. 可被绕过或后端文本扫描（优先修）**

| #   | 位置                                                                                                                                                                                                                                                                                                           | 问题                                                                                                                                                                                                                                                                              | 修法                                                                                                                        |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| 1   | [enter.zx:272-312](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx#L272-L312)、[frame.zig:53-78](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/modules/project/execution/delivery/frame.zig#L53-L78) | 按路径段是否含 `std/src/`、`cli/src/` 放行特权调用（用户建同名目录可绕过）；在整份源码里搜 `"std:encoding"` 子串（注释也会命中）；[rx_check.zx:115-126](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/policy/rx_check.zx#L115-L126) 还有第二份 `trusted_utf8` 规则 | 模块解析期按清单赋予“包身份 + 信任级别”，声明侧把受限导出标成 `internal`，统一用“可见性 × 信任级别”判定并删除重复 lint 规则 |
| 2   | [ref_fn_support.zig:50-60](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/ref_fn_support.zig#L50-L60)、[library.zig:824-835](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/backends/zig/library.zig#L824-L835)                                               | 在生成的 Zig 文本里搜 `@import("zxc_standard")` 决定是否补导入；每个库无条件注入 `std:http`                                                                                                                                                                                       | `genz` 构建 AST 时结构化记录实际用到的模块集合，后端按记录生成导入                                                          |

**B. 旁路与散落硬编码（改为通用机制）**

| #   | 位置                                                                                                                                                                                           | 问题                                                                             | 修法                                                                                               |
| --- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| 3   | [infer/update.zx:69-72](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration/infer/update.zx#L69-L72) 及 `infer/`（1,075 行） | 独立预扫描器按 `"push"`/`"append"`/`"appendAssumeCapacity"` 文本猜空数组元素类型 | 纳入既有 `loop` 类型推导，由已解析的 `CollectionKind` 签名回填，完成后删除 `infer/` 与 `skip_list` |
| 4   | [array_static.zx:38](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/array_static.zx#L38)                                    | 在解析表外直接比较 `"withCapacity"` 字符串                                       | 改用 `Array` 静态方法枚举                                                                          |
| 5   | [validate_imports.zx:125-195](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/app_state/validate_imports.zx#L125-L195)                                            | `createState` 等 8 个 API 的名字和报错文案逐个硬编码                             | `std:state` 声明侧打标记，按“模块身份 + 导出标记”判定并用单一报错模板                              |
| 6   | [validate_cap_provider.zx:94-102](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/context/validate_cap_provider.zx#L94-L102)                                      | 每次匹配同时试原名与 `pascalToSnake`                                             | 登记能力时一次规范化，使用点精确比对                                                               |

**C. 其他高收益通用化项**

- **线性 `StateBlock` 字段更新压平**（`DX-22(2)` / `AR-17`）：消除连续 `s.i += 1` 生成 $O(n \times \text{字段数})$ 全字段投影对象链。
- **`bounds/` 有界增量增强**（`AR-16`）：现有 26 文件 / 3,383 行线性单遍引擎已具备通用加减乘移位规则，需为其补按符号 `facts` 索引替代线性扫描，并增加预算受控的无符号区间/位掩码传递与简单循环归纳变量推导。
- **手写类型图遍历收敛**（`AR-18`）：`genz/src/analysis` 中 54 处 `.kinds.map(` 收敛到 `types/reachability/children.zx`。

---

## 3. 工具链与文档摩擦

1. **文档滞后**：9 处已实现能力在 `packages/skills/rx/语法与检查速查.md`、`docs/zx_design_doc.md`、`rules/代码规范.md` 中仍写着“不支持”或“禁用”（`0b/0o`、`\xNN/\0`、`.to_f32/.try_*`、0 参数私有函数、默认导出具名自递归、`loop` 内 `throw`、字段提取所有权描述等），容易误导编写者写出过时绕写（`AR-29`）。
2. **快捷风格自动格式化**：`packages/lint/src/syntax/style/shortcut/` 共 47 条 `use .` 风格提示，其中纯语法唯一等价的规则（如 `== 0` → `.is_zero`、`== null` → `.is_null`、`math.abs(x)` → `x.abs`）应由 `zxc format` 自动改写，减少手动返工（`AR-28`）。
3. **少量假编排与纯转发**：全仓 2,128 个 `.rx` 中，不含分支/循环且仅套一层 `<Call>` 的共 **69 个**（排查时豁免 `<Module fn="..." />`、`pkg.yaml` `entry` 与单原子模块）；`micro_wrapper.zx` 目前仅覆盖裸 `return f(in)`，可扩展到单字段与单层组合转发（`AR-25`/`AR-26`）。
4. **提交流程激励**：原“新增满 3,000 行才提交”门槛已移除，改为按完整模块/子系统提交，净删代码同样计为正向成果（`AR-30`）。

---

## 4. 整改路线（按收益与风险排序）

逐项详细设计、试点范围与验收口径见 [zx_architecture_remediation_plan.md](zx_architecture_remediation_plan.md)（`AR-1..31`）：

| 优先级     | 核心方向                                                                                                                                                                                                                                                           | 对应条目                                                                               |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------- |
| **P0**     | 清零特权路径/源码文本特判、压平 `StateBlock` 与修 `TypeMerge`、修互斥分支证据误报、把所有权用户诊断与 3 处 `@compileError` 前移到前端并支持多条带源码片段报错                                                                                                      | `AR-15`（`DX-24`）、`AR-17`（`DX-22`）、`AR-4`（`DX-23(1)`）、`AR-1`..`AR-3`           |
| **P1**     | 共享行号表与精准修复建议、把调试栈帧压到 `≤ 8 KB`、清循环错误码、私有函数放宽到 5 参数、`bounds/` 有界增量增强、去重克隆与 `run.rx` 拆分、纯语法风格自动格式化、修 9 处文档并扩展 `DX-5`、协作分轨纪律                                                             | `AR-5`、`AR-8`、`AR-11`、`AR-12`、`AR-16`、`AR-24`、`AR-27`、`AR-28`、`AR-29`、`AR-31` |
| **P2**     | `AlignedSlice` 下标不相交证明、精简所有权用户文档、纯树 `fold` / 平行数组 / 极简泛型先评估后试点、有符号静默归零提示、手写类型图遍历与 `legacy` 清点、`genz` 宿主代码生成解耦 / `store/` 改名 `app_state/` / `*_runtime` 组合器瘦身 / 三层分治、微转发与假编排清理 | `AR-6`、`AR-7`、`AR-9`、`AR-10`、`AR-13`、`AR-14`、`AR-18`..`AR-23`、`AR-25`、`AR-26`  |
| **已完成** | 移除 3,000 行提交下限，并修复诊断模式防混杂迁移拦截                                                                                                                                                                                                                | `AR-30`                                                                                |
