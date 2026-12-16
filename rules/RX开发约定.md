# RX 开发约定

本文用于修改 zray 本身。应用开发指导位于 `packages/skills/`，不要把这里的内部实现要求复制到使用者文档中。

## 修改前阅读

- [RX 模块文档](../packages/compiler/src/rx/README.md)：当前语法、公开接口和边界。
- [标签与属性](../packages/compiler/src/rx/schema)和[文件根标签](../packages/compiler/src/rx/schema/file/root.zx)。
- [模块注册](../packages/compiler/src/rx/modules.zig)与[依赖图](../packages/compiler/src/rx/dependency_graph)：路径身份和无环约束。

旧设计文档可能保留历史语法，以用户最新要求及当前实现为准。legacy 中的 MVP 不代表正式版本已经实现的全部能力。

## 文件职责

- 标签与属性规则按职责放在 `packages/compiler/src/rx/schema/`，由 `schema.zig` 对接，重构时保留现有公共契约。
- 按任务授权新增的测试全部在对应子包 `tests/`，与 `src/` 同级；生产实现不写内嵌 test。
- 遵循职责建立目录层级，不把全部实现堆在一个目录，也不为短 helper 机械拆文件。

## 不可放宽的约束

RX 负责编排，可以调用其他 RX 和 ZX。ZX 依赖中禁止出现 RX，导入、类型导入、再导出及包别名遵守同一方向。组合多个效果和阶段时，把调用顺序放在 RX 中；算法本身的循环和只读查询保留在 ZX。

### 编排复杂度与复用

- 顺着 RX 标签应能读出阶段顺序、数据来源和效果边界。审查分支或循环时，看它是否改变后续调用、停止时机、执行顺序或效果。单个阶段内部的筛选、遍历、字段转换和状态推进归该阶段的 ZX 函数。
- 如果复用已有 RX 要求增加模式开关、叠加分支或反复组装中间状态，就重审 ZX 函数的职责和输入输出。由 ZX 提供调用方真正共享的计算和规则，返回决定下一步所需的结果。各自的 RX 直接调用共享函数。整段流程、顺序和效果都相同，才复用整段 RX。
- 同一阶段的复杂逻辑应收进职责明确的 ZX 函数。在多个 RX 文件之间移动标签只会增加阅读跳转。比如，RX 用 `Loop` 和 `on` 表达何时再次调用目标模块，ZX 计算下一轮的输入和决定是否继续所需的结果。

### 驱动 ZX 导出的双向游标

1. 用 `<Call fn="./workflow" in={$in} />` 创建游标，调用 `./workflow.start` 一次。由 ZX 函数匹配返回的 `CursorStep<Y, R>`，将 `Yielded(cmd)` 解为待处理命令，将 `Done(r)` 解为停止条件和终值。
2. `<Loop>` 只包一个调用，传入新游标和解出的步骤。被调用模块用 `<Switch>` 分派命令，ZX 处理函数按需在 `<State>` 授权下访问状态或调用外部能力。
3. 用 `<Call fn="./workflow.next" in={[$in.cursor, $ctx.reply]} />` 回传答复，解出新步骤并返回同型循环状态。遇到 `Done` 直接结束。循环只通过状态推进，模块依赖保持无环，游标不得存入 State 或交给并行分支。

### 标签与依赖

Call 目标只接受 fn/module，service 仅用于 Route；Call 参数属性为 in；Call 不接受 out；Task.out 为可选花括号表达式，在子步骤结束后聚合结果，不能与同一任务的 Return 并用。Call 不接受 name，普通调用取调用目标最后路径段并去掉源码后缀；点号 fn 取末段函数名，结果为 $ctx.<name>；Task 使用 $ctx.task.<name>，包括带 out 的顺序 Task。Call 目标文件名不得为保留名 task；两类结果可同名，同一作用域同类结果不得重名，void 调用保留执行但不产生值绑定。Module 的显式输入输出契约由 Type 声明后的 Args.in/out 类型表达式定义；Type.from 默认省略前导 ./ 和 .zx，本地路径与 Call.fn 一样相对当前模块解析，../ 保留；as 必填且当前模块唯一。Input/Output 标签及 Module.in/out 名称标注已移除。纯单函数转发使用 Module.fn，继承目标接口且与子节点互斥；实际编排保留完整 Module。

