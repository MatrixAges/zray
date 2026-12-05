# zray 项目约定（AGENTS.md）

## 1. 协作与 Git 规则

- **Commit 规范**：Git commit message（标题与正文）必须使用英文，符合常规 commit 规范；自举迁移提交一律使用 `feat(...)`（不得使用 `chore(...)`），标题与正文必须清晰说明本次实际迁移的模块、功能或优化内容，且**严禁包含 `Wave NNN` / `wave *` 等无意义波次编号表达**。
- **全量收口**：每次提交推送前统一处理所有未提交变更（含未跟踪文件，`.gitignore` 排除的构建产物和临时日志除外），一并验收、提交并推送，随后确认工作区干净且无未推送提交；不得只提交局部。
- **分支与 Worktree 限制**：未经用户明确要求，不得自动创建本地或远程 Git 分支；**严禁使用 `git worktree` 或在 `swarm` / 子智能体中使用 `workspace="share"` / `workspace="branch"` 等任何 worktree 模式**（所有并行执行者统一在主工作区使用 `workspace="inherit"` 并通过严格互斥 `--owns` 隔离，严禁任何子 agent / Swarm worker 运行 `zig build`，所有 `zig build` 与测试统一交由主 agent 串行执行）。
- **文档防堆叠与独立波次规范**：禁止在单个 Markdown 中持续追加多波流水账；主文档（`README.md`、`越界写法治理清单.md` 等）仅留总览表、当前状态与分档索引。**`docs/todos_*.md`（`todos_diagnosis.md`、`todos_self_hosted.md`）只用来记录整体任务、前置依赖与任务状态（`[ ]` / `[x]`），严禁在其中记录 `Wave *` 波次编号、波次流水账、修订日志表或单波验收详情**（发现任务不合理或范围调整时直接修改对应任务条目本身；波次执行与验收记录统一放 `docs/自举执行计划/waves/wave-NNN.md`）。历史波次（Wave 1–100）不做有损删减，按**每 5 波一个独立 `.md`** 拆分为 `docs/自举执行计划/waves/wave-001-005.md` … `wave-096-100.md`；**从 Wave 101 起严格每波一个独立文件 `docs/自举执行计划/waves/wave-NNN.md`**；`越界写法治理清单.md` 的 5 类明细完整拆至 `docs/自举执行计划/越界治理/category-*.md`，早期波次按**每 5 波一个 `.md`** 拆至 `docs/自举执行计划/越界治理/waves/`。
- **无人值守决策**：处于 `goal` 模式且无人值守时，不得向用户提问；遇决策点依业界最佳实践或相关最新论文自主决定并继续推进。
- **先中文回复提问再执行**：当用户提出问题时，必须先用中文正面完整回复用户的问题，然后再继续执行或恢复后台任务（切勿在未输出中文回复前直接调用 `swarm_wait` 静默挂起）。
- **用户原话记录**：`docs/` 下允许本地生成 `.gz`、`.log`、`.json`、`.jsonl`、`.txt` 文件，但必须由 `.gitignore` 排除且不得提交；唯一例外是 [docs/user_request.log](docs/user_request.log)（单文件不拆分、按时间升序追加）。每行为一条纯文本（多行内容折叠为单行，不含 JSON 包装或多余字段，无空行）；只记录有持续需求或约束意义的原话（进度询问、单纯“继续”、已完成的一次性指令、过时/已撤回规则及重复消息不记录）。

## 2. 核心架构红线

