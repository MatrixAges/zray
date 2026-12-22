# zray 架构诊断整改方案（AR-1..AR-31）

> 来源：2026-12-21 架构深度诊断（[zx_architecture_diagnosis.md](zx_architecture_diagnosis.md)），覆盖 `packages/{compiler,genz,std,lint}`。已在 [todos_self_hosted.md](todos_self_hosted.md) 登记过完整明细的 `DX-22`/`DX-23`/`DX-24` 此处只写引用。
>
> **总原则**：“简单、单向的业务流程”是设计思想，守住零拷贝、严格所有权（显式 `copy(...)`）、无反射/无通用 `comptime`、`packages/std` 纯净及既有语言与风格约定。
>
> **执行约束**：涉及 ABI、代码生成、所有权或批量迁移的条目，先选 1–2 个代表性模块试点，验证正确性、冷构建耗时、峰值内存与产物体积均不退化后再铺开（见 [WAY.md](../WAY.md)）。实施前在 `docs/自举执行计划/plans/` 建立独立计划文件。

## 优先级总览

| 优先级     | 条目                                                                                                                      |
| ---------- | ------------------------------------------------------------------------------------------------------------------------- |
| **P0**     | `AR-15`（`DX-24`）、`AR-17`（`DX-22`）、`AR-4`（`DX-23(1)`）、`AR-1`、`AR-2`、`AR-3`                                      |
| **P1**     | `AR-5`、`AR-8`、`AR-11`、`AR-12`、`AR-16`、`AR-24`、`AR-27`、`AR-28`、`AR-29`、`AR-31`                                    |
| **P2**     | `AR-6`、`AR-7`、`AR-9`、`AR-10`、`AR-13`、`AR-14`、`AR-18`、`AR-19`、`AR-20`、`AR-21`、`AR-22`、`AR-23`、`AR-25`、`AR-26` |
| **已完成** | `AR-30`（移除 3,000 行提交下限）                                                                                          |

---

## A. 所有权诊断与检查分层

### AR-1 所有权用户诊断统一从 `genz` 前移到 `compiler`

- **问题**：`packages/compiler/src/zx/ownership/`（9,794 行）目前只做单文件检查，而向用户报出 `error[ownership-conflict]` 的代码在后端 `packages/genz/src/analysis/loop_copy/`（4,233 行），与 `packages/genz/README.md`“只负责 lowering，不替代语义检查”的分工不符。`genz` 里的 `uniqueness/`（40,126 行）与 `heap/`（1,721 行）承担全程序槽位布局与 arena 优化，`growth/`（11,177 行）与 `capture/`（664 行）承担 Zig AST 代码生成。
- **修法**：
    1. 梳理 `loop_copy/` 检测的全部跨模块/循环冲突原因（`LoopCapture`、`SubsequentRef`、`AliasBinding`、`BorrowedInput`、`MissingCapacity`、`ReadonlyConstant`），在 `compiler` 侧补齐跨模块所有权摘要（同步更新增量缓存指纹，不破坏分离编译）。
    2. 将面向用户的冲突判定与报错上移至 `compiler`，结论写入 IR；`genz` 保留布局、槽位复用与 arena 优化分析，仅消费前端事实，不再产出用户级 `error[ownership-conflict]` 诊断。
    3. 迁移完成后删除 `loop_copy/` 的用户诊断路径。
- **试点**：先迁 `ConflictReason.LoopCapture` 和 `SubsequentRef`，拿 `std:bytes`、`std:compress` 做对照。
- **验收**：`packages/genz/src` 不再包含 `error[ownership-conflict]` 等用户诊断文案；现有所有权测试行号与原因一致或更准；冷构建耗时和峰值内存不退化。

### AR-2 一次报多条所有权错误，并带源码片段（前置 `AR-1`）

- **问题**：`packages/compiler/src/zx/ownership/check.zig:39-43` 和 `result.zx` 只返回第一条 `outcome.diagnostic`，报错只有 `路径:行:列`，没有源码片段。
- **修法**：改为收集诊断列表（默认上限 20 条，同一根变量的连锁错误去重只报首条），统一接入诊断渲染器输出源码行、`^~~~` 标位及“仍在使用”证据位置附注。
- **验收**：同一文件 3 处独立冲突一次报出 3 条，每条均带源码片段。

### AR-3 清除 `genz` 中面向用户的所有权 `@compileError`（随 `AR-1`）

