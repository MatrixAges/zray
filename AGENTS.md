# zray 项目约定（AGENTS.md）

## 1. 协作与 Git 规则

- **Commit 规范**：Git commit message（标题与正文）必须使用英文，符合常规 commit 规范；自举迁移提交一律使用 `feat(...)`（不得使用 `chore(...)`），标题与正文必须清晰说明本次实际迁移的模块、功能或优化内容，且**严禁包含 `Wave NNN` / `wave *` 等无意义波次编号表达**。
- **全量收口**：每次提交推送前统一处理所有未提交变更（含未跟踪文件，`.gitignore` 排除的构建产物和临时日志除外），一并验收、提交并推送，随后确认工作区干净且无未推送提交；不得只提交局部。
- **分支与 Worktree 限制**：未经用户明确要求，不得自动创建本地或远程 Git 分支；**严禁使用 `git worktree` 或在 `swarm` / 子智能体中使用 `workspace="share"` / `workspace="branch"` 等任何 worktree 模式**（所有并行执行者统一在主工作区使用 `workspace="inherit"` 并通过严格互斥 `--owns` 隔离，严禁任何子 agent / Swarm worker 运行 `zig build`，所有 `zig build` 与测试统一交由主 agent 串行执行）。
- **文档防堆叠与独立波次规范**：主文档（`README.md`、`越界写法治理清单.md` 等）仅留总览表、当前状态与索引，仅在里程碑统一更新；**禁止持续向任何单文件追加波次日志或台账行**，`docs/perf_rss_100x_diagnosis.md` 冻结为历史档案（止于 Wave 380）。**`docs/todos_self_hosted.md` 仅记录整体任务、前置依赖与 `[ ]`/`[x]` 状态，严禁记录 `Wave *` 波次编号、流水账或单波验收详情**（发现不合理直接修订条目）。Wave 1–100 按每 5 波一档归档（`docs/自举执行计划/waves/wave-001-005.md`…`wave-096-100.md`），**Wave 101 起每波独立一档 `wave-NNN.md`（Wave 381 起强制精简为单一事实源，~12–20 行：一行结论 + 结构化指标行 + 3–5 条改动要点 + 1 行 diff 摘要；严禁重复抄录 `stage0` SHA-256 模板、冗长 file-URL 列表、中间重试流水或例行清单）**；`docs/自举执行计划/HANDOFF.md` 保持 `≤ 35` 行轻量指针（仅含 pinned `stage0`、会话模式、最新 `wave-NNN.md` 单行链接与下一波队列）；越界明细按类与每 5 波拆至 `docs/自举执行计划/越界治理/`（详见 [文档分工](rules/文档分工.md)）。
- **无人值守决策**：处于 `goal` 模式且无人值守时，不得向用户提问；遇决策点依业界最佳实践或相关最新论文自主决定并继续推进。
- **行为健康诊断联动（行为健康诊断更新日期：`2026-12-16 13:35`）**：每 2 小时巡检监控员发现执行跑偏或需纠偏/止损时，会覆写更新 [docs/behavior_health_diagnosis.md](docs/behavior_health_diagnosis.md) 并刷新本行更新日期（不依赖跨会话直发消息）；**正在执行任务的会话一旦发现本行更新日期变化，必须立即优先读取 [docs/behavior_health_diagnosis.md](docs/behavior_health_diagnosis.md) 并严格按其中的纠偏或止损指令执行**（若状态为“健康/无待处理纠偏项”则继续原任务）。无人值守期间严禁向用户下达手动操作指令。
- **先中文回复提问再执行**：当用户提出问题时，必须先用中文正面完整回复用户的问题，然后再继续执行或恢复后台任务（切勿在未输出中文回复前直接调用 `swarm_wait` 静默挂起）。
- **对外回复说人话**：回复给用户的聊天文本必须像正常人聊天一样说大白话、少专业词汇，**严禁出现“仓规审核”“提交收口”“全量回归”“门禁”“核验”“波次”“落盘”“治理”等 AI/黑话词汇**；聚焦讲清楚**为什么要做、做到什么程度了（有哪些成果）、接下来要做什么**，并尽量带上关键实测数据信息（数量、耗时、体积、通过率等）；严禁在给用户的进度或结论回复中罗列内部脚本名、stage/波次编号、命令行参数或底层过程流水。
- **用户原话记录**：`docs/` 下允许本地生成 `.gz`、`.log`、`.json`、`.jsonl`、`.txt` 文件，但必须由 `.gitignore` 排除且不得提交；唯一例外是 [docs/user_request.log](docs/user_request.log)（单文件不拆分、按时间升序追加）。每行为一条纯文本（多行内容折叠为单行，不含 JSON 包装或多余字段，无空行）；只记录有持续需求或约束意义的原话（进度询问、单纯“继续”、已完成的一次性指令、过时/已撤回规则及重复消息不记录）。