RX 属性值仅负责数据引用、组装、内建零成本快捷属性读取、标签联合变体构造（`Union.Variant(value)` / 单位变体）和简单运算；禁止普通函数/方法调用、lambda 和状态更新块，包括嵌套对象、分支或模板中的普通调用。pick/omit 仅作为静态字段组装：接受连续字符串字面量参数（允许 0 个参数，不再接受数组包装），解码后拒绝未知与重复字段，receiver 递归执行同一值边界；不得据方法名放开导入函数调用。loop、集合处理及其他计算在 ZX 中实现，由 Call.fn 或 Call.module 编排。普通属性编译、项目类型推导和 Store 初值必须共用这一边界。

模块身份必须来自规范化文件路径。Import 与所有嵌套节点中的 Call.module 都构成依赖边；自引用、间接环、条件分支环及未使用 Import 的环都必须拒绝。

不要加入关闭环检测的选项，不漏扫分支，不通过动态目标、路径变体或生产代码中的特例让测试通过。共享子模块、重复调用和合法菱形依赖不应被误判为环。

命名调用使用 `<Call fn="operations.normalize" in={$in} />`。先解析完整文件名及对应目录入口，找不到时按最后一个点拆分，解析模块并查找其公开函数。命中完整文件后，该文件的编译错误或缺少默认函数直接报错。`Call fn` 只能解析模块的默认导出或显式 `export` 的公开函数，禁止并会在编译期拒绝指向 ZX 文件内私有纯函数。同一写法始终用 `$ctx.normalize` 绑定结果。名字、类型、Store 授权、依赖图和 CLI 使用相同的静态选择。

顺序步骤可省略对同层紧邻 Call、Loop 或 Task.out 输出的直接 `in` 引用。分支分别计算自己的默认输入，直属并行 Call 独立传参。显式字段访问、其他值和跨步骤引用保留 `in`。

## 内部校验接口

RX 保留带位置的 XML AST 校验入口，并通过 `parseXml` 与 `parseModules` 支持真实文本。文本入口持有源码副本，集合结果统一管理解析与校验结果生命周期。

- `rx.validate` 根据文件名检查单文件语法。
- `rx.validateModules` 检查完整普通模块集合，包括路径规范化、重复注册、引用存在性与循环依赖。
- Gateway、State 特殊文件：CLI 的 Gateway 入口按 Route.service 装载普通模块并校验模块图，模块 `<State from=... />` 按 `*.state.zx`（`createState`）与 `<Listener>`（`createListener`）解析状态切片、选择器、动作及效应边界；`useState`/`setState`/`useSelector`/`useDispatch` 与 direct Effect Module 的读写集合由编译器推断并经 `<Provider>` 单态化，支持三纪元无锁快照读、按 slice 独立增量疏散压缩与 `<Parallel>` / `<Transaction>` 静态冲突与原子提交；定义检查本身不创建持久化状态。

接口接入示意：

```zig
const sources = [_]rx.ModuleSource{
    .{ .path = "checkout.rx", .node = checkout_ast },
    .{ .path = "orders.rx", .node = orders_ast },
};

var result = try rx.validateModules(allocator, &sources);

defer result.deinit();
```

AST 必须对应实际输入文件，不能用手写的替代结构宣称完成端到端解析验证。诊断中的 source_index 对应输入文件，issue.location 与 attribute 指向错误位置。结果拥有 arena，借用字符串仍需遵守输入生命周期。

单文件通过不能代替完整项目检查。只有集合入口返回 data，才表示传入集合通过了该入口覆盖的检查；执行使用 `rx_analysis.project.infer` 返回的 Program 或 `zxc build`；集合结构校验本身不是执行门禁。

## 构建与回归

在仓库根目录或 `packages/compiler` 内运行：

```sh
zig build
zig build test
```

这些命令执行库回归，不会自动发现和验证业务项目新增的 .rx 文件。

修改相关行为时，关注路径归一化、目标缺失、自环、多层环、嵌套分支、合法共享依赖、错误位置和分配失败。已有依赖图测试在 `packages/compiler/tests/rx/dependency_graph_test.zig`，通过枚举三节点有向图的 512 种情况，将生产 DFS 与独立拓扑算法对照。有限穷举不是一般规模的机器证明，也不能证明业务结果正确。