- **问题**：以下 3 处把所有权冲突降成生成 Zig 里的 `@compileError`，丢失 ZX 行号：
    - `packages/genz/src/analysis/collections/workflow/assume_capacity.zx:57-74`
    - `packages/genz/src/analysis/collections/update/reuse.zx:55-77`
    - `packages/genz/src/analysis/expressions/system_op/aligned_slice.zx:50-55,93`
- **修法**：随 `AR-1` 由前端判定缓冲独占性、容量预留与 `AlignedSlice` 可写所有权，失败报出带 ZX 行号的诊断；上述 3 处改为编译器内部断言（保留 `host/{wasm,node}` 与 `map_runtime` 中非所有权的内部静态守卫）。
- **验收**：上述 3 处不再向用户生成 `@compileError`；补齐非独占缓冲调用 `appendAssumeCapacity` 与非独占 `AlignedSlice` 写入报 ZX 行号的回归测试。

### AR-4 证据检索忽略互斥分支

- 已登记为 `DX-23(1)`。先在 `loop_copy/find_subsequent_ref.zx` 复用 `uniqueness/sites/exclusive.zx` 的 `apart(...)` 过滤互斥分支；`AR-1` 落地后在前端控制流区域统一维护。

### AR-5 共享行号表与按冲突原因分化的修复建议

- **问题**：`packages/genz/src/analysis/loop_copy/format.zx:13-33,62-83` 每条诊断都从文件开头逐字节扫两遍算行列，且第 112/114/116/120/122/129 行一律建议 `move shared state to <State>`。
- **修法**：解析阶段建一次行首偏移表（二分查找）供全部诊断共用；按 `ConflictReason` 精准给建议（后续引用提示挪动读取或 `copy(x)`；loop 捕获提示放进 loop 状态；只读输入提示 `copy(x)`；仅跨调用共享状态才提 `<State>`）。
- **验收**：每种冲突原因各补一条快照测试。

### AR-6 `AlignedSlice` 变量下标不相交判定（前置 `AR-16`）

- **问题**：`packages/genz/src/analysis/uniqueness/sites/access_path.zx:149-155`（由 `contested.zx` 调用，用于 `AlignedSlice` 原地写顺序检查）遇到 `Index` 直接保守判定可能重叠。
- **修法**：接入 `AR-16` 的 `bounds/` 区间事实，当同一 `AlignedSlice` 的 `a[i]` 与 `a[j]` 可证明 `i != j` 时放行顺序重排，证明不了时保持保守拒绝。
- **验收**：补 `AlignedSlice` 同缓冲已证不相交下标与可能重叠下标正反例测试。

### AR-7 精简面向开发者的所有权文档（随 `AR-29`）

- **修法**：重写 `packages/skills/rx/` 所有权章节，把日常必懂内容收束为 3 条主线——**输入只读借用**、**独占值/循环可写缓冲可原地更新**、**需要两份独立存储时显式 `copy(x)`**；仿射句柄（`Cursor`/`Task`）和内部细节放到进阶节。
- **验收**：所有权基础章节不超过一页，示例全过文档编译检查。

---

## B. 栈帧、遍历、数值安全与极简泛型

### AR-8 缩减 `genz` 调试构建栈帧

- **问题**：`genz` 生成代码在调试构建下容易产生超大栈帧（历史 `qualify.zx` 单帧曾达 128 KB 爆栈），制约默认导出具名自递归与复杂函数。
- **修法**：排查生成代码大栈帧根源，在 `genz` 通用层改为大于阈值的值按只读引用借用、互斥分支临时槽位复用、交给 Zig/LLVM 原生决策内联，目标调试构建单帧 `≤ 8 KB`。
- **验收**：代表性大函数调试构建单帧 `≤ 8 KB`，冷构建耗时、峰值 RSS 与运行性能不退化。

### AR-9 面向纯自底向上树遍历的轻量 `fold`（先评估）

- **问题**：`walk` 暴露帧、`local`、`values`、`Walk.Visit`/`Done`，适合复杂上下文与 DAG 状态机，但对简单自底向上树归约偏繁琐。
- **修法**：作为 `walk` 的轻量补充，评估提供针对纯树结构的 `fold` 语法糖（仍由编译器降级为显式栈，禁止可逃逸闭包）；不替代含 DAG 记忆化、符号表跳转或流敏感状态回滚的显式栈。
- **验收**：选 2–3 个纯树遍历点试点，代码行数明显减少且性能不退化后再推广。

