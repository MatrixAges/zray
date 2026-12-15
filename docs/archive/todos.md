# 已完成任务归档（`archive/todos.md`）

> **来源清单**：归档自 [todos_self_hosted.md](../todos_self_hosted.md) 的全部已完成（`[x]`）任务条目；已全量完结的 Carbon 全仓诊断清单整档归档于 [todos_diagnosis.md](todos_diagnosis.md)。
> **说明**：本文件仅保存已完成的任务条目，待推进任务请以 [todos_self_hosted.md](../todos_self_hosted.md) 为准。

---

## P0 优先专项：严格无标注生命周期模型（默认借用 + 显式 `copy` + 中间态编译报错 + `<Store>` 共享）

- [x] **严格无标注生命周期与防崩机制落地（分 Step A → Step B 先小切片试点实测再扩面，保持零 `'a` 标注、零运行时 GC 原则，与独立删 Zig 自举波次分离推进）**
    - [x] **机制 1（Step A 消除伪共享前置）：函数执行期只读临时借用不弱化 + `last-use` 字段自动剥离与移动（OWNS: `packages/genz/src/analysis/{uniqueness,state/ownership,access,expressions}`, `packages/compiler/src/rx/`）**
        - [x] 对纯只读且不将引用逃逸到返回值的入参或结构体字段，在函数执行期按 `*const` 临时借用且不发射 `zx_weaken`，返回后调用方保持 `.cap > 0` 独占权（避免大结构体跨调用污染无关兄弟字段）
        - [x] 在 `last-use`（源绑定后续不再使用）场景下对解构、对象展开与 RX `.omit([...])` 自动执行字段级 Move / Detach，消除手工“单 ZX 剥离”胶水与 RX `.omit()` 别名导致的内存暴涨
    - [x] **机制 2（Step B 终局严格禁中间态）：显式复制语法 `copy(expr)` + 隐式 COW 共享中间态编译期硬报错（OWNS: `packages/compiler/src/{zx/frontend,zx/analysis,rx}`, `packages/genz/src/analysis/`）**
        - [x] 引入显式复制语法 `copy(expr)`（标量继续自动按值传递，聚合值需要独立副本时必须显式写 `copy(...)`；跨调用内存级共享统一走 `<Store>`）
        - [x] 先清零全仓伪共享并将极少数真实快照点显式标出为 `copy(...)`，随后**将任何隐式 COW 共享中间态升级为编译器硬报错**并彻底退役 `zx_weaken` 与隐式 COW 路径（已完成全仓 6 清单 `total=0`、默认编译硬报错、`zx_weaken` 全面退役归零及固定点 `stage0` 晋升，并已补齐 `qualify.zx` `out_held` 跨调用借用返回跟踪与 `loop_copy` 跨调用/同字面量多字段别名 `{ a: x, b: x }` 静态拦截）
    - [x] **机制 3：循环迭代级未逃逸临时 `scratch` Arena 自动 `rewind` 回收（OWNS: `packages/genz/src/analysis/{iteration,statements,expressions}`, `packages/core/src/memory/arena.zig`）**
        - [x] 结合逃逸分析识别未逃逸出单次 `loop` / `<Loop>` 迭代的临时数组、字符串拼接与中间集合（含循环内显式 `copy` 产生的临时值，以及 `ListOperation` `Push`/`Concat`/`Sort`/`Reverse`/`Splice` 与 `TransformKind.Filter`/SIMD 等集合操作，统一路由至循环局部 `scratch` Arena 并在每轮迭代末尾调用 `rewindRetainingCapacity` 复用内存，同时以 `.cap = 0` 守卫隔离持久分配器与 `ZxArena`）
    - [x] **机制 4：精准编译期冲突错误诊断（OWNS: `packages/genz/src/analysis/loop_copy`, `packages/compiler/src/`, `packages/cli/src/cli/lint`）**
        - [x] 当消费/修改触发中间态冲突被编译器拒收时，直接给出精准诊断（指出阻止独占转移的后续存活引用位置，并提示改写消除引用、显式 `copy(...)` 或改用 `<Store>`），已通过 `compiler.loop_copy.analyzeOwnershipConflicts` / `formatConflict` 与 `zxc check --check-ownership` 覆盖直线/分支/可变被调/ZX `loop` 与 RX `<Loop>`（编译器默认硬报错拦截随机制 2 清零快照与退役 `zx_weaken` 一并切换）

## P0 后续性能专项：uniqueness `Settle` 单函数体瞬时 RSS 尖峰（[诊断](../uniqueness_settle_rss_spike_diagnosis.md)）