无关的文档改动无需重复运行全套业务回归。报告实际检查过的范围，不把计划执行的检查写成已通过。

## 能力边界

`pkg.yaml` 的 `entry` 用于应用、可执行程序和服务，只接受包内的 `.rx` 文件（含 `.gateway.rx`）。源码库用 `exports` 声明公开模块，与 `entry` 互斥。编排模块直接指向 `.rx`，纯计算、类型或常量模块直接指向 `.zx`，禁止添加空的 `.rx` 包装文件。

`zxc check-rx` 支持显式普通模块文件集合，以及 `--entry` 的普通模块/Gateway 可达依赖装载与 `.state.zx`/`.listener.zx` 检查。Gateway 先沿所有嵌套 Route.service 找到普通模块；普通模块沿 Import、所有嵌套 Call.module 和 `<State from=...>` 装载。入口装载检查物理身份和项目根边界，普通模块子集最终仍调用完整集合校验；Gateway 仅进入 Gateway Schema 校验。它不扫描不可达文件。`zxc build` 已支持普通模块 Call.fn/Call.module/Return、Loop、Task、If、Switch、Dispatch、Transaction、Provider 与 Emit 的项目推导与应用构建；`<State>` 与 State hooks（`useState`/`setState`/`useSelector`/`useDispatch`/`useRef`/`useEffect`/`useEmit`）及 direct Effect Modules 由编译器静态推断读写集合与 effect 行；状态始终位于应用内存（无 `--state-dir` 或磁盘保存），由三纪元无锁快照与 per-slice 增量回收管理生命周期。Parallel 按编译期 State effect 行放行只读与不相交 slice 并发写并拦截冲突写；`<Transaction>` 与 `<Emit>` 支持原子提交、回滚与监听器 DAG 调度；HTTP Gateway 已接通静态路由、共享 State 并发请求与 `useRequest`/`useSignal`/`useDeadline`/路由超时。

维护公开指导时，用使用者能理解的版本和环境能力描述这些限制，不要求使用者阅读内部 AST、修改编译器或运行 zray 仓库测试。

State 内存生命周期边界以 [State 与 Hooks 重设计方案](../docs/zx_state_hooks_plan.md) 为准（历史 Store 文档已归档至 [Store 设计](../docs/archive/Store设计.md)）：不自动落盘或重启恢复，不把应用级共享状态改成每次调用的局部副本，不保存已释放请求内存的引用。

普通模块图按 ModuleSource.packages 中当前源码所属包的声明区分包引用与本地 RX；CLI 装载、编译库收集和项目推导必须使用同一 module_reference 分类。不能按文件存在与否切换解析方式，也不能跳过未声明的本地目标或环检查。Route.service 保留普通 RX 路径语义，不继承 Call.module 的包分类。

If.on 必须是花括号布尔表达式；直属步骤为真分支，Else 可选、最多一次且位于末尾，不能独立出现。不增加 Then。布尔二分优先 If，多值及标签联合匹配使用 Switch（`<Switch on={subject}>` + `<Case value={Union.Variant}>` 进行穷尽分支校验，并在匹配分支内支持 `<subject>.<Variant>` 流敏感载荷收窄；`Union.Variant(value)` 进入 RX 值白名单）；两者共用静态 selection、作用域、收窄及所有权处理。

Loop.on 使用花括号布尔表达式，在每轮调用前以当前状态作为 $in 求值。Loop 包裹一个静态 Call，要求相同的非 void 输入输出类型，沿用 Call 的结果名称和同层默认输入。Loop 复用 Iteration IR。依赖图继续扫描内层 Call。禁止在 Call 上声明 while。

静态字段选择在 RX 图推导中等待来源字段集合确定；选择结果不能被消费者补字段，也不能提前 resolve 来源来冻结输入。完整来源可由 Args、函数接口或对象构造确定；最终仍开放时给出类型诊断。键不进入运行时 IR，纯数据引用直接投影，其他 receiver 绑定一次；空选择也须保留原求值与错误，非 void 值保持合法 Scope 绑定。
