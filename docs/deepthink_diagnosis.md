从当前代码库（Wave 141 收口态）的实际源码来看，zray 在静态零运行时目标、所有权唯一性推导（Perceus / MVS 路线）以及三阶段字节级自编译一致性上展现了很强的工程执行力；但将一门面向“AI 编写无环业务流水线”的受限语言（RX + ZX）强行用于实现重度图遍历与可变状态密集的编译器自身，叠加高强度自动化波次门禁（PoW）的指标挤压，已经在代码库中催生出一系列深层架构扭曲与性能隐患。

一、架构与语言设计层面的核心症结

1. `<Store>` 事务机制被异化为“伪系统调用与操作码解释器”

按设计初衷，`<Store>` 是应用生命周期内跨请求保留的显式共享内存，遵循“函数内暂存写入、成功退出前一次性原子 commit”的事务契约。但在自举推进中，为了满足“清零业务 .d.zx 回调与 mutable_opaque 句柄”的门禁，代码库演化出了更隐蔽的反模式——把 `<Store>` 的 commit 钩子劫持为同步双向 RPC 与宿主操作码解释器。

<svg viewBox="0 0 680 288" xmlns="http://www.w3.org/2000/svg">
  <style>
    :root {
      --lumi-ink: light-dark(#000000, #e0e0e0);
      --lumi-muted: light-dark(#5f6368, #9aa0a6);
      --lumi-dim: light-dark(#f2f0f0, #242528);
      --lumi-container: light-dark(#e8e6e6, #2d2f33);
      --lumi-outline: light-dark(#727676, #9a9b9c);
      --lumi-accent-bg: light-dark(#dcf1ff, #192967);
      --lumi-primary: light-dark(#3186ff, #9dd2ff);
      --lumi-sans: 'Google Sans Flex', var(--font-family, 'Google Sans', sans-serif);
      --lumi-mono: 'Google Sans Code', ui-monospace, monospace;
    }
    text { font-weight: 400; stroke: none; }
    .t-l1 { font-family: var(--lumi-sans); font-size: 15px; fill: var(--lumi-ink); }
    .t-l2 { font-family: var(--lumi-mono); font-size: 13px; font-style: italic; fill: var(--lumi-ink); }
    .t-l4 { font-family: var(--lumi-sans); font-size: 13px; fill: var(--lumi-muted); }
    .node-step { fill: var(--lumi-dim); stroke: none; }
    .node-focal { fill: var(--lumi-accent-bg); stroke: var(--lumi-primary); stroke-width: 1.25; }
    .node-store { fill: var(--lumi-container); stroke: var(--lumi-outline); stroke-width: 1; }
    .edge-seg { fill: none; stroke: var(--lumi-ink); stroke-width: 1.3; stroke-linecap: round; stroke-dasharray: 0 4; }
    .edge-arrow { fill: none; stroke: var(--lumi-ink); stroke-width: 1.3; stroke-linecap: round; stroke-dasharray: 0 4; marker-end: url(#lumi-caret); }
  </style>
  <defs>
    <marker id="lumi-caret" viewBox="0 0 10 10" refX="7.5" refY="5" markerUnits="userSpaceOnUse" markerWidth="10" markerHeight="10" orient="auto">
      <path d="M 3 1.2 L 7.5 5 L 3 8.8" fill="none" stroke="var(--lumi-ink)" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/>
    </marker>
  </defs>

  <rect class="node-step" x="24" y="24" width="172" height="80" rx="40"/>
  <text class="t-l1" x="110" y="55" text-anchor="middle" dominant-baseline="central">Zig 宿主入口</text>
  <text class="t-l2" x="110" y="77" text-anchor="middle" dominant-baseline="central">borrow 列 + 新建 Arena</text>

  <line class="edge-arrow" x1="204" y1="64" x2="246" y2="64"/>

  <rect class="node-step" x="254" y="24" width="172" height="80" rx="40"/>
  <text class="t-l1" x="340" y="55" text-anchor="middle" dominant-baseline="central">生成的 RX / ZX</text>
  <text class="t-l2" x="340" y="77" text-anchor="middle" dominant-baseline="central">setter = $store.op</text>

  <line class="edge-arrow" x1="434" y1="64" x2="476" y2="64"/>

  <rect class="node-store" x="484" y="24" width="172" height="80" rx="40"/>
  <text class="t-l1" x="570" y="55" text-anchor="middle" dominant-baseline="central">zx_pending 暂存</text>
  <text class="t-l2" x="570" y="77" text-anchor="middle" dominant-baseline="central">step: .Fetch / .Publish</text>

  <line class="edge-arrow" x1="570" y1="112" x2="570" y2="180"/>

  <rect class="node-focal" x="484" y="188" width="172" height="80" rx="40"/>
  <text class="t-l1" x="570" y="219" text-anchor="middle" dominant-baseline="central">Zig commit() 钩子</text>
  <text class="t-l2" x="570" y="241" text-anchor="middle" dominant-baseline="central">switch (effect.step)</text>

  <line class="edge-arrow" x1="476" y1="228" x2="434" y2="228"/>

  <rect class="node-store" x="254" y="188" width="172" height="80" rx="40"/>
  <text class="t-l1" x="340" y="219" text-anchor="middle" dominant-baseline="central">原地覆写 store_0</text>
  <text class="t-l4" x="340" y="241" text-anchor="middle" dominant-baseline="central">塞入 reply 供下步读取</text>

  <line class="edge-seg" x1="340" y1="180" x2="340" y2="164"/>
  <rect data-role="edge-pill" x="302" y="136" width="76" height="20" rx="10" fill="var(--lumi-dim)"/>
  <text class="t-l2" x="340" y="146" text-anchor="middle" dominant-baseline="central">乒乓往返</text>
  <line class="edge-arrow" x1="340" y1="128" x2="340" y2="112"/>
</svg>

目前仅 packages/compiler/src 就有至少 50 处、packages/genz/src 有 26 处自定义 pub fn commit(...) 宿主实现，全仓 .store.rx 膨胀到 131 个（其中非 CLI 编译器内部占 102 个，配套 165 个 void setter 函数）：

⚬ 操作码分派循环：例如 packages/compiler/src/rx/analysis/program/statements.zig 的 TraversalHost.apply 在 commit 中对 .Reserve、.Publish、.SelectWriter、.EvaluateValue、.DefineTask 做 switch 分派，真正修改 Builder 后把返回值写回 reply；同样模式出现在 packages/compiler/build/generate_parser.zig（GenerationStore.commit 拦截 .Read / .Compile / .Restore）和 packages/compiler/src/backends/zig/modules.zig（Sources.Workflow.commit 分派 .Fetch / .Generate / .Commit）。
⚬ 重入式降级回调：packages/genz/src/zx/invocation/execute.zig 的 ArgumentHost.commit 在提交阶段反过来调用 Zig 的 lowerOperand，把降级产物写回 store_0 槽位。这实质上是用“写全局变量 + 同步提交拦截”重新发明了被明令禁止的 .d.zx 宿主回调，破坏了 `<Store>` 的纯状态语义，也让控制流断裂在 XML 与 Zig 宿主之间。

2. 目标语言模型与编译器问题域的严重“阻抗失配”

zray 的核心约束（禁止直接与间接递归、纯不可变 const 绑定、数组操作强制返回 [新数组, 业务值] 二元组、XML 静态流水线编排）非常适合线性业务规则（如订单计价、网关路由），但与编译器核心算法存在天然冲突：

⚬ 树与图的互递归被迫拆成状态机或暗箱回调：语法分析、双向类型推导（Unification）、SMT 符号执行和 AST 降级天然是深层互递归。由于 IR 契约强制函数按拓扑序排列且禁绝递归，代码要么手搓显式栈数组跑 loop(initial, rule)，要么像 packages/genz/src/zx/expressions/evaluate.zig（Native.lowerExpression / lowerTerm）那样，把 *Lower 强转为 _anyopaque 塞进生成代码，再经 lowering_host 回调回 Zig，形成绕过语言检查的隐式互递归。
⚬ 自举未能真正检验应用层开发体验：编译器大量依赖仅供自举内部使用的 memory/columns、ast_rows 与宿主 commit 桥接，应用开发者在 std:_ 下无法（也不应）使用这套编程范式，导致“通过自举打磨语言易用性”的正反馈大打折扣。

3. 微文件碎片化与 entries.zig 全局平铺强耦合

⚬ 6,000+ 微模块碎片：受 .zx 240 行硬上限与“禁止 RX 薄包单大函数”的双重约束，compiler 和 genz 膨胀出了 1,245 个 .rx 与 6,282 个 .zx 文件，目录层级普遍深达 6–7 层，甚至残留 packages/compiler/src/zx/analysis/semantic/produce.rx 这类仅一行 <Module fn="types/nominal/produce" /> 的纯转发文件。阅读一条完整的数据流需要在十余个 prepare / plan / publish / model 小文件间来回跳转。
⚬ 手工维护的巨型构建清单：packages/compiler/build/entries.zig 平铺硬编码了 main、execution、collections、growth、host 等 8 组共 530 余个生成入口（编译期展开需设 @setEvalBranchQuota(10_000)），而 packages/compiler/build/parser.zig 手工罗列了 40 多条 addSubtree(...) 源码追踪路径与 .d.zx 文本拼接规则。任何跨子目录引用一旦漏加追踪子树，就会导致增量构建漏编或跨清单 ABI 类型不兼容。

4. 双轨制（Seed vs Generated）漂移与脆弱的反射/指针擦除胶水

⚬ 2.1 万行 Seed 双轨滞留：compiler（101 文件 / 8,288 行）与 genz（164 文件 / 12,644 行）仍保留庞大的 _seed_.zig 及 if (comptime !generated) 分支。两套代码语义已频繁出现裂痕（例如 Wave 141 中 stage0="" 构建 CLI 时即因 seed 缺少新生成的 State 类型而失败）。
⚬ 编译期鸭子类型探测与 UB 边缘的裸指针重解释：由于各清单分别生成独立的 types.zig（多套互不相通的 zxc_abi），Zig 胶水层大量依赖 comptime @hasField(Record, "regular")（如 genz/src/zx/functions/requests.zig）或按字段名反射搜索 Store 槽位（generate_parser.zig 的 Layout.slot）。同时全仓仍有 4,000+ 处 @ptrCast / anyopaque，packages/core/src/memory/rows.zig 普遍使用 *align(1) const T 强转字节流读取结构体字段，column_transfer.zig 的 erase() 直接将任意 *std.ArrayList(T) 强转为 *std.ArrayList(u8) 操作底层长度——这高度耦合 Zig 标准库私有内存布局，极易在编译优化或 Zig 升级时引发未定义行为。

5. 自动化门禁的“古德哈特定律”（Goodhart's Law）

skills/codex-executor/scripts/audit_wave.py 要求单波（45–60 分钟）必须满足 PROD_ZIG_NET <= -1,000、EFF_RX_ZX >= +1,500、DELETED_PROD_ZIG >= 2 且单保留 Zig 文件净增不超过 +50 行。这种刚性量化考核带来了明显的逆向激励：

⚬ 像 analyzer.zig（3,186 行）、parser.zig（1,368 行）、uniqueness/function.zig（979 行）这类高耦合核心大文件因单波难以整文件清空、且搭桥极易撞上单文件 +50 行红线（Wave 141 中 artifact.zig 与 source_signature.zig 均精准卡在 +50 行上限）而被反复延后；
⚬ 为满足 +1,500 有效 RX/ZX 净增并避开 .d.zx 统计，执行智能体倾向于生成冗长的列结构重排与 Store 操作码胶水（即便脚本加入了 OP_SWITCH_RE 告警，Wave 141 仍新增了 3 处操作码 switch）。

二、潜在的编译期与运行期性能隐患

性能瓶颈点 典型源码位置 触发机制与复杂度根源 实测表征与潜在退化风险
逐表达式封送与微 Arena 拆建 genz/src/zx/expressions/evaluate.zig 每降级单个 ExprId 都重新 borrow 全套 Program 列视图，并初始化/销毁 ArenaAllocator + 512B 栈缓冲 大函数降级时产生 O(N_{\text{expr}}) 次描述符拷贝；超出 512B 即退化为高频堆分配
多线程热循环调生成包装器 compiler/src/backends/zig/modules.zig Sources.runWorker 原子抢任务循环内逐行重置分配器并调用 worker.zx 做简单下标换算 将原本 3 条机器指令的偏移计算放大为跨 ABI 列边界检查与函数调用开销
76 列极端 SoA 破坏局部性 core/interfaces/memory/function_descriptors.d.zx Expressions 拆为 76 个平行切片、Control 拆为 27 个切片，经 rows.zig 乘法偏移读取 图随机跳转访问单个节点需跨 5–8 个离散内存页，引发严重 L1/L2 缓存未命中与 TLB 抖动
生成源码三次拷贝与峰值内存 compiler/src/backends/zig/modules.zig 缓存路径下经历 scratch 生成 → smp_allocator.dupe → Frame.copy std.mem.concat 三重复制 Wave 137 冷生成 main 峰值 RSS 已达 1.65 GiB，多核并发时内存带宽压力显著
唯一性求解全表清零重算 genz/src/zx/uniqueness/function.zig close() 每轮循环不动点迭代均 @memset(self.levels, .unknown) 清空整表，且每次调用点分配小切片 嵌套循环与深层复合类型下退化为 O(\text{轮数} \times \text{总槽数})，伴随碎片分配

除上表外，还有三项影响全局扩展性的系统级性能风险值得重点警惕：

1. 输出 20,864 个碎 Zig 文件导致的后端编译墙：Wave 137 三阶段实测中，8 份清单共生成 20,864 个 .zig 文件（仅 main 就达 10,357 个）。普通应用构建同样将闭包内所有 .rx/.zx 全局联结并单态化输出为海量 Zig 模块再调用 zig build-obj（LLVM）。更致命的是所有生成模块共享同一个巨型 types.zig（zxc_abi）——只要任意公共类型变动，types.zig 指纹改变就会击穿全部分区缓存，触发上万个 Zig 文件的全量重编译（甚至在 Wave 141 默认 Debug 测试中触发了 Zig 编译器自身的 3 次 SIGSEGV）。
2. 复合值全指针化与 Arena 生命周期绑架：根据 IR契约.md 与 genz 实现，ZX 中所有对象和元组在生成的 Zig 代码里一律表示为 *const Arena 指针（缺少小值对象按寄存器/栈直接传值的拆箱优化），且要求调用方传入的 Arena 必须存活至宿主保留的所有 `<Store>` 引用失效为止。在 Gateway 长期运行服务或 --watch / --serve 常驻模式下（目前因驻留守护进程泄漏风险已被迫全局设 ZXC_RESIDENT_GENERATOR=0），一旦 `<Store>` 混入借用视图或忘记深拷贝晋升，就会导致请求级 Arena 无法释放或悬挂指针。
3. 持久化不可变语义的隐式拷贝退化：虽然 genz 实现了唯一性分析以支持列表原地 push/sort/list_update，但编译器大量状态经由 `<Store>` 跨步传递或在多分支间合流；一旦唯一性级别在跨函数边界或并发分支处保守回落为非独占（.none），所有集合增删都会静默退化为整表分配与深拷贝，违背“Zero copy”预期。

三、根源归因与高收益演进建议

1. 终结“Store 伪系统调用”，正视编译器自举所需的语言原语：与其允许 100+ 个内部 .store.rx 充当宿主 RPC 邮箱，不如在语言/IR 层正式支持受界模块内互递归（或尾递归 / 代数效应接口）与局部独占可变作用域（Local Mutable Value Semantics，仅在函数内部可变、对外仍保持纯值签名）。有了局部可变结构与受控递归，analyzer、parser 与 uniqueness 可以直接写成干净的纯 ZX 算法，一次性砍掉数十个 commit 操作码跳板。
2. 将 IR 存储从“76 列极端扁平 SoA”收敛为“按节点类别分桶的紧凑标记联合（Tagged Hybrid SoA）”：保留定长 NodeHeader（8–16 字节：kind + type_id + 主载荷双字 lhs/rhs）连续紧凑排列，仅将变长序列（参数列表、对象字段）放入统一的 extra_data: []u32 索引池（参考 Zig ZIR / Rust HIR 设计）。这能把 76 个离散动态数组压缩到 3–4 个连续缓冲区，彻底消除 column_transfer.zig 的 70 列封送循环与 TLB 抖动，内存占用预计可直降 40% 以上。
3. 把边界粒度从“逐表达式/逐任务行跨 ABI”上提至“整模块/整批次粗粒度调用”：立即清理 Sources.runWorker 热循环里的 worker.zx 调用与 evaluate.zig 逐 ExprId 创建 ArenaAllocator 的模式——将临时 Arena 提升到 Lower 实例级复用（仅 rewindRetainingCapacity），禁止在单节点求值级别跨越 Zig↔ZX 生成边界。
4. 拆分巨型共享 types.zig 并调整 audit_wave.py 门禁导向：按类型哈希或所属子包切分 ABI 类型定义，避免单处类型改动击穿全部 64 个编译分区；同时修改 audit_wave.py——严禁新增自定义宿主 pub fn commit 与内部 .store.rx，并对主攻 analyzer.zig / parser.zig 等千行核心文件的波次放宽临时桥接单文件行数限制，改为考核“.store.rx 数量与跨边界 executeIn 调用次数净下降”。