- [x] **消除 `genz` uniqueness `Settle` 对“多臂分支 × 多列表循环状态下标写入”的超线性瞬时工作集（`main.json` 峰值 RSS `~300 → ≤ 250 MB`；独立性能/回退修复波，严禁夹带功能轨道；已完成）**
    - [x] 埋点试点：`ZXC_PROFILE=1` 下输出 `Prebuild` / `Settle` / `Demand` 每个函数体 `scratch` 峰值 Top-N（函数名 + 字节），确认 `lint/layout/scan.zx` 为 Top-1（`126,432 KB`）并定位膨胀源自 `sites/trace.zx` DFS 路径组合爆炸与 `sites/reduce/` 重复分配
    - [x] `packages/test` 最小复现夹具（多列表状态 `loop` + 多臂分支写不同列表）与 `Peak` 分配器单函数体 `scratch` 峰值有界断言（`12,513,178 B < 16 MB`）
    - [x] 修复分析器（拓扑堆减枝 + 区间合并 + 完整分叉折叠 + 跨 root 缓冲区复用与零分配快路径，零改动 `scan.zx`），`smoke_stage1.py` `main.json` 3 轮峰值 `249 / 249 / 250 MB`（`10.04–10.08s`）、6 清单 `[ownership-audit] total=0`、4 清单生成物逐字节一致，补测 `calc` 端到端冷构建（`1.43s / 309.7 MiB`）
    - [x] 修复顺序 `if` 改写触发的 `ownership-conflict` `loop_capture`（`iteration_value` `Conditional` 剥离）误报并补正反例（`ownership-contracts` `142/142` 全绿）

---

## 语言能力补齐专项：ZX / RX 表达力优化与零成本内建快捷属性（[方案](../zx_ergonomics_and_builtin_properties_plan.md)）

- [x] **ZX / RX 表达力优化、零成本内建快捷属性、灵活换行与快捷属性 lint 全仓落地（前置：P0 Step B 收口；功能实现波，与 Ownership / ABI / 性能波分离；与 [整数拓宽方案](../zx_integer_widening_plan.md) 重叠条目已按其 §7 修订，`.toU32`/`.toU64`/`.toI64` 与 `IntWiden*` 归并至整数拓宽）**
    - [x] Wave A：E1 二元组 `.value`/`.part`、E2 `T[]`/`string`/`Tuple` 序号属性 `.first`~`.sixth`/`.last`/`.last(n)`（单次求值保护）、E3 `pick`/`omit` 连续参数兼容期（ZX + RX 同时支持新旧写法）、E4 零新 IR 核心快捷属性（`T?` `.isNull`/`.isNotNull` 流敏感收窄含 RX `<If>`、数值谓词、`u8` ASCII、`bool.not`、集合 `.isEmpty`/`.tail`/`.init` 等、`Tuple.length`、类型级常量与 `Enum.count`）+ `test-ergonomics` 套件（自举源码零使用）
    - [x] Wave A：E5 函数参数/对象/数组灵活换行（单项不换行、`≤3` 项且不超 90 列不换行、`≥4` 项纵向多行；`tag_input.zx` 多行标记迁移；格式化幂等测试；本波不做全仓 `zxc fmt --write`）
    - [x] Wave B：统一内建一元原语（扩展 `UnaryOperator`）补齐整数/浮点/布尔/字符串/枚举/联合/错误集零成本属性（`.tryU32`/位指令/浮点数学/`.bytes`/`.trimmed`/`.isBlank`/`.ordinal`/`.name`/`.tagName` 等）+ 运行时、代码生成与反例测试（自举源码零使用）
    - [x] Wave B 收口：Tier 2 三阶段逐比特不动点并晋升新 `stage0`（与整数拓宽、联合分派 C1–C3、私有函数 A-1 / `walk` B-1 合并为同一次 Tier 2）
    - [x] Wave C：基于新 `stage0` 全仓 `.pick([...])`/`.omit([...])` 切换为连续参数并移除旧数组兼容路径；E6 语法级 + 语义级快捷属性 lint 规则（零误报，暂不默认开启）；同步更新 `packages/skills/rx/编码约定.md`、`rules/RX开发约定.md`、`rules/代码规范.md`
    - [x] Wave D1：底层包（`core` → `lint` → `genz`）改用快捷属性、清理多余 `std:*` 导入、`zxc fmt --write` 统一 E5 换行（`integers.widen*` 随整数拓宽 `redundant-widen` 同步清理）
    - [x] Wave D2：上层包（`compiler` → `cli` → `pkgs` → `test`）改造完成，快捷属性 lint 升为 `zxc lint` 默认硬门禁并全仓零告警

---

## 语言能力补齐与工具链专项（已完成项）

- [x] **ZX 整数无损隐式拓宽落地并退役 `std:integer` 拓宽函数（前置：P0 Step B 收口；功能实现波，与 Ownership / ABI / 性能波分离；排期与 `zx_ergonomics_and_builtin_properties_plan.md` 衔接见方案 §7，启动前先修订该方案重叠条目）**
    - [x] Phase 1 试点：共享判定 `core/type_table/widens.zx` + `UnaryOperator.Widen` + `coerce` 单向拓宽 + genz 结构化 `@as` 生成 + 语义缓存/指纹版本升级 + `packages/test` `integer-widening` 正反例套件（自举源码零使用）
    - [x] Phase 2：二元算术/比较对称上确界统一（未定型字面量行为不变）+ 有损方向可操作诊断
    - [x] Tier 2 三阶段逐比特不动点并晋升新 `stage0`（优先与 ergonomics 方案引导器晋升合并为同一次 Tier 2）
    - [x] 类型驱动 `redundant-widen` 语义 lint 上线（warning），非自举包冗余调用清零
    - [x] 自举包（`core` → `lint` → `genz` → `compiler` → `cli`）冗余调用分包清零，物理删除 `std:integer` 的 `widen`/`widenShort`/`widenByte`/`widenSigned`，lint 升默认硬门禁，更新 `packages/skills/rx/编码约定.md`