### AR-10 有符号转无符号 `.try_*.or_zero` 风险告警

- **问题**：对有符号整数直接写 `.try_u*.or_zero` 时，如果上游未保证非负，负数会被静默归零。
- **修法**：维持 `.try_*`（返回 `T?`）与 `integers.narrow*`（越界抛 `IntegerOverflow`）的安全窄化体系；在 `zxc lint` 中对**未在上下文证明非负的有符号整数**调用 `.try_u*.or_zero` 给出警告，并排查清查全仓真实风险点。
- **验收**：全仓高风险有符号静默归零点排查完毕并补回归测试。

### AR-11 清理 `loop` 里的旧整数错误码绕写

- **问题**：`loop`/`walk` 内已支持直接 `throw`，但存量代码（如 `packages/std/src/zlib/zstd/decompress.zx:28,43-66,100-110`）仍用 `s.err = 1/2/3` 出循环再 `throw`。
- **修法**：扫出全仓此类存量模式，逐个改为循环内直接 `throw`，在 `zxc lint` 补对应提示。
- **验收**：存量清零，相关测试全绿。

### AR-12 私有纯函数位置参数上限放宽到 5 个

- **问题**：3 个位置参数上限导致出现用元组凑参数的绕写（如 `packages/genz/src/analysis/invocation/execution/adapt_argument.zx:13` 的 `[Invocation, BorrowedOperand?, u32?]`）。
- **修法**：私有纯函数位置参数上限放宽到 5 个（≥ 6 参数仍收束为对象参数）；`zxc lint` 对超过 10 字段的巨型 `Input` 仅输出“建议按职责拆分”的提示，不阻断。
- **验收**：用元组凑参数的私有函数绕写清零。

### AR-13 平行数组与通用槽位评估（先评估）

- **问题**：`compiler/src/zx/frontend/parser/expressions/state/model.zx:101-146` 与 `genz/src/analysis/bounds/model.zx:42-50` 的通用字段可读性偏低。
- **修法**：先出评估结论，区分是列式局部性性能选择还是历史惯性；历史惯性直接改标签联合，性能选择则必须确认不破坏 `[]const T` 切片借用 ABI 后再决定是否引入自动列式布局。
- **验收**：先输出评估结论再决定是否实施。

### AR-14 极简用户泛型（用户 2026-12-21 已授权：先量化试点，达标才铺开）

- **极简边界（全部满足，继续拒绝 `M4-b` 通用 `comptime`/反射）**：
    - 只允许函数和类型别名带类型参数（`function first<T>(xs: T[]): T?`）；
    - 调用不写 `<T>`，由实参自动推导；
    - 不引入约束语法（无 `Eq`/`Ord`/trait），函数体只允许与类型结构无关的纯多态操作（存取、搬运、容器包装、传给同类泛型函数）；
    - 编译期单态化，零运行时多态。
- **收益门槛**：先全仓盘点真正与结构无关、仅类型不同的克隆辅助函数（不含需比较/相等约束或返回类型推导的场景）；只有试点模块实测可净删 `≥ 30%` 同类重复代码，且冷构建耗时、峰值 RSS、产物体积均不退化，才进入铺开阶段，否则维持 `M4-轻`（优先泛化已有 `<Provider>` 单态化引擎）。
- **验收**：用户文档里泛型一节不超过半页；试点数据达标后再铺开。

---

## C. 编译器特判清除与通用分析能力

### AR-15 清除按名字、路径、源码文本触发的特判

- 已登记为 `DX-24(1)..(6)`。`DX-24(1)` 落地声明侧 `internal` 可见性后，同步删除 `packages/lint/src/policy/rx_check.zx:115-126` 与 `policy/model.zx:3-6` 中重复的 `trusted_utf8` 规则。

### AR-16 `bounds/` 有界增量区间与归纳变量增强

- **问题**：`packages/genz/src/analysis/bounds/`（26 文件 / 3,383 行）现有线性单遍检查点栈引擎在 `check.zx:196-305` 仍线性扫描 `facts[]`，且缺少统一无符号区间/位掩码传递与简单循环归纳变量推导。
- **修法**：保持紧凑线性架构与编译速度预算，做增量增强：
    1. 为 `facts` 建立按符号索引，替代线性扫描；
    2. 补齐预算受控的无符号区间 `[lo, hi]` 传递（含位掩码 `&`）与简单循环归纳变量范围推导（硬限迭代轮次与边数预算）；
    3. 现有规则全部保留为回归测试。