- **设计原则**：You are the owner and long-term maintainer of this codebase, and its design is up to you.
- **结构化 Zig 生成**：Zig 代码必须通过 `genz` 的结构化原语、IR/AST 构造并由统一 `printer` 输出；禁止使用模板、插值、字符串拼接或 `RawCode` 直接生成完整 Zig 语句或模块（`printer` 仅负责输出语法 token 与正确转义的字面量）。
- **Zero runtime 与静态链接**：所有特性编译为普通 Zig 并静态链接；不得新增或嵌入 zray 专用运行库、解释器或动态加载层；允许应用语义所需的 Zig 标准库调用与显式静态原生模块。
- **Zero copy 契约**：ZX 复合值默认共享或借用已有存储，不可变更新复用未改部分，不得先整份复制再依赖后端优化消除；优先在返回位置就地构造、静态借用、转移所有权或通过切片共享。标量普通传值；必要复制须有语义与所有权依据。I/O 零拷贝按平台与生命周期选用；临时缓冲和 arena 的释放须对应最后使用点。
- **Store 边界**：应用生命周期内的显式共享内存，跨调用和请求保留，应用结束后释放；不得自动落盘、序列化、恢复或引入状态目录（见 [Store 设计](docs/2026-10-05/Store设计.md)）。
- **ZX 无副作用原子化 + Store 承载运行时状态**：ZX 函数必须保持原子化与无副作用（纯输入计算并返回纯值，或仅在 RX 显式授权 `setter={[$store.别名.对象]}` 的调用中更新对应的 `Store` 共享状态）。**严禁为了绕开全局变量限制在 ZX 中通过 `mutable_opaque` 句柄或带副作用的 `.d.zx` 变更回调维护可变状态**，也禁止为只读选项/布尔判断/纯路径分类添加 `.d.zx` getter 回调（直接向 RX 传入不可变值）；需要在运行期跨调用持续存在的内存对象（如缓存、索引、会话/观察状态等）应随构建链路打通以 `.store.rx` `<Store>` 显式建模。
- **严禁超越 zray 语言特性的越界写法**：禁止在 RX/ZX 或面向应用开发者的 `packages/std` 中新增或扩大越界逃生口子——（1）不得新增 `memory.write*`、`memory.copyBytes`、`memory.fill*` 等直接原地写内存调用，不得新增 `memory.*Relaxed`/`Acquire`/`Release`/`Sequential`、`compareExchange*`、`waitU32`/`wake*`、`fetchAdd*`、`bytes.loadAtomic` 等底层原子/线程原语，不得新增 `memory.selectAllocator`/`resetArena*`/`releaseArena`/`rewindScratchArena` 等手动内存生命周期操作，RX 中严禁 `<Call fn="memory.*">`；（2）面向用户的 `packages/std` 严禁导出 `mutable_opaque` 句柄或原子并发原语（`std:*` 只暴露纯值运算与受控 I/O）；（3）自举 RX/ZX 源码严禁新增 `import ... from "zig:*"`（统一走 `std:*` 或纯 ZX）；（4）严禁新增通过 `mutable_opaque` / `*_host` / `memory.write*` 修改外部内存的纯副作用 `void` ZX 函数（必须返回纯值，或经 RX `setter={[$store.*]}` 提交到 `<Store>`）。每次自举迁移收口必须核查上述四项：**零新增越界且存量净减少**（同时严守正向自举原则，不得把逻辑退回手写 Zig）。
- **统一库与依赖方向**：RX（模块内编排层）与 ZX（逻辑层）围绕同一模块和公开接口组织，不得拆成独立 RX/ZX 库（见 [统一库设计](docs/2026-10-05/统一库设计.md)）。ZX 只导入 ZX 逻辑、类型或已注册接口，严禁导入或再导出 RX（源码、包别名与编译库一致）。
- **RX 编排与 ZX 原子逻辑**：
    - **RX**：显式表达处理阶段、数据依赖、执行顺序、分支、短路和汇合；属性值只做数据引用、组装、简单运算及静态字符串数组 `pick`/`omit`，禁止普通函数调用，严格遵守无环约束。
    - **ZX**：承担内聚的原子逻辑（计算、谓词、校验或集合/循环/递归算法），不在 ZX 中隐藏跨职责的阶段调度或大型总控。
    - **禁用反模式**：禁止“RX 只套一层巨型 ZX 总控”的假编排（本身仅单原子操作的模块除外），也禁止为拆文件制造机械微碎片或纯转发层；若复用整段 RX 需要堆叠分支或中间状态，应先重整底层 ZX 职责，仅流程、顺序与效果全同才复用整段 RX（见 [RX 开发约定](rules/RX开发约定.md#编排复杂度与复用)）。

## 3. 项目规则索引

修改对应范围前先阅读以下文档（内部源码与构建规范不得写入面向应用开发者的 `packages/skills/`）：

- [用户目标](docs/user_request.log)：核对需求原话与后续修正（历史授权不自动扩展到新任务）。
- [Carbon 诊断任务清单](docs/todos_diagnosis.md)：Carbon 全仓诊断的多级 Todo 任务清单、前置依赖与任务状态（**只记录整体任务与 `[ ]`/`[x]` 状态，严禁记录波次（Wave）或流水账**；照清单推进，发现任务不合理时直接修改对应条目再实施，完成后即时勾选 `[x]`）。
- [终局自举任务清单](docs/todos_self_hosted.md)：后续全仓 Zig → RX/ZX 自举迁移的多级 Todo 任务清单、前置依赖与终局边界（**只记录整体任务与 `[ ]`/`[x]` 状态，严禁记录波次（Wave）或流水账**；照清单推进，发现不合理时直接修改对应条目再实施，完成后即时勾选 `[x]`）。
- [自举完成标准](rules/自举完成标准.md)：终局依赖闭包检查与三阶段自编译验收标准。
- [自举执行计划总览](docs/自举执行计划/README.md)：各包自举诊断、硬门禁、阶段路线与进度总表（阶段收口随批更新）。
- [工程执行与自举迁移方法](WAY.md)：大步迁移选批、验证分层与交付流程。
- [文档分工](rules/文档分工.md)：用户文档（`packages/skills`）与内部规范（`rules/`）边界。
- [RX 开发约定](rules/RX开发约定.md)：标签实现、无环约束、校验接口与回归要求。
- [构建产物清理](skills/build-artifact-cleanup/SKILL.md)：核验产物的保留与清理规范。

## 4. 自举执行与验收

- **Codex 委托执行配置**：
    - `CODEX_DELEGATION=off`（`on` / `off`；**仅当设为 `on` 时**，执行任务前必须先阅读 [Codex 委托编排指南](skills/codex-executor/ORCHESTRATOR.md) 及配套 [SKILL.md](skills/codex-executor/SKILL.md) / [RULES.md](skills/codex-executor/RULES.md) 并按其全权委托本机 Codex 执行，且禁止读取 Swarm 指南或调用 `swarm`；设为 `off` 时跳过且不要读取或调用任何 `skills/codex-executor/` 文档与脚本）
    - `CODEX_SPEED_TIER=ultrafast`（`ultrafast` / `fast` / `default`；常规 `gpt-6.2-sol` 执行速度档位，`--research` 的 `gpt-6.2-astra` 保持 `default`；脚本自动读取本声明）
    - `CODEX_CONCURRENT=6`（最大并发执行槽位数，脚本自动读取本声明）
    - **Swarm 编排（仅 `CODEX_DELEGATION` 为 `off` 时生效）**：当 `CODEX_DELEGATION` 设为 `off` 时，开启 Antigravity 原生 `swarm`（3 个子执行者，使用 `neon medium`），须先阅读 [Swarm 编排指南](skills/swarm-orchestrator/SKILL.md) 并按其调用内置 `swarm` 工具；所有 worker **必须**使用 `workspace="inherit"`（严禁 `share`/`branch` 创建 worktree）并按互斥 `--owns` 切分，**严禁任何子 agent / worker 运行 `zig build`（仅允许 `zig ast-check` / `zxc fmt` / `zxc lint`），所有 `zig build` 与测试统一交由主 agent 经 `scripts/run_bounded.py` 串行执行**。
- **迁移方法与步长**：**严格先全部完成 [todos_diagnosis.md](docs/todos_diagnosis.md)，未全部完成前严禁提前启动或夹带 [todos_self_hosted.md](docs/todos_self_hosted.md) 中的自举删 Zig 任务**。Carbon 诊断整改期严格对照 [todos_diagnosis.md](docs/todos_diagnosis.md) 中的前置条件与并行组选取 **2–4 条正交、可独立归因轨道**，严禁把 6–8 条全栈轨道一次性塞进同一未提交工作树，并严格遵循“**先实现并提交，再单开性能调优波**”（禁止在同一波内将全阶段架构重构与无上限微基准追逐混作一团）。待 [todos_diagnosis.md](docs/todos_diagnosis.md) 全部 `[x]` 转入 [todos_self_hosted.md](docs/todos_self_hosted.md) 后，按 [WAY.md](WAY.md) 以完整子系统或端到端调用链为单位推进，**移除 3,000 行上限，要求每波变更尽可能多、步子尽可能大**，优先锁定可整文件物理删除（`git rm`）的目标 `.zig` 文件或完整子目录（禁止 60 文件各削 20 行碎片化剥洋葱，同时保留主攻轨道拆解 `analyzer`/`parser`/`uniqueness` 等千行核心大文件），整批贯通后集中验收、提交并推送（**提交的 `.md` 文档变更不参与任何变更行数统计**）。**如发现清单中某项任务不合理、过时或边界有误，必须先修订对应 Todo 文档再实施，并在验收通过后即时勾选 `[x]`**。局部受阻先推进其余路径；无新代码或新证据时停止重复试错。
- **工作量证明与门禁（不达标不放行）**：
    1. **分阶段门禁**（见 [DeepThink 优化蓝图](docs/deepthink_optimization.md) Phase 1 / A5）：废除 `EFF_RX_ZX >= +1,500` 强制下限（改以实质交付评估为准），禁止粘贴内联 `python3 -c` 审计代码：
        - **Carbon 诊断期（[todos_diagnosis.md](docs/todos_diagnosis.md) 未全部 `[x]` 前）**：每波收口与提交前必须运行 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`，必须返回 **`AUDIT=PASS`** 才允许放行——严格把守 4 条架构防退化硬阻断、四类越界零新增、保护目录、`SEED_NET <= 0`、新增 RX/ZX `unref == 0`、`git diff --check`、零多余 worktree 与零残留 `--serve`/`zig` 进程（**豁免**自举期专属的 `PROD_ZIG_NET <= -1,000`、`DELETED_PROD_ZIG >= 2` 与单文件 `+50` 上限，避免为凑删行而提前夹带自举任务）。
        - **终局自举期（[todos_diagnosis.md](docs/todos_diagnosis.md) 全部 `[x]` 转入 [todos_self_hosted.md](docs/todos_self_hosted.md) 后）**：每波收口与提交前必须运行 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`，必须返回 **`AUDIT=PASS POW=PASS`** 才允许放行：
        - **4 条架构防退化硬阻断**：（a）非测试 `.zig` 自定义宿主 `pub fn commit(` 净变 **`≤ 0`**；（b）`packages/{compiler,genz}/` 下 `.store.rx` 文件总数净变 **`≤ 0`**；（c）非测试 `.zig` 操作码 `switch (x.operation/step/kind/action)` 净变 **`≤ 0`**；（d）`packages/compiler/build/entries.zig` 入口数（`.path =`）净变 **`≤ 0`**；
        - 有效 RX/ZX 代码（非测试、非 `.d.zx`、非 `index.zx`，剔除空行、注释、纯括号标点、`import`/纯再导出）仅作实质交付观测，新增文件**零无引用僵尸代码**；
        - 生产 Zig（自举期 `--wave-gate`）须满足 **`PROD_ZIG_NET <= -1,000`**（`RATIO` 仅作参考观测，不做硬卡点）、任意单个保留非测试 `.zig` 净增 **`≤ 50` 行**（主攻 `analyzer.zig`/`parser.zig`/`uniqueness/function.zig` 等千行核心大文件且 `entries.zig` 与 `compiler`/`genz` `.store.rx` 同步净降时，自动豁免过渡桥接文件 `+50` 上限）、全部 `*_seed.zig`（含逐文件）净变 **`≤ 0`**；
        - 整文件物理删除（自举期 `--wave-gate`）须满足 **`DELETED_PROD_ZIG >= 2`**（主攻千行核心大文件时须达到 `PROD_ZIG_NET <= -1,800` 才可豁免整文件数）；
        - 阶段文档须同步登记 `总 Zig 净删行`、`单文件最大 Zig 净增` 与 `seed Zig 净变`。
    2. **正向迁移与禁 Zig→Zig 拼文件**：自举只能把手写 Zig 的算法、编排与状态端到端迁入 RX/ZX/`<Store>` 并直接消除对应 Zig 代码；**严禁把 A.zig 代码合并/内联/搬运到 B.zig 或 `*_seed.zig` 来刷“删除 `.zig` 文件数”，严禁删除已有 RX/ZX 编排或退回手写 Zig 来压低 `.d.zx`/`entries.zig`/`@ptrCast` 计数，也严禁在 Zig 侧新造“外层 Zig + Store 操作码解释循环”的双向胶水膨胀**。消除“乒乓跳板”的唯一合法方向是让 RX `<Loop>`/`<Store>` + ZX 端到端闭环吞下整段逻辑与状态。
    3. **多维联合判据**：同步核查（1）正式调用链中 RX/ZX 承担的职责是否净扩大、（2）手写 Zig 业务行数与状态是否真实减少而非在文件间搬运、（3）`.d.zx` / 入口数 / `@ptrCast` 下降是否源自 RX/ZX 吸收、（4）行为回归、三阶段自编译与性能表现、（5）四类越界写法满足“零新增且存量净收敛”且受保护目录零改动。
- **一波一会话自动接力 + MD 交接文档驱动**：无论 `CODEX_DELEGATION` 为 `on` 还是 `off`，每个自举 `/goal` 会话均**固定负责 1 波**（目标单波 ~45–60 分钟，并达到同等工作量证明硬门禁）；**单波硬时间盒与压缩熔断**：单波硬上限为 **180 分钟** 或 **6 次上下文压缩**，一旦触及任一上限且核心功能与正确性已通过，**严禁继续追加新优化轨道或临时抬高验收门柱**——立即清理调试探针、完成收口与提交推送、将未完剩余项登记入 `HANDOFF.md`，并立即接力。完成该波全量验收、覆写更新固定交接文档 [HANDOFF.md](docs/自举执行计划/HANDOFF.md)（单文件覆写不堆叠，记录最新基线与下一波执行计划）、全量提交并推送后（确认工作区干净、无未推送提交、无活跃子进程与 `--serve` 残留），立即运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 自动新开干净的 `/goal` 会话（首条提示词仅极简指向 `AGENTS.md` 与 `HANDOFF.md`）；核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后**本会话立即停止**（严禁继续开第 2 波或设新定时器）。上下文 >200K 时切勿切换高成本模型（如 Opus）做常规调度。
- **Orchestrator 源码修改与重编熔断（`CODEX_DELEGATION=on` 时生效）**：收口集成期主控仅允许极少量局部胶水修正（**直接 `edit_file`/`write_file` 修改源码累计 `≤ 8` 次、增量 `bootstrap-stage` 重试 `≤ 3` 次**）；若根因排查超过 **15 分钟**、需跨多文件返工或 2 次重编仍未收敛，主控必须立即停止单兵改源码，拆出清晰边界回派 `gpt-6.2-sol`（`ultrafast`）Codex worker 执行（顽固根因可先派 1 个 `gpt-6.2-astra --research` 定位后再派 `sol` 落地）。
- **语义与能力对齐**：迁移前核对原算法、数据结构、所有权、求值顺序与分配成本；常量通过静态导出直接引用，禁止加函数包装。遇到通用语言/标准库/生成器能力缺失时，先补齐并独立验收，再迁移消费代码，不得用专用 Zig 桥、额外复制或改写算法凑合迁移。生成质量缺陷修生成器，语义错误修逻辑。遵循“先实现、再优化”，不得因性能退化撤回自举实现。
- **进度汇报与排查**：按“已完成 / 进行中 / 未完成”及可运行结果和提交记录汇报；**仅当用户明确要求时统计代码行数**。缺少优化方向时先检索近期编译器/LLVM/PL 论文提炼假设并小范围实测；长时间未解难题可创建一个 `gpt-6.2-astra` 子智能体（`high` 推理强度）协助定位根因。
- **启动前状态判定与防卡死硬门禁**：
    1. **启动前核态**：每次启动构建/测试前，先检查 `manage_task(list)`、残留 `zxc-bootstrap --serve` 与孤儿 `zig`/`maker`/`partition-objects` 进程及多余 Git worktree，清干净后再启动；同一任务未退出不得重复派发或盲杀。
    2. **强制非驻留**：所有 `zig build`、`zxc` 与 `zxc-bootstrap` 命令必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`，防止无超时 `--serve` 守护进程泄漏。
    3. **新产物短探活再跑长链**：刚编出的新 `stage1` 先跑短限时单 manifest 冒烟探活（判定无死循环），再串接 `stage2`/`stage3`（三阶段构建 `NotificationTimeoutSeconds ≤ 300`）；严禁无硬超时保护运行 `lldb`、`sample`、`dtrace`、`xctrace` 等调试与采样命令（shell 硬超时 `≤ 30s` 且 `NotificationTimeoutSeconds ≤ 60`），禁止对 `-fstrip` 二进制运行 `sample` 或在 macOS 上无保护运行 `lldb --batch`（SIP/符号解析可干挂 30 分钟以上），定位问题优先使用最小日志探针或隔离 `zig test`。
    4. **后台长命令超时保护**：无本机看门狗托管的原始后台长命令必须设置超时提醒（`NotificationTimeoutSeconds ≤ 900`），提醒触发后核查活性并按需终止或补设一次性 `schedule` 复查；严禁无保护无限等待，且禁止直接执行含 `--listen=-` 的 `.zig-cache/args/*` 响应文件。
    5. **有界封装脚本与 macOS 链接防线**：构建/测试/冒烟经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>` 执行（内置拦截 `git worktree add`、全局 `flock` 编译串行锁、默认 12 GB 进程组 RSS OOM 看门狗与进程组回收）；`stage1` 冒烟用 `scripts/smoke_stage1.py`（`STAGE1_SMOKE=PASS`），Tier 1 分批验证用 `scripts/verify_tier1.py`（`TIER1_VERIFY=PASS`），规则检查用 `scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）；macOS Zig 0.17.1 下链接 `compiler` 的 `packages/test` 目标避开 `-Doptimize=Debug` / `-Dstrip=false` 链接 SEGV，改用 `-Doptimize=ReleaseSmall`（或 `ReleaseSafe` + `.strip = true`）。
- **性能验收**：文档、格式、命名及等价写法调整不做性能测试；实际开销变化只测受影响路径，并注明工具自身生成阶段与运行后端（不能将 seed 工具产物与自编译工具直接混比）。常规功能/整改波仅把守正确性与明显退化红线（严禁在非性能波内追逐 `< 1s` 差距或跨优化挡位如 `ReleaseFast` vs `ReleaseSmall` 的微调）。同时记录单阶段变化（墙钟与 CPU 波动容差各 1s）及相对固定可比基线的累计变化（累计退化 >3s 必须定位；固定基线不可重置）。冷构建墙钟未增或下降时允许 CPU 小幅增加；内存独立评估。
- **分层验收提速（尽可能快迭代：常规波快验 + 每 5 波里程碑全验）**：
    - **Tier 1 常规快迭代波（默认，目标验收 3–5 分钟）**：worker 退出前自跑 `zxc fmt --write` / `zxc lint` / `zig ast-check` 消除收口返工；收口必过 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）与 `git diff --check`；仅改动触及 `compiler`/`genz`/`core`/`lint` 时复用缓存增量编译 `stage1`（+ 30s 单 manifest 冒烟；必要时编 `stage2` 钉选新 `stage0`，跳过 `stage3`、8 清单 × 3 阶段对照、3 轮冷基准与 `stage0=""` 种子构建；纯 `cli`/`pkgs` 改动直接跳过 bootstrap 构建）；测试按改动包精准跑（均带 `-Dgenerated-partitions=4` 复用缓存：`compiler` `zig build test` / `cli` `zig build test` / `pkgs` `zig build`），严禁在 Tier 1 常规波内串行重跑全量 `packages/test` 矩阵（全量矩阵仅在 Tier 2 里程碑波执行），并跳过根 `zig build`、`cli ReleaseSmall`、0 分区 `test-verification` 与 3 个 Store 套件（除非改动触及 `<Store>` 运行时、公开 ABI 或 CLI 外部命令行为）。
    - **Tier 2 里程碑全验波（每 5 波一次，如 Wave 137 → 142 → 147，或涉及性能/分配器/Store 底座大改时触发）**：执行清缓存 3 阶段自编译（`stage1 == stage2 == stage3`）、8 清单 + `standard_abi` 逐字节对照、3 轮交错冷 `main` 基准及全部 10 项串行回归套件，并刷新固定 `stage2` 引导器。
- **构建产物与清理**：固定并复用实验与验收目录，不按次累积副本；阶段收口、磁盘不足或连续工作约 6 小时按[清理 Skill](skills/build-artifact-cleanup/SKILL.md)清理。使用中的引导器和固定基线逐行登记于 `.zig-cache/.cleanup-keep`，用完即删。

## 5. 代码规范

### 5.1 通用约定

- 硬约束优先；未规定风格对齐同目录仍在使用的成熟实现（参考 `CODEMAP.md` 如有），不顺手重构任务外旧代码，不改写既有外部契约。
- **文件命名**：仅 `labels/` 目录允许 PascalCase 文件名；其余源码统一小写 `snake_case`（`README.md`、`AGENTS.md` 等文档名除外）。
- **目录与测试**：按职责分形组织多层目录，避免单目录堆叠；测试用例统一放在各包与 `src/` 同级的 `tests/` 目录，不内嵌在源码中。

### 5.2 ZX 与 RX 规范

- **语言契约**：优先复用 TypeScript 既有语法、方法名与参数顺序，不破坏 ZX 的不可变语义、元组返回与所有权契约；用户直接写普通值，编译器处理借用与生命周期；自举期借用 Zig 表的适配仅由引导器注册，不进应用标准库。
- **排版宽度与忽略范围**：RX/ZX 默认 90 列换行；非空对象表达式、对象类型和 RX 属性对象一律垂直多行；格式化、检查和提交钩子跳过 `docs/` 下的 `.rx` 与 `.zx`。
- **数组与枚举**：≥2 元素的数组字面量（含 RX 属性数组）纵向多行、方括号独占行；枚举声明（含空/单成员）纵向每成员一行、闭括号另起行（`zxc fmt` 排版、`zxc lint` 检查）。
- **文件长度（lint 信号）**：`.zx` 建议 ≤180 行，180–240 行为内聚算法/状态机缓冲区间，`zxc lint` 默认硬上限 240 行（含空行与注释，`--max-lines` 可调，`0` 关闭）；**编译器与编译入口自身不做行数限制**。超限时按职责拆到同名目录，禁止机械切片、造转发层或删空行压缩排版；生成的 ZX 须修改源头。
- **控制流与表达式**：
    - `pipeline`：仅用于 ≥3 步（不含初值）的线性链，初值与每步单行且 ≤30 列（不含缩进与 `->`），不改变求值与短路顺序。
    - `condition` 列表：每项单行 ≤30 列（不含缩进、bullet 与逻辑前缀），最多 3 个逻辑子条件（含括号内）；长项拆为命名 `const condition`，禁止内联嵌套，保留短路与 guard 顺序。
    - 三元表达式：仅用于单行简单二选一，不嵌套三元、`match`、对象/数组构造或回调。
    - `match`：同一纯值等值分派用 `match value { Pattern => ... }`；不同主体或范围用条件式 `match`；单条件加默认分支优先用条件表达式。
    - `loop`：仅接收 `(初始状态, 规则)` 两参数，回调只声明状态参数；只读外层依赖经词法作用域可见，不得修改外层绑定、消耗外层 Task 或逃逸闭包。
- **类型、对象与常量**：
    - 可空对象字段统一写 `name?: T`（独立类型、数组和元组元素仍用 `T?`）。
    - 对象类型复用使用 `A & B`、`A.Pick("field")`、`A.Omit("field")`（限同职责契约）。
    - 对象同名属性使用简写 `{ test, abc }`（仍垂直多行）。
    - 有语义的常量集中于所属职责的 `const.zx` 导出，消费处直接导入（不抽取空值、0/1 起点或步长等结构值）。
- **模块引用与 RX 简化**：
    - `Type.from` 相对当前模块解析，省略前导 `./` 与 `.zx`（保留 `../`）。
    - `index.zx` 只做 barrel 再导出（`export { ... } from` / `export type` / `export *`），不放本地实现（`zxc lint` 检查）。
    - 调用已有函数时 ZX 直接导入，RX 用 `fn="模块.函数"`（优先匹配完整文件名）；禁止新增纯转发 ZX 模块。
    - RX 顺序编排中直接引用紧邻同层 `Call`、`Loop` 或 `Task.out` 输出时由 `zxc fmt` 省略 `in`；访问字段、跨步引用及分支/并行输入保留显式 `in`。

### 5.3 TypeScript / TSX 规范

仅作用于仓库自有 TS/TSX（不改变第三方、框架、数据库、序列化及公共协议字段/签名）：

1. 自有 callable 符号用 `camelCase`（无前导下划线）；普通内部变量用 `snake_case`；组件、页面、类型和类用 `PascalCase`。
2. 按逻辑切换适当留空行；用清晰命名表达意图，不写解释性注释与多余兜底。
3. 单文件单职责，新核心实体默认导出；90 行（普通文件）/ 120 行（组件）仅作膨胀参考，短 helper/handler 留在 owner 内，复杂时按同名目录收口；严守模型、组件与纯逻辑边界。
4. 类型使用 `Array<T>` 与 `unknown`，禁止 `any`（仅当第三方类型无法用 `unknown` 表达时允许局部最小例外）。
5. 内部受控新函数有 ≥3 个参数时收束为 `args` 并在首行解构；`import type` 置顶排序。
6. 忽略返回值直接写 `fn()`，禁止 `void fn()`；禁止 ECMAScript `#` 私有成员，非公开成员用 `private`，公开成员省略 `public`。