- [x] **ZX 文件内私有纯函数 + 内建结构化遍历原语 `walk`（[方案](../zx_private_helpers_and_walk_plan.md)；前置：P0 Step B 收口；功能实现波，A/B 分波且与 Ownership / ABI / 性能波分离；保留零递归宪法，“一文件一函数”修订为“一文件一公开函数”）**
    - [x] 私有函数语言能力：解析/分析/文件内无环检测/genz 非 `pub fn` 生成/实现指纹与公开签名指纹隔离 + `packages/test` `private-functions` 正反例套件（自举源码零使用）
    - [x] `walk` 语言能力：分析器合成等价 Iteration IR（扁平值栈 + 帧 `base` 偏移零拷贝切片，零新 `ExpressionKind`）+ `packages/test` `walk` 正反例与手写栈等价性套件（自举源码零使用）
    - [x] Tier 2 三阶段逐比特不动点并晋升新 `stage0`（优先与 ergonomics / 整数拓宽合并为同一次 Tier 2）
    - [x] 私有函数单目录试点吸收（仅模块图入度 = 1 单一消费者 helper，物理删除被吸收文件，指标无回退）
    - [x] `walk` 单状态机目录试点端到端迁移（删除 `Action`/`Phase`/帧类型与对应文件，`ZXC_CHECK_OWNERSHIP` 不增，指标无回退）
    - [x] 主要手写帧栈状态机目录逐个迁移完成，同步修订 `zx_design_doc.md`、`deepthink_optimization.md` 宪法措辞、`rules/代码规范.md`、`rules/RX开发约定.md` 与 `packages/skills/rx/编码约定.md`
- [x] **RX 联合分派 + 字符/字节串字面量 + 集合查找原语（[方案](../zx_union_switch_literals_find_plan.md)；前置：P0 Step B 收口；三项各为独立功能实现波，不新增 RX 标签/属性）**
    - [x] RX `Switch on` 标签联合：沿用 `Case value={联合.变体}` + 穷尽检查 + `<主体>.<变体名>` 流敏感收窄访问载荷 + RX 值白名单放行 `联合.变体(值)` 构造（降级复用 `UnionMatch`/`UnionValue`，零新 IR）+ `rx/union-switch` 正反例
    - [x] 字符字面量 `'a'`（`u8`）+ 字节串字面量 `b"..."` + 包含式区间模式 + `switch case` 常量模式 + string → `u8[]` 零拷贝视图 + 测试（语义 lint 随新 `stage0` 晋升波收口）
    - [x] `find`/`findIndex`/`indexOf`/`includes`（包括 `string` 字节查找；在分析器中降级为带提前终止条件的 `Scope` + `Iteration` 循环，零分配、零新增 `core` 枚举）+ `test-collections-find-append` 测试
    - [x] `xs.append(v)` → `[T[], u32]`（仿 `Push` 路径，溢出抛 `TableFull`，严禁宿主重映射为 OOM）+ 测试
    - [x] 新 `stage0` 晋升（并入合并 Tier 2）
    - [x] facade 胶水端到端迁移清零（`unwrap_*`/`wrap_*`/`request_op`/`Op` 物理删除）
    - [x] 字节魔数、`bytes.fromText("字面量")`、分散 ASCII 常量与纯线性查找 `loop` 存量清零，“`integers.narrow(xs.length)` + 追加”配对改写为 `append`，lint 升默认硬门禁
    - [x] 推广已有能力：点路径展开替换 ≥2 层嵌套展开、string `==` 替换 `bytes.equals(fromText…)`、`scalar_*` 常量替换类型 ID 魔数；同步修订 `rx_design_doc.md`、`zx_design_doc.md`、`zx_match设计.md`、`rules/RX开发约定.md` 与 `packages/skills/rx/编码约定.md`
- [x] **低垂果实清理（[方案](../zx_low_hanging_cleanup_plan.md)；不需要新 `stage0`，可在任意两波之间插入；与 P0 / ABI / 性能波分离）**
    - [x] 内容完全相同的重复文件清零（25 组 / 26 个，刻意保留项标注）
    - [x] 无意义转换清理（`integers.narrow(0)` 等字面量转换、窄宽来回转换）
    - [x] 用已有的 `.with(i, v)` 替换 `splice(i, 1, [v])[0]` 单元素替换
    - [x] `std:bytes` 新增 `readU16` 与原生端序读取，改写 6 个列/行读取热点，去掉运行时 `os.endianness() == "LE"` 字符串比较
    - [x] 内建 `Map`/`Set` 替换手写线性探测哈希表：`hardware/construction/dag` 与 `pkgs/workspace/edges` 试点无回退
    - [x] 其余模块私有探测表替换完成（保留 `core` 共享驻留池；热路径保留项写明理由）
    - [x] 冗余布尔写法 lint 上线并清零（只针对非可选 `bool`）
    - [x] 模块说明符注册表改为“前缀约定 + 例外表”：`source_packages.zig` 与 `cli`/`pkgs` 的 `source.json` 删除恒等映射，生成物零差异（如需生成器前缀回退解析，删除条目要等新 `stage0`）
    - [x] 宿主 57 处 `IntegerOverflow → OutOfMemory` 改为独立错误，`check_repo_rules.py` 禁止新增
    - [x] 基于编译器模块图的存量未引用文件/导出符号报告上线，清零后 `unref` 扩展为全量硬门禁