- **验收**：现有越界消除测试全绿，`std:json`/`std:compress` 热循环残留越界检查数只减不增，冷构建耗时与峰值 RSS 不回退。

### AR-17 StateBlock 字段更新压平与 TypeMerge 索引

- 已登记为 `DX-22(1)(2)(3)`。

### AR-18 收敛 `genz` 手写类型图遍历

- **问题**：`packages/genz/src/analysis` 有 54 处 `.kinds.map(` 手写类型图遍历。
- **修法**：统一复用 `packages/genz/src/analysis/types/reachability/children.zx`。
- **验收**：手写遍历降至 5 处以内（保留处写明理由）。

### AR-19 `legacy` / `compat` / `fallback` / `temporary` 路径清点

- **问题**：代码库中残留多处历史兜底路径（如 `compiler/src/zx/modules/project/execution/delivery/frame.zig:33,81-120` 的 `legacy` 输入路径）。
- **修法**：逐项核实调用方，无调用方直接删除，仍在用的注明删除条件并挂钩对应待办项。
- **验收**：无孤立死 `legacy` 路径残留。

---

## D. `genz` 边界、目录命名与代码去重

### AR-20 领域静态代码生成器拆出 `genz` 为独立宿主适配包（后置于 `SH-2`）

- **问题**：`gateway/`（146f）与 `host/{cli(32f),node(228f),wasm(63f),json_codec(78f)}` 共 547 个文件属于编译期静态宿主代码生成，放在 `genz` 核心内放大耦合。
- **修法**：待 `SH-2` 收口且 `genz` 对外稳定公开 AST/printer/host-tree 构造接口后，将上述目录迁出 `genz` 为独立的宿主代码生成/适配包（调用 `genz` 公开 AST 接口，不放 `genz` 核心也不塞入 `std`）。先拿 `host/json_codec` 试点。
- **验收**：`genz` 核心仅保留通用 IR → Zig AST 能力，拆出的宿主代码生成包各自独立可测。

### AR-21 `genz/src/analysis/store/` 重命名为 `app_state/`（后置于 `SH-2`）

- **问题**：`packages/genz/src/analysis/store/`（422f / 57,985L）是现役生产 `<State>` 的三纪元快照、事务提交、引用生命周期与增量回收代码生成器（见 `store/state/build.rx`），但仍沿用旧 `store/` 目录名与 `StatementKind.StoreSet` / `ExpressionKind.StoreGet` 枚举名，易与负责值布局分析的 `packages/genz/src/analysis/state/` 混淆。
- **修法**：保持与 `analysis/state/` 完全独立，保留全部现役子目录（`epoch/`、`regions/`、`transaction/`、`claim/`、`adapter/`、`request/`、`lifecycle/`、`storage/`），在 `SH-2` 稳定窗口后仅将其重命名为 `app_state/` 并清理旧枚举名；待 `RootCell` 迁完后逐项核实并清理零引用的旧单对象 `StoreCell` 残余。
- **验收**：消除旧 Store 命名混淆，全部 `<State>` / `<Transaction>` / 多根 / 疏散测试全绿。

### AR-22 `*_runtime` 在 `genz` 内部用结构化 AST 组合器瘦身

- **问题**：`mem_runtime`、`map_runtime`、`arena_runtime`、`vector_runtime`、`page_region_runtime`、`parallel_map_runtime` 逐节点构造底层 Zig AST，样板偏长。
- **修法**：衔接 `DX-13(3)`/`DX-15(4)`，在 `genz` 内部抽取高层结构化 AST 组合辅助函数压低样板（严守零 `RawCode`、零模板，保留在 `genz` 内不迁入 `packages/std`）。
- **验收**：目标 `*_runtime` 目录代码行数明显下降，生成 Zig 语义与性能完全等价。

### AR-23 `genz` 目录三层分治（后置于 `SH-2` + `AR-1` + `AR-21`）

- **修法**：将 `genz/src/analysis` 分为 `analysis/`（只读事实）、`lower/`（IR → Zig AST）、`emit/`（AST 组装发布）三层，并用 `zxc lint` 约束单向导入。
- **验收**：零跨层反向导入。

### AR-24 克隆文件去重与 `zxc lint` 跨文件重复检测