## 2. 核心架构红线

- **设计原则**：You are the owner and long-term maintainer of this codebase, and its design is up to you.
- **结构化代码与 IR 生成（全链路禁模板）**：Zig 代码必须通过 `genz` 的结构化原语、IR/AST 构造并由统一 `printer` 输出；禁止使用模板、插值、字符串拼接或 `RawCode` 直接生成完整 Zig 语句或模块（`printer` 仅负责输出语法 token 与正确转义的字面量）。**编译器前端与中端亦严禁通过字符串模板或源码切片拼接合成 ZX 或 RX 源码再重新调用 parser（如 `std:synthetic`、`__lref_*`、`__zx_apply_types` 等伪模块模板），必须通过已解析 AST 或结构化 `zx.ir` 构造并走正规类型/所有权校验（存量由 [终局自举任务清单](docs/todos_self_hosted.md) `T-clean` 专项清零，严禁新增）。**
- **Zero runtime 与静态链接**：所有特性编译为普通 Zig 并静态链接；不得新增或嵌入 zray 专用运行库、解释器或动态加载层；允许应用语义所需的 Zig 标准库调用与显式静态原生模块。
- **Zero copy 契约**：ZX 复合值默认共享或借用已有存储，不可变更新复用未改部分，不得先整份复制再依赖后端优化消除；优先在返回位置就地构造、静态借用、转移所有权或通过切片共享。标量普通传值；必要复制须有语义与所有权依据。I/O 零拷贝按平台与生命周期选用；临时缓冲和 arena 的释放须对应最后使用点。
- **State 边界**：应用生命周期内的显式共享内存状态（`*.state.zx` + `createState` + `<State from as>`），跨调用和请求保留，应用结束后释放；不得自动落盘、序列化、恢复或引入状态目录（历史旧 Store 规范已归档至 [Store 设计](docs/archive/Store设计.md)，现行设计见 [State 与 Hooks 重设计方案](docs/zx_state_hooks_plan.md)）。
- **ZX 无副作用原子化与 State / Hooks 边界**：ZX 函数必须保持原子化；共享状态读写通过 `useState`/`setState`/`useSelector`/`useDispatch`（读写集合与 effect 行由编译器自动推断，Module `<State from as>` 为能力边界，旧 `<Store>`/`.store.rx`/`$store`/`setter`/`{ $store }` 已彻底移除）；生命周期/上下文/资源句柄/请求上下文使用 `use*` hooks（`useEffect`/`useEmit`/`useContext`/`useRef`/`useRequest`/`useSignal`/`useDeadline`），无状态环境能力（`std:fs`/`std:time`/`std:http`/`std:process`/`std:child_process`/`std:random`/`std:log`/`std:crypto/blake3` 等）通过 `export declare capability` Effect Module 直调（`import fs from "std:fs"`）并支持 RX `<Provider>` 静态单态化替换（所有 hooks、State API 与能力模块一律 `import … from` 导入，不设内置全局名）。**严禁在 ZX 中通过 `mutable_opaque` 句柄或带副作用的 `.d.zx` 变更回调维护可变状态**，也禁止为只读选项/布尔判断/纯路径分类添加 `.d.zx` getter 回调（直接向 RX 传入不可变值）；外部句柄改用 `ref`/`useRef`。
- **严禁超越 zray 语言特性的越界写法**：禁止在 RX/ZX 或面向应用开发者的 `packages/std` 中新增或扩大越界逃生口子——（1）不得新增 `memory.write*`、`memory.copyBytes`、`memory.fill*` 等直接原地写内存调用，不得新增 `memory.*Relaxed`/`Acquire`/`Release`/`Sequential`、`compareExchange*`、`waitU32`/`wake*`、`fetchAdd*`、`bytes.loadAtomic` 等底层原子/线程原语，不得新增 `memory.selectAllocator`/`resetArena*`/`releaseArena`/`rewindScratchArena` 等手动内存生命周期操作，RX 中严禁 `<Call fn="memory.*">`；（2）面向用户的 `packages/std` 严禁导出 `mutable_opaque` 句柄或原子并发原语（`std:*` 只暴露纯值运算与受控 I/O）；（3）自举 RX/ZX 源码严禁新增 `import ... from "zig:*"`（统一走 `std:*` 或纯 ZX）；（4）严禁新增通过 `mutable_opaque` / `*_host` / `memory.write*` 修改外部内存的纯副作用 `void` ZX 函数（必须返回纯值，或经 `<State>` 与 `useState` / `useDispatch` 提交共享状态）。每次自举迁移收口必须核查上述四项：**零新增越界且存量净减少**（同时严守正向自举原则，不得把逻辑退回手写 Zig）。
- **工具链功能与规则单一事实源（仅由 `zxc` 自身实现）**：凡属 zray/ZX/RX 语法、类型、语义、格式化、风格/导入导出/命名/微包装/权限越界 lint 及跨清单与工作区未引用分析，一律只能在 `zxc`（`packages/{compiler,lint,cli}`）本体实现并作为唯一事实源运行；**严禁在 `scripts/check_repo_rules.py`、`audit_wave.py`、`format.mjs` 或任何 Python/Node 外部脚本中平行重写或代劳 zray 工具链功能**（避免双实现漂移与不同步；合理留在外部脚本的非 zray 仓规、进程/构建编排、CI/性能脚本与编译器内部离线生成脚本无需 `zxc` 支持，对 zray 检查仅做薄调用，存量外部副本按 [单一事实源收敛方案](docs/zx_lint_single_source_of_truth_plan.md) `H-lint-ssot-1..4` 清零并移除）。
- **统一库与依赖方向**：RX（模块内编排层）与 ZX（逻辑层）围绕同一模块和公开接口组织，不得拆成独立 RX/ZX 库（见 [统一库设计](docs/2026-10-05/统一库设计.md)）。ZX 只导入 ZX 逻辑、类型或已注册接口，严禁导入或再导出 RX（源码、包别名与编译库一致）。
- **RX 编排与 ZX 原子逻辑**：
    - **RX**：显式表达处理阶段、数据依赖、执行顺序、分支、短路和汇合；属性值只做数据引用、组装、简单运算及静态字符串数组 `pick`/`omit`，禁止普通函数调用，严格遵守无环约束。
    - **ZX**：承担内聚的原子逻辑（计算、谓词、校验或集合/循环/递归算法），不在 ZX 中隐藏跨职责的阶段调度或大型总控。
    - **禁用反模式**：禁止“RX 只套一层巨型 ZX 总控”的假编排（本身仅单原子操作的模块除外），也禁止为拆文件制造机械微碎片或纯转发层；若复用整段 RX 需要堆叠分支或中间状态，应先重整底层 ZX 职责，仅流程、顺序与效果全同才复用整段 RX（见 [RX 开发约定](rules/RX开发约定.md#编排复杂度与复用)）。

## 3. 项目规则索引

修改对应范围前先阅读以下文档（内部源码与构建规范不得写入面向应用开发者的 `packages/skills/`）：

- [用户目标](docs/user_request.log)：核对需求原话与后续修正（历史授权不自动扩展到新任务）。
- [终局自举任务清单](docs/todos_self_hosted.md)：全仓语言能力、清理与 Zig → RX/ZX 自举迁移的多级 Todo 任务清单、前置依赖与终局边界（**只记录整体任务与 `[ ]`/`[x]` 状态，严禁记录波次（Wave）或流水账**；照清单推进，发现不合理时直接修改对应条目再实施，完成后即时勾选 `[x]`）。
- [自举完成标准](rules/自举完成标准.md)：终局依赖闭包检查与三阶段自编译验收标准。
- [自举执行计划总览](docs/自举执行计划/README.md)：各包自举诊断、硬门禁、阶段路线与进度总表（阶段收口随批更新）。
- [工程执行与自举迁移方法](WAY.md)：先小范围试点验证再扩面推进、验证分层与交付流程。
- [文档分工](rules/文档分工.md)：用户文档（`packages/skills`）与内部规范（`rules/`）边界。
- [RX 开发约定](rules/RX开发约定.md)：标签实现、无环约束、校验接口与回归要求。
- [构建产物清理](skills/build-artifact-cleanup/SKILL.md)：核验产物的保留与清理规范。
- [代码规范](rules/代码规范.md)：文件命名、分形目录、ZX/RX 排版与语法约束、TS/TSX 规范。

## 4. 自举执行与验收

- **Codex 委托执行配置**：
    - `CODEX_DELEGATION=on`（`on` / `off`；**仅当设为 `on` 时**，执行任务前必须先阅读 [Codex 委托编排指南](skills/codex-executor/ORCHESTRATOR.md) 及配套 [SKILL.md](skills/codex-executor/SKILL.md) / [RULES.md](skills/codex-executor/RULES.md) 并按其全权委托本机 Codex 执行，且禁止读取 Swarm 指南或调用 `swarm`；设为 `off` 时跳过且不要读取或调用任何 `skills/codex-executor/` 文档与脚本）
    - `CODEX_SPEED_TIER=default`（`default` / `fast`；常规 worker 使用 `gpt-6.3-astra` `medium`，`--research` 研究者使用 `gpt-6.3-astra` `xhigh`，均保持 `default` 档；脚本自动读取本声明）
    - `CODEX_CONCURRENT=6`（最大并发执行槽位数，脚本自动读取本声明）
    - **Swarm 编排（仅 `CODEX_DELEGATION=off` 时生效）**：开启 Antigravity 原生 `swarm`（默认并发 **2–3 个**，上限 **3 个** worker，统一用 `hydrogen high`），须先阅读 [Swarm 编排指南](skills/swarm-orchestrator/SKILL.md)。**分析诊断阶段与代码实现阶段均可直接并发调度 Swarm 协作分析与实施**（无需强制主控单独做完全部根因分析，避免主控上下文过快膨胀压缩）。所有 worker 必须使用 `workspace="inherit"`（严禁 worktree）并按严格互斥 `--owns` 隔离，**严禁任何子 agent / Swarm worker 运行 `zig build`**（仅允许 `zig ast-check`/`zxc format --write`/`zxc lint`/`git diff --check`），全部构建与测试统一由主控经 `scripts/run_bounded.py` 串行执行；worker 完成各自阶段任务后**必须立即 `swarm(action="kill")`**，严禁长期挂起闲置子会话。
- **迁移方法与步长**：**先小范围试点再扩面（严禁先大步实现再 debug）**：凡涉及 ABI、布局、代码生成、内存/分配器、状态机或跨模块批量迁移的改动，必须先用小部分代表性代码（1–2 个模块/入口或最小调用链）做端到端试点，实测正确性、编译耗时、峰值 RSS 与产物体积无回退且确认效果后，再大范围铺开执行。严格对照 [todos_self_hosted.md](docs/todos_self_hosted.md) 前置条件与并行组选取 **2–3 条正交、可独立归因轨道**，**严禁把 5–6 条跨层轨道一次性塞进同一未提交工作树**，并严格遵循“**功能实现波与性能/回退修复波分离**”（禁止在同一波内将架构/性能大改与新功能轨道混作一团）。进入自举删 Zig 阶段后，按 [WAY.md](WAY.md) 先试点验证、再按完整子系统或整目录垂直端到端吸收并物理 `git rm` 推进（不搭临时过渡桥，不把 A.zig 合并进 B.zig，不删改或放宽既有测试断言；**提交的 `.md` 文档变更不参与变更行数统计**）。**如发现清单中某项任务不合理、过时或边界有误，必须先修订对应 Todo 文档再实施，并在验收通过后即时勾选 `[x]`**。局部受阻先推进其余路径；无新代码或新证据时停止重复试错。
- **工作量证明与门禁（不达标不放行）**：
    1. **分阶段门禁**（[DeepThink 优化蓝图](docs/deepthink_optimization.md) Phase 1 / A5；废除 `EFF_RX_ZX >= +1,500` 强制下限，禁内联 `python3 -c` 审计）：
        - **语言能力 / 清理 / 性能修复波（非自举删 Zig 波）**：必过 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`），严守 4 条架构防退化硬阻断、四类越界零新增、保护目录、`SEED_NET <= 0`、`unref == 0`、`git diff --check`、零 worktree 与零 `--serve`/`zig` 残留（豁免自举删行门槛）。
        - **自举删 Zig 波（`SH-Phase 0`–`SH-Phase 6`）**：必过 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）：4 条防退化硬阻断（非测试 `.zig` `pub fn commit(`、`packages/{compiler,genz}/` `.state.zx`、操作码 `switch (x.operation/step/kind/action)`、`entries.zig` `.path =` 均净变 `≤ 0`）；`unref == 0`；`PROD_ZIG_NET <= -150`（全仓 ~30,000L 实证盘点确认 97%+ 纯业务逻辑已自举、仅余薄宿主/FFI 边界后，由早期千行巨无霸期 `1,000` 下限实证调整为 `150`，`RATIO` 仅观测）、单保留非测试 `.zig` 净增 `≤ 50`（主攻千行大文件且 `entries.zig` 与 `compiler`/`genz` `.state.zx` 同步净降时自动豁免过渡桥）、全部 `*_seed.zig` 净变 `≤ 0`；整文件物理删除 `DELETED_PROD_ZIG >= 2`（纯净瘦身波 `PROD_ZIG_NET <= -150` 且单文件 `MAX_SINGLE <= 0`，或主攻千行大文件达 `PROD_ZIG_NET <= -1,800` 可豁免）。阶段文档须登记 `总 Zig 净删行`、`单文件最大 Zig 净增` 与 `seed Zig 净变`。
    2. **正向迁移与禁 Zig→Zig 拼文件**：自举只能把手写 Zig 的算法、编排与状态端到端迁入 RX/ZX/`<State>` 并直接消除对应 Zig 代码；**严禁把 A.zig 代码合并/内联/搬运到 B.zig 或 `*_seed.zig` 来刷“删除 `.zig` 文件数”，严禁删除已有 RX/ZX 编排或退回手写 Zig 来压低 `.d.zx`/`entries.zig`/`@ptrCast` 计数，也严禁在 Zig 侧新造“外层 Zig + State 操作码解释循环”的双向胶水膨胀**。消除“乒乓跳板”的唯一合法方向是让 RX `<Loop>`/`<State>` + ZX 端到端闭环吞下整段逻辑与状态。
    3. **多维联合判据**：同步核查（1）正式调用链中 RX/ZX 承担的职责是否净扩大、（2）手写 Zig 业务行数与状态是否真实减少而非在文件间搬运、（3）`.d.zx` / 入口数 / `@ptrCast` 下降是否源自 RX/ZX 吸收、（4）行为回归、三阶段自编译与性能表现、（5）四类越界写法满足“零新增且存量净收敛”且受保护目录零改动。
- **一波一会话自动接力与止损**：每个会话固定负责 1 波：**用户手动开启的 `/goal` 会话不设“目标 45–60 分钟、硬上限 120 分钟 / 4 次压缩 / 1200 步”限制**；**由 `relay_goal_session.py` 主动创建的接力会话**（无法开启 `/goal`）保持 **目标 45–60 分钟，硬上限 120 分钟、4 次上下文压缩或 1200 步**。接力会话触及上限且核心门禁通过时，即封盘清探针并正常提交接力；**若触及上限时（或大改后连续 2 轮定位仍严重退化）`smoke_stage1.py` 等硬门禁仍未达标**：严禁带病提交未达标源码，也严禁无新证据空转！必须立即 `swarm(action="kill")`、移除全部 `[PROBE]` 探针、将未达标源码变更归档为 `.zig-cache/verification-tmp/` 补丁后干净还原未达标源码（保留用户明确要求的规则文档修改）、在 [HANDOFF.md](docs/自举执行计划/HANDOFF.md) 写明已验证根因与**下一步单点最小试点方案**；若工作区仅余已验证文档/规则变更可单独提交推送并运行 `relay_goal_session.py` 交棒，否则直接汇报止损状态并**本会话立即停止**。正常波验收通过、覆写更新 [HANDOFF.md](docs/自举执行计划/HANDOFF.md)、全量提交推送并确认工作区干净且零活跃子进程/`--serve` 残留后，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py`，核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后**本会话立即停止**。上下文 >200K 时切勿切换高成本模型做常规调度。
- **Orchestrator 源码修改与重编熔断（仅 `CODEX_DELEGATION=on` 时生效）**：Codex 委托模式下收口集成期主控仅允许极少量局部胶水修正（直接 `edit_file`/`write_file` 修改源码累计 `≤ 8` 次、增量 `bootstrap-stage` 重试 `≤ 3` 次），超限时拆出边界回派 Codex worker。Swarm 模式下无此硬限制，集成期局部编译/接口胶水错误由主控直接快速修复，避免为少量报错反复派回 worker 乒乓拖慢节奏。
- **语义与能力对齐**：迁移前核对原算法、数据结构、所有权、求值顺序与分配成本；常量通过静态导出直接引用，禁止加函数包装。遇到通用语言/标准库/生成器能力缺失时，先补齐并独立验收，再迁移消费代码，不得用专用 Zig 桥、额外复制或改写算法凑合迁移。生成质量缺陷修生成器，语义错误修逻辑。**遵循“先小部分代码测验确认效果，再大范围执行”**，严禁“先大步全量实现再事后 debug/优化”；**任何方案在小范围实测或全量验收中若引发时间或 RSS 大幅退化（相对固定基线 RSS > 1.5x 或墙钟 > +3s），即判定该实现方案本身有缺陷，必须立即回退或重设计方案，严禁带病扩面或合入**。
- **进度汇报与排查**：按“已完成 / 进行中 / 未完成”及可运行结果和提交记录汇报；**仅当用户明确要求时统计代码行数**。缺少优化方向时先检索近期编译器/LLVM/PL 论文提炼假设并小范围实测；长时间未解难题可创建一个 `gpt-6.3-astra` 研究者（`--research`，`xhigh` 推理强度）协助定位根因。
- **启动前状态判定与防卡死硬门禁**：
    1. **启动前核态**：每次启动构建/测试前，先检查 `manage_task(list)`、残留 `zxc-bootstrap --serve` 与孤儿 `zig`/`maker`/`partition-objects` 进程及多余 Git worktree，清干净后再启动；同一任务未退出不得重复派发或盲杀。
    2. **强制非驻留**：所有 `zig build`、`zxc` 与 `zxc-bootstrap` 命令必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，防止无超时 `--serve` 守护进程泄漏。
    3. **新产物短探活再跑长链**：刚编出的新 `stage1` 先跑短限时单 manifest 冒烟探活（判定无死循环），再串接 `stage2`/`stage3`（三阶段构建 `NotificationTimeoutSeconds ≤ 300`）；严禁无硬超时保护运行 `lldb`、`sample`、`dtrace`、`xctrace` 等调试与采样命令（shell 硬超时 `≤ 30s` 且 `NotificationTimeoutSeconds ≤ 60`），禁止对 `-fstrip` 二进制运行 `sample` 或在 macOS 上无保护运行 `lldb --batch`（SIP/符号解析可干挂 30 分钟以上），定位问题优先使用最小日志探针或隔离 `zig test`。
    4. **后台命令超时与禁扫缓存防卡死**：**源码检索一律用 `git grep`**（严禁对含 `.zig-cache/`/`zig-out/`/`.zxc/` 的目录如 `packages/*/` 运行 `grep -r`/`find`/`du`，曾因扫 `packages/test/.zig-cache` 死锁）；**所有可能转入后台的命令必须经 `run_bounded.py --timeout` 并显式设 `NotificationTimeoutSeconds`（≤ 900）**，严禁无超时裸等（进程卡死被外部强杀后仅发低优先级取消事件，会导致会话永久停在 `idle` 无法唤醒），并禁止直接执行含 `--listen=-` 的 `.zig-cache/args/*` 响应文件。
    5. **有界封装脚本与 macOS 链接防线**：构建/测试/冒烟经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>` 执行（内置拦截 `git worktree add`、全局 `flock` 编译串行锁、默认 12 GB 进程组 RSS OOM 看门狗与进程组回收）；`stage1` 冒烟用 `scripts/smoke_stage1.py`（`STAGE1_SMOKE=PASS`），Tier 1 分批验证用 `scripts/verify_tier1.py`（按变更规模与影响面按需全跑或传 `--skip-core`/`--skip-tests`/`--skip-cli` 分项跑，非每波机械必跑，`TIER1_VERIFY=PASS`），规则检查用 `scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）；macOS Zig 0.17.1 下链接 `compiler` 的 `packages/test` 目标避开 `-Doptimize=Debug` / `-Dstrip=false` 链接 SEGV，改用 `-Doptimize=ReleaseSmall`（或 `ReleaseSafe` + `.strip = true`）。
- **性能验收与防退化硬门禁**：文档、格式、命名及等价写法调整不做性能测试；实际开销变化只测受影响路径，并注明工具自身生成阶段与运行后端（不能将 seed 工具产物与自编译工具直接混比）。**100 倍优化目标（耗时与峰值 RSS）必须以端到端 `zray -> bin` 全冷构建为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig` 阶段。**`scripts/smoke_stage1.py` 内置 `main.json` 峰值 RSS（`<= 1200 MB`）、墙钟（`<= 12s`）与二进制体积（`<= 13 MB`）硬红线门禁，**凡触及 `genz`/`core` ABI、facade 或 lowering 的波次必过默认红线，严禁调宽默认阈值、严禁使用 `--allow-perf-regression` 绕过门禁带病合入或刷新固定 `stage2` 引导器**（值优先 `CanonicalStruct` 严格面向外部/原生 ABI 边界，内部热调用与大只读结构体须保持 `*const` 借用）。高危 ABI/性能修复波绝对纯粹，**严禁夹带任何新功能轨道或无关删行任务**；严禁容忍新增“基线既有失败”，P0 压回基线后立即专项清零历史 7 项基线红灯。常规功能/整改波不追逐 `< 1s` 微调；记录单阶段变化（墙钟与 CPU 容差各 1s）及相对固定基线的累计变化（累计退化 >3s 必须定位；固定基线不可重置）。
- **分层验收提速（常规波快验 + 关键关口 Tier 2 全验）**：
    - **Tier 1 常规快迭代波（按变更规模与必要性分层，禁止机械跑满 6 分钟 12 步）**：迭代中途严禁反复清缓存重跑 3 阶段全量自编译，**严禁连续多波触发 Tier 2 全验**；worker 退出前自跑 `zxc format --write`/`zxc lint`/`zig ast-check`/`git diff --check`；收口必过对应门禁（`--diagnosis-gate` / `--wave-gate`）与 `check_repo_rules.py`；所有构建与测试必须带 `-Dgenerated-partitions=4`（未改生成 ABI 时下游一律复用固定 `stage0` 缓存），严禁重跑全量 `packages/test` 矩阵或无关套件。**是否运行完整 12 步 `scripts/verify_tier1.py`（约 6 分钟）必须看代码变更规模与必要性**：
        - **局部/小范围变更**（纯文档/规则、单包 `cli`/`pkgs`/`lint` 改造、独立测试修复、不改共享 ABI/代码生成/运行时的小范围重构）：**跳过完整 12 步 `verify_tier1.py`**（或传 `--skip-tests`/`--skip-cli`/`--skip-core` 仅跑必要部分），只跑受影响包自身构建/单测 + 直接相关的定向测试；仅当改动触及 `compiler`/`genz`/`core` 或被编译器消费的 `lint` 代码时才增量重编 `stage1` + 默认红线 `smoke_stage1.py`（纯 `cli`/`pkgs` 跳过 bootstrap）。
        - **大范围/高影响变更**（跨包大重构、`compiler`/`genz`/`core` 核心、ABI/代码生成/运行时/存储状态大改，或连续多波未全检的阶段汇总检查）：再完整跑一次 12 步 `scripts/verify_tier1.py`。
    - **Tier 2 里程碑全验波（仅限关键关口：新语言能力/ABI 合并晋升 `stage0`、`genz` 清零、`compiler + cli` 清零、终局 `SH-6`，或性能/分配器/Store/State 底座大改）**：仅在 `stage1` 先通过 `smoke_stage1.py` 默认硬门禁后，于最终封口时执行 **1 次**清缓存 3 阶段自编译（`stage1 == stage2 == stage3`）、5 清单逐字节对照、3 轮冷 `main` 基准及目标回归矩阵，并刷新固定 `stage2` 引导器。
- **构建产物与清理**：固定并复用实验与验收目录，不按次累积副本；阶段收口、磁盘不足或连续工作约 6 小时按[清理 Skill](skills/build-artifact-cleanup/SKILL.md)清理。使用中的引导器和固定基线逐行登记于 `.zig-cache/.cleanup-keep`，用完即删。

## 5. 代码规范摘要（完整细则见 [rules/代码规范.md](rules/代码规范.md)）

- **命名与目录**：仅 `labels/` 允许 PascalCase 文件名，其余源码统一 `snake_case`；按职责分形组织目录，测试统一放同级 `tests/` 目录。
- **ZX / RX**：90 列换行、非空对象与 ≥2 元素数组/枚举垂直多行；`.zx` lint 默认上限 360 行（超限按职责拆目录，禁机械切片/转发层）；`index.zx` 仅做 barrel 再导出；`pipeline`/`condition`/三元/`match`/`loop` 与可空字段 `name?: T` 细则见 [rules/代码规范.md](rules/代码规范.md)。
- **TS / TSX**：仅限仓库自有源码，禁 `any`、禁 `void fn()`、禁 `#` 私有成员，细则见 [rules/代码规范.md](rules/代码规范.md)。