- [x] **包根别名 `@/` 替代深层相对导入（[方案](../zx_package_root_imports_plan.md)；排在私有函数吸收、`walk` 迁移、重复文件合并之前；与 P0 / ABI / 性能波分离）**
    - [x] 确认或补齐多包自举构建中 `@/` = 当前包源码根的语义（已完成 ZX/RX `@/` 与多根前缀解析，并随合并三阶段固定点晋升新 `stage0`）
    - [x] `genz` → `compiler` → `cli` → `lint` 中 ≥3 层相对导入机械改写为 `@/`，生成物逐字节不变（Wave 281 + Wave 300 全量清零包内 `>=3` 层相对导入；跨包导入保留）
    - [x] `rules/代码规范.md`、`zxc lint` 规则与 `packages/skills/rx/编码约定.md` 同步
- [x] **ZX 生成器 `Seq<T>` / `yield`（[方案](../zx_generators_plan.md)；G1 前置：P0 生命周期模型收口 + C3 `find`/`indexOf` 落地；G2 前置：`walk` B-1 + G2 评估通过；G1 排在 State 与 Hooks 方案 S0 之前；每阶段独立功能波；新 `stage0` 晋升前自举源码严禁使用；暂缓项 `G2` 仍留存于 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] G0：基于编译器语义信息输出候选报告（只为一次遍历而构建的局部数组、增量产出型手写游标/状态机），warning 不阻断，不需要新 `stage0`
    - [x] G1：融合式生成器——普通 `function` 返回 `Seq<T>`（含 `export type Output = Seq<T>` + `: Output`） / `yield` / `yield ...expr`（明确拒绝 `function*` 与 `yield*`）、内建二等类型 `Seq<T>`、中间操作 `map`/`filter`/`take`/`takeWhile`/`enumerate` 与终止操作 `reduce`/`every`/`some`/`find`/`findIndex`/`collect()`；推式融合内联为现有 Iteration IR（零新 `ExpressionKind`、零分配），提前终止复用 C3 带 `break` 循环；`packages/test/tests/generators/**` 等价性、零分配、提前终止与反例套件（自举源码零使用）
    - [x] G1 晋升与迁移：并入合并 Tier 2 晋升新 `stage0`；将 G1 组 5 条语义 lint 规则（`prefer-generator-single-pass` / `prefer-generator-producer` / `prefer-yield-spread` / `generator-unnecessary-collect` / `generator-trivial-passthrough`）以 `warning[generator]` 接入常规 `zxc lint`；按报告单目录试点后逐目录扩面，语义 lint + 结构化改写（严禁正则），指标无回退；同步 `rules/代码规范.md` 与 `packages/skills/rx/编码约定.md`
    - [x] G2 评估：依据 G0 与 G1 迁移后的剩余候选数据，把实施 / 暂缓 / 放弃结论写回方案 §4（2026-12-12 结论：**暂缓** G2 `Cursor<T>`，详见方案 §4.1）