- **问题**：`compiler/src` + `genz/src` 实测 22 组精确克隆文件，重点包括 4 份字节级相同的 `packages/genz/src/analysis/host/node/{enqueue,runner,napi/codec,napi/value}/guard.zx`、`add_const.zx` ×3 及 `DX-23(2)` 剩余重复。
- **修法**：合并上述真实重复文件；在 `zxc lint`（单一事实源）增加规范化函数体跨文件重复检测（`> 20` 行告警）。
- **验收**：`zxc lint` 跨文件重复清零。

### AR-25 扩展 `micro_wrapper` 检测并合并纯转发文件

- **问题**：`packages/lint/src/policy/micro_wrapper.zx:46-68` 目前仅识别裸 `return f(in)`。
- **修法**：扩展覆盖单字段转发、单层组合转发与仅改字段名转发（豁免显式公开导出与边界适配），合并存量纯转发文件。
- **验收**：未豁免纯转发为 0。

### AR-26 检测并清理单 `<Call>` 假编排 RX

- **问题**：全仓 2,128 个 `.rx` 中，不含分支/循环且仅套一层 `<Call>` 的共 69 个。
- **修法**：`zxc lint` 新增检查，豁免 `<Module fn="..." />` 简写、`pkg.yaml` `entry` 应用入口与规范允许的单原子模块；清理其余真实假编排文件。
- **验收**：未豁免假编排为 0。

### AR-27 拆分 `tasks/parallel/execute/run.rx`（2,065 行）重复分支

- **问题**：`packages/genz/src/analysis/tasks/parallel/execute/run.rx` 实测 2,065 行、23 个 `<Call>`、28 处 `resume.state.pending` 重复分支。
- **修法**：按 [RX 开发约定](../rules/RX开发约定.md#编排复杂度与复用) 先理顺底层 ZX 职责，再拆分子编排或 `<Switch>` 阶段分发。
- **验收**：拆分后单文件 `≤ 400` 行，消除重复分支块。

---

## E. 风格自动修复、文档同步与流程

### AR-28 纯语法唯一等价的风格规则接入 `zxc format` 自动改写

- **问题**：`packages/lint/src/syntax/style/shortcut/` 共 47 条 `use .` 风格提示（`const.zx` 22、`std_call.zx` 19、`ordinal_slice.zx` 6），其中不少是纯语法唯一等价改写。
- **修法**：将纯 AST 语法唯一等价的规则（如 `== 0` → `.is_zero`、`== null` → `.is_null`、`math.abs(x)` → `x.abs`）接入 `zxc format` 自动改写，不再要求人工反复修改；依赖类型/越界语义的规则（如 `ordinal_slice`、元组 `[0]` → `.value`）仍保留在 `zxc lint`。
- **验收**：纯语法风格违规经 `zxc format` 后自动清零。

### AR-29 修复 9 处文档滞后并扩展既有 `DX-5` 文档检查

- **问题**：已核实的 9 处文档滞后——`0b`/`0o` 字面量、`\xNN`/`\0` 转义、`.to_f32`/`.try_u64`/`.try_i32`/`.try_i64`、0 参数私有纯函数、默认导出具名自递归、`loop` 内 `throw`、字段提取所有权过时描述、`rules/代码规范.md:30`“禁用递归”、以及 `docs/zx_migration_friction_diagnosis.md:35,110` 过时 `<Store>` 提示描述。
- **修法**：一次性修正上述 9 处；直接扩展既有 `DX-5` 自动化文档编译测试，覆盖 `packages/skills/` 与核心设计文档全部 `zx`/`rx` 正反代码示例。
- **验收**：9 处滞后清零，文档示例自动化检查全绿。

### AR-30 移除“满 3,000 行才提交”（已完成）

- **已完成**：`AGENTS.md`、巡检规范、`HANDOFF.md`、`docs/自举执行计划/README.md`、`docs/todos_self_hosted.md` 与 `skills/codex-executor/scripts/audit_wave.py` 已改为以完整模块/子系统为提交单位、`--min-rxzx-add` 默认 `0`，同时保持 `--diagnosis-gate` 防混杂迁移拦截生效并补齐对应回归测试。

### AR-31 并发分工与编译器缺口修复流程纪律

- **修法**：（1）在 `docs/自举执行计划/plans/plan-NNN.md` 拆并发 `--owns` 轨道前，先列出“共享辅助函数清单”并指定唯一归属轨道，其他轨道只引用不新建副本；（2）迁移遇到编译器缺口时先停下该模块、提炼最小复现、在独立轨道用通用机制修好编译器后再恢复模块迁移，不把编译器大改与业务模块迁移混在同一提交。