- [x] **State 与 Hooks 重设计：Store → State（已完成阶段 `S0`–`S3` / `T-clean` / `H-clean` / `H-barrel` / `S2-rev`；[方案](../zx_state_hooks_plan.md)；`S4`–`S6` 仍留存于 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] S0：`*.state.zx` + `createState` / `createSelector` / `createAction` 解析（与 State hooks 一样从 `std:state` 导入）；`useState` / `setState` / `useSelector` / `useDispatch` 降级到现有 Store 后端；RX `<State from as>` 取代 `<Store>`、`$state` 读取、`<Dispatch>`；`packages/test` 正反例 + `watch/driver` 端到端试点，RSS/墙钟无回退
    - [x] S1：单一根指针 `RootCell` 取代逐 Object 的 `StoreCell.published`，一个事务可原子写多个 slice（解除 `maximum_store_changes = 1`）、`<Transaction>`（私有根草稿 + 提交时日志重放）；updater 去函数化为写集结构 + `apply`，在提交锁内对最新状态求值并直接分配在 State 区域；绝对值写入自动改写为 updater，改写不了时按 slice 版本号检测冲突；FBIP 只原地写未发布节点；`createAdapter`（基于内建 `Map`）；核实初值整体落在 `.rodata`
    - [x] S2：effect 推断与能力线程化（evidence passing，以 `core/src/external_table` 的 `io`/`process` 列为种子）；能力 hooks 一律通过 `import … from` 导入（`std:fs` 的 `useFs`、`std:http` 的 `useHttp` / `useRequest`、`std:process` 的 `useProcess` / `useEnv` / `useSignal`、`std:child_process` 的 `useChildProcess`、`std:time` 的 `useClock` / `useDeadline`、新增模块 `std:random` 的 `useRandom`（`randomBytes`/`randomUuidV4` 从 `std:crypto` 迁入）、新增模块 `std:log` 的 `useLogger`、`std:crypto/blake3` 的 `useBlake3`）；`.d.zx` 的 `export declare hook` / `export declare capability`；能力句柄可作为调用实参对象字段向下传递；RX `<Provider>` + `useContext`；自定义 `use*` hook 内联；Hooks 规则编译期硬错误；effect 行完全由编译器自动推导（取消 `.zx`/`.d.zx` 源码级 `uses { ... }` 语法，分离编译库经 `.zxcir` 传递）；先单链路试点（方案 §15.3 S2）
    - [x] S2-多Root：取消全局单一状态树限制，支持通过多个 `configureState` 与 RX `<Provider state={...} />` 随意创建和挂载多个独立 `RootCell`（各自拥有独立 `commit_mutex`、`regions` 与纪元回收池，`<Parallel>` 写不同 Root 零锁竞争，跨 Root `<Transaction>` 按规范 Root ID 序加锁原子提交；保留未指定 Root 的默认隐式 Root 兼容）
    - [x] S2 收口：分两波完成一次性替换——第一波编译器支持 hook/capability 并晋升 `stage0`（std 仅在该引导窗口内双导出），第二波结构化迁移全仓 45 个有副作用 std 函数的调用（导入方约 `fs` 87 / `process` 47 / `child_process` 19 / `http` 8 个文件）并删除裸函数导出后再晋升；对用户不保留过渡期（无状态能力 `use*` hooks 形态由下方 `S2-rev` 演进为 Effect Module 直调）
    - [x] S3：`ref` 声明（owned/borrowed、dispose、sync）+ `useRef` / `createRef` + 宿主注入 borrowed ref；退役 `opaque` / `mutable_opaque` 关键字（genz `AstSink` / `Lowering` 仍按 `SH0-A` 迁为纯 ZX，不得转成 `ref`）
    - [x] T-clean（全仓 ZX/RX 源码字符串模板清零专项，2026-12-14 置顶于 `S2-rev` 与 `S4–S6` 之前，彻底消除编译器内所有拼源码重解析写法并上硬门禁）：
        - [x] `T-clean-1`：扩展 `zx/analysis/expression_program/` 支持导入函数、原生模块与能力局部绑定，将 `createRef`（`init`/`dispose`）与 local `useRef<T>(initial)` 全部改为直接表达式/块分析与结构化 `zx.ir.Program` 构造，物理删除 `synth_ref_init.zx`、`synth_ref_model.zx`、`RxSynthRefModule`、`std:synthetic`、`use__zx_ref_cap` 与 `__lref_n/v/t`
        - [x] `T-clean-2`：将 `createAdapter`（`initialState`/`extra_type`、9 个 CRUD reducer、5 个 selector）、`<Provider context>` 调用参数包装（`build_wrapped_arg.zx`）与入口 `context` 默认值包装（`build_entry_wrapper.zx`）全部改为结构化 AST/IR 构造，物理删除 `synthesize_reducer.zx`、`synthesize_selector.zx`、`build_wrapped_arg.zx`、`escape_string.zx`、`build_entry_wrapper.zx` 与 `__zx_adapter_entity`
        - [x] `T-clean-3`：消除 `rx/analysis/state_hooks/` 全套 ZX 源码文本改写器（`emit*.zx` / `apply_source*.zx` / `rewrite_*.zx` / `probeTxnType`），改为 `zx/analysis` 原生 AST→IR 语义降级，并在 `scripts/check_repo_rules.py` 启用全仓零源码模板硬门禁
    - [x] `H-clean`（代码卫生与 `b"..."` 退役专项，排在 `S3` / `T-clean` 之后、`S2-rev` 之前，[方案](../zx_code_hygiene_retire_b_comments_lines_plan.md)）：
        - [x] `H-C`：在 `zxc lint` 实现可配置的禁止注释规则（`--no-comments` / 项目 lint 配置，覆盖 `.zx`/`.d.zx`/`.rx` 全部 `//`、`/* */`、`<!-- -->`），补齐单测；清零核心包全部 `.zx`/`.d.zx` 存量注释并以清晰命名/结构做到“代码即注释”；在 `scripts/check_repo_rules.py` 启用本仓零注释硬门禁
        - [x] `H-B`：补齐 `string -> u8[]` 零拷贝隐式视图边界并更新 `lint` 规则（移除强制 `b"..."`），全仓结构化清零 2,220 处 `b"..."`；随后从编译器（lexer/parser/analyzer/RX）与 `lint` 彻底移除 `ByteString` 语法、同步文档/测试并随新 `stage0` 晋升收口
        - [x] `H-L`：保持 `.zx` 360 行默认硬上限，按职责拆分清零全仓超 360 行 `.zx` 文件（基线 30 个，禁止机械切片与删空行压缩）；禁止常规验收传 `--max-lines` 绕过，并在 `scripts/check_repo_rules.py` 启用 `.zx ≤ 360` 行硬门禁
    - [x] `H-barrel`（Barrel 导入导出规范与全仓整改，紧接 `H-clean` 之后、`S2-rev` 之前执行，[方案](../zx_barrel_lint_and_remediation_plan.md)）：
        - [x] `H-barrel-1`：在 `zxc lint` 落地 6 条 `warning[barrel]` 规则（非当前非祖先同目录 `≥ 2` 项分散导入触发 `prefer-barrel-import`、绕过已有 `index.zx` 报 `no-barrel-bypass`、禁 `/index` 与 `./index`/`index.*` 自引、禁 `index.zx` 重导出非 `./` 外部路径且至少 `≥ 2` 个来源；豁免 `./` 同目录、祖先上溯 `../` 与子目录 barrel），补齐 Zig 单测与 CLI E2E 测试，并在 `genz/src/analysis/{host/json_codec/decode/util,map_runtime/declarations/ast,store/epoch/ast}` 3 个目录试点实测耗时、峰值 RSS 与 `≤ 13.00 MB` 二进制红线
        - [x] `H-barrel-opt`（前置阻塞消除，早于 `H-barrel-2` 剩余目录扩面）：在 `genz` 与编译器后端修复跨清单 barrel 未调用重导出泄漏——在 `uniqueness/topology/active.zx` 与 `TypeDefinitions.build`（`abi_00`）前按入口可达性裁剪未被引用的 barrel 导出成员，防止死结构体膨胀 `Segment __TEXT`（`13.00 MB` 红线）与不可达路径触发多余 `reserve`，完成后 Tier 2 晋升新 `stage0`
        - [x] `H-barrel-2`：扩面清零 `core` / `lint` / `pkgs` / `cli` 与 `genz` 其余目录的 `prefer-barrel-import`、`no-barrel-bypass` 及 ZX `/index`/`./index`（并在完成 `ast/statements/builder` 与 `ast/context` 后分别复测冷构建耗时、峰值 RSS 与增量重建）
        - [x] `H-barrel-3`：清零 `compiler`（240 个目录）导入侧分散导入与绕过问题，并拆解/消除全仓 20 个存在成员反向可达消费者风险目录的循环依赖边
        - [x] `H-barrel-4`：整改现存 42 个重导出外部模块的历史 RX 别名跳板 `index.zx`、清理 20 个 `< 2` 来源 `index.zx` 空壳，并清零 76 处 RX `/index` 与 187 处 RX `index.*` 自引
        - [x] `H-barrel-5`：确认全仓 7 核心包 0 条 `warning[barrel]` 后升级为阻断式 `error[barrel]`，在 `scripts/check_repo_rules.py` 启用静态硬门禁并同步 `rules/代码规范.md` 与用户文档
    - [x] S2-rev（2026-12-13 修订，紧接 S3 / T-clean / H-clean / H-barrel 收口后、早于 S4/S5/S6 执行）：无状态环境能力（`std:fs`/`std:http`/`std:process`/`std:child_process`/`std:time`/`std:random`/`std:log`/`std:crypto/blake3`）由 `useFs` 等无参 hooks 改为 Effect Module 直调（直接 `import fs from "std:fs"` 或具名导入调用 `export declare capability` 操作，复用现有 effect 行推导、`.zxcir` 传播与 RX `<Provider capability=… with=…>` 静态单态化替换，消除辅助函数 `{ fs: Fs }` 透传与 `use*` 染色）；分引导窗口两阶段完成（先编译器支持直调+测试并晋升 `stage0`，再全仓迁移 `cli`/`compiler`/`genz`/`test` 并从 `packages/std` 删除 `useFs`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useClock`/`useRandom`/`useLogger`/`useBlake3` 后再晋升 `stage0`）；保留 `std:random`、`std:log` 与请求上下文 hooks（`useRequest`/`useSignal`/`useDeadline`）及 State/ref/context/lifecycle hooks
- [x] **ZX 管道表达式 lint 推广与基于管道的存量改写（[方案](../zx_pipeline_lint_plan.md)；不需要新 `stage0`，可在任意两波之间插入；与 P0 / ABI / 性能波分离）**
    - [x] 取消管道 30 列限制，每步宽度按常规 90 列换行（`rules/代码规范.md` + `packages/lint/src/condition/check.zx` 删除 `wide_pipeline`；“至少 3 步”“每步单行”保留）
    - [x] P0：`packages/test` 管道回归套件（运行时 / 求值顺序 / 错误传播 / 元组 Input / `_` 作用域反例 / `zxc fmt` 幂等 / 现有三条 lint / 所有权与零复制 / 管道版与具名 `const` 版生成 Zig 等价）
    - [x] P1：`packages/lint/src/semantic/pipeline/` 实现 `prefer-pipeline-nested-call`、`prefer-pipeline-const-chain`、`pipeline-redundant-stage`（warning，全仓零误报）
    - [x] P2：cli 摘要计算 2 处剩余 R1 命中（其余 4 处已随 `.bytes` 收敛为 2 步）+ `expansion/replace.zx` R2 改写，生成物等价、全仓 `ZXC_REPORT_PIPELINE_HINTS` 零告警
    - [x] P3-1：`core` + `lint` 基于管道改写（全仓语义普查已达 0 命中，无需额外改写）
    - [x] P3-2：`genz` 基于管道改写（全仓语义普查已达 0 命中，无需额外改写）
    - [x] P3-3：`compiler` 基于管道改写（随 P2 完成 `expansion/replace.zx`，全仓语义普查已达 0 命中）
    - [x] P3-4：`cli` + `pkgs` 基于管道改写（随 P2 完成 `modules_fingerprint.zx` 与 `stamp/finish.zx`，全仓语义普查已达 0 命中）
    - [x] P3-5：`test` 自有源码基于管道改写（核查 `packages/test/src` 无非夹具自有 `.zx` 文件）
    - [x] P3-6：同步修订 `rules/代码规范.md` pipeline 条款（推荐场景与反规则）与 `packages/skills/rx/编码约定.md` 示例（换成 ≥ 3 步合规示例）
- [x] **Lint、未引用分析与格式化单一事实源收敛：`zxc` 本体全面承接并移除对应外部代劳脚本（[方案](../zx_lint_single_source_of_truth_plan.md)；无需新 `stage0`，独立清理收敛波，建议紧接当前 `S4a` 之后、`S4b` 之前插入执行，严禁与功能/ABI/性能波混编；后续所有 zray/ZX/RX 语言、lint、未引用分析、格式化与越界能力检查一律在 `zxc` 自身实现，严禁在 Python/Node 脚本中复刻；合理留在外部脚本的进程/构建编排、非 zray 治理、CI/性能脚本与编译器内部离线生成脚本如 `generate_keywords.py` 无需 `zxc` 支持）**
    - [x] `H-lint-ssot-1`：`zxc lint` 规则补齐与全模式统一——抽离 `cli/lint/source.zig` barrel 检查为共享入口接入 `lint/semantic.zig`（覆盖 `--semantic` / `--workspace`）；补齐 `parser/native/header/start.zx` 的 `in.refs.isEmpty` `.d.zx` 声明顺序与 360 行/`--no-comments` 一致性；在 `zxc lint` 原生新增 `.zx`/`.rx` 文件名 `snake_case` + 合法后缀（含 `.state.zx`）、基于 AST 的 `micro-wrapper` 纯转发检测，以及非特权 `from "zig:"` / `memory.*` / `packages/std` 原子越界逃生口子规则（2 处存量 `memory.loadAtomicCell` 临时白名单随 `SH-0` 撤除）并补全测试
    - [x] `H-lint-ssot-2`：跨工作区与多清单未引用检测进 `zxc` 并移除外部脚本——放开 `lint_options.zx` 支持 `zxc lint --workspace --report-unreferenced`，并在 `zxc`/`zxc-bootstrap` 提供原生多清单并集未引用报告（含路径归一化、`--json`、`--fail-on-findings`，复用 `unreferenced.zig` 诊断格式）；物理 `git rm scripts/report_unreferenced.py`，删除 `skills/codex-executor/scripts/audit_wave.py` 的 `check_unreferenced_new_rxzx` 文本猜测与 `check_micro_wrappers`，改由原生命令驱动并补 E2E 回归
    - [x] `H-lint-ssot-3`：格式化统一更名为 `zxc format`（移除 `zxc fmt`）并剥离 `scripts/format.mjs` 对 `.zx`/`.rx` 的代劳——将 `packages/cli/src/arguments/const.zx` 的 `command_format` 改为 `"format"` 并同步更新诊断/帮助文案、全部格式化与语义 lint 测试（新增拒绝旧 `zxc fmt` 断言）、`generate_keywords.py` 调用及全仓用户/内部文档；从 `scripts/format.mjs` 移除 `.zx`/`.rx` 分支（修复静默跳过 `.zx` 与过时路径），仅留 `.zig`/`.zon` 的 `gpu-code-spacer`；更新 `package.json` `lint-staged` 与 `format*` 脚本对 `*.{zx,rx}` 直接调用 `zxc format --write`/`--check` 并验证 `pre-commit` 钩子
    - [x] `H-lint-ssot-4`：清空 `scripts/check_repo_rules.py` 与 `audit_wave.py` 全部平行 Python zray 规则并收敛为薄委托——在 `check_repo_rules.py` 新增 `check_zxc_lint`（默认调用 `packages/cli/zig-out/bin/zxc lint ... --no-comments`，支持 `--zxc-bin`/`--skip-zxc-lint` 且缺二进制显式阻断），物理删除 6 组平行规则（~530L）、将 `check_file_naming` 收窄为仅检 `.zig`、删除两脚本中重复的 `BAD_MEM_RE`/`BAD_ZIG_IMP_RE`/`STD_OPAQUE_RE` 正则；迁移 `scripts/test_repo_rules.py` 至 `zxc` 本体实证与薄委托测试，同步清理 `rules/代码规范.md` 与 `skills/` 过时表述

---

## SH-Phase 1–5 已完成轨道与子项

- [x] **`SH-1` / `SH1-A`：`packages/pkgs`（已完成子项；其余子项见 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] 物理删除冗余业务 `.zig`（已删除 `packages/pkgs/src/workspace.zig` 并精简 `root.zig` 与 `build/source.json` 入口）
- [x] **`SH-1` / `SH1-C`：`packages/dsl`（已完成子项；其余子项见 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] 核实并清理已退役旧解析器遗留的无调用 `dsl/src/grammar.zig`（203L），并以纯 ZX `zx/frontend/format_xml/` 与 `xml_adapter` 替换 `zx/frontend/format_xml.zig` 中的 Zig `XmlFormatter` 与唯一 `dsl.parseXmlWith` 回退，整文件删除 `dsl/src/xml/{parser,attribute_location,expression}.zig`（保留 `XmlResult` 类型定义及被 `rx` 使用的 Zig `comptime` DSL 结构构建器至 `SH4-A`）
- [x] **`SH-2.2` / `SH2-E`：`genz/src/zx/` 核心层清零（已完成子项；其余子项见 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] 迁出 `genz/src/zx/loop_copy.zig`（604L）至纯 `analysis/loop_copy/` RX/ZX 并仅留薄边界适配
    - [x] 迁出 `genz/src/zx/string_append.zig`（1,099L）分析、AST 发射与缓冲区封装至纯 `analysis/string_append/`（复用 `analysis/growth/` 公共声明）并整文件删除 `string_append.zig`
    - [x] 迁出 `genz/src/zx/map_runtime.zig`（2,044L）运行时 `ZxMap`/`ZxSet` AST 声明与操作发射至 `genz/src/analysis/` 并整文件删除 `map_runtime.zig`
- [x] **`SH-3.1` / `SH3-C`：`verification` 业务 `.zig` 清零（已完成子项；其余子项见 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] 将 `verification/execution/{terms,extended,iteration,skolem,unions,optional,call/modular}.zig`（7 个 `.zig` / 455L）与 `verification/root.zig`（703L）的 `ContractExecution`/`Expression` 往返协程循环、证据/查询组装迁入 `verification/` RX/ZX（`WalkSymbolicBlock` / `WalkSymbolicExpression` / `CallSymbolicProgram` / `VerifySymbolicProgram`），物理删除 7 个执行层 `.zig` 文件并仅留极薄求解器子进程调用与入口边界（`verification/root.zig` 收口至 161L）
    - [x] **`SH-4.2`：`compiler/src/rx/analysis/inference/` RX 类型推理核心自举（并行组：2–3 轨并行，前置：`SH-4.1` `[x]`）**
        - 执行条件：`inference/` 含 `types.zig`（1,094L）、`object_closure/replay.zig`、`sequences.zig` 等重型模块；按 `types/unification`、`object_closure/forest`、`solve/construction` 正交拆轨推进。
        - [x] **轨道 `SH4-D`：`inference/types.zig`（1,094L）与 `sequences.zig` 自举清零（OWNS: `packages/compiler/src/rx/analysis/inference/{types*,sequences*,unification}`）**
            - [x] 将路径折半并查集状态（平铺 `UfNode[]`）、表达式/复合构造/作用域/字段/序列/类型图推演全部迁入纯 RX/ZX，整文件物理删除 `inference/{types,expression,nodes,scope,objects,sequences}.zig`（`inference/` 目录下 `.zig` 已 100% 清零）
        - [x] **轨道 `SH4-E`：`inference/object_closure/` 与 `forest/`/`index/`/`solve/` 残留 `.zig` 清零（OWNS: `packages/compiler/src/rx/analysis/inference/{object_closure,forest,index,solve,construction,selection,non_null}`）**
            - [x] 将 `object_closure/replay.zig`（347L）与 `inference/bindings.zig`（75L）等过渡驱动吸收进 `RxExecuteInference` + 统一 `GraphState` 闭包推进闭环并整文件 `git rm`（同步清理 `sequences.zig`/`types.zig`/`constraints.zig`/`signatures.zig`/`scope.zig` 并退役 `RxResolveIndex`/`RxKnownLookup`/`RxObjectView`）
- [x] **`SH-4.3` / `SH4-F`：`rx/analysis/project/constraints.zig`（已完成子项；其余子项见 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] 将 Ports 初始化、模块流/表达式约束收集、Per-Variable Watchlist 求解循环、类型表发布与状态机收敛端到端迁入 `RxExecuteInference` 纯 RX `<Loop>` + ZX，整文件物理删除 `project/constraints/step_scratch.zig` 并大幅瘦身 `constraints.zig`（`-531L` 至 `525L`）/ `flow.zig`（`-164L`）/ `contracts.zig`（`-68L`）/ `signatures.zig`（`-38L`）
- [x] **`SH-5.1` / `SH5-B`：`core/src/error_effects*.zig`（已完成子项；其余子项见 [todos_self_hosted.md](../todos_self_hosted.md)）**
    - [x] 优先淘汰 `core/src/error_effects*.zig`（532L / 3f，经 `core_facade` `.zx` 桶直接导出已自举 `core/error_effects/analyze.zx`，在 `core/src/root.zig` 暴露惰性 `pub fn errorEffects` 供集成测试调用且不破坏 `standalone` 编译）；并迁移 `rx/analysis/inference/objects.zig` 至索引化 `SyntaxObjectSelection` 物理删除 `compiler/src/zx/frontend/object_selection.zig`（120L），清除 `rx/analysis/expression.zig` 死 AST `ValuePolicy.validateValue`
