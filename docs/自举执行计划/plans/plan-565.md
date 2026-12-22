# Plan 565：`genz` 零拷贝代码生成底座完善（`ZC-1..4` + `DX-25`）与 `stage0` 晋升

- **对应清单**：[todos_self_hosted.md](../../todos_self_hosted.md) 置顶项 `ZC-1`、`ZC-2`、`ZC-3`、`ZC-4`（含 `DX-25`）
- **基线 `stage0`**：`.zig-cache/verification-tmp/w563-stage3/bin/zxc-bootstrap`（`13.81 MB`，空闲隔离 `smoke_stage1.py` 均值 `10.34s`，峰值 RSS `450–458 MB`，`06b_funcs_done = 1.84s`）
- **核心约束**：零新公开语法、零 `RawCode`、零 runtime、严守单所有权/栈生命周期/异常回退安全；先小范围试点实测生成 Zig 与等价性，再通过 `ReleaseSmall` 三阶段逐字节不动点（`stage2 == stage3`）与空闲隔离 `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`）晋升新 `stage0`。

---

## 待办清单

- [x] **Round 1 轨 1A（`ZC-1`：只读单字段/联合变体投影免整表 `fromSlice(..., 0)` 转换）**
    - `--owns`：`packages/genz/src/analysis/access/projection/`、`packages/genz/src/analysis/expressions/read/`、`packages/genz/src/analysis/access/reference.zx`、`packages/genz/src/analysis/expressions/evaluate/read_request.zx`、`packages/genz/src/analysis/expressions/evaluate/regular.zx`、`packages/genz/src/analysis/tasks/parallel/execute/run.rx`（仅 1255 行 `read_request` 传参）、`packages/genz/src/analysis/expressions/tagged_union/`、`packages/test/tests/ownership/zc1_projection_test.zig`
    - 改动要点：
        1. 将 `references` 状态符号信息透传至 `read_request` / `projection.path`，使 `access/projection/route.zx` 将未入 `state_symbols` 且非 `thread_input` 的原始 `ExpressionKind.Reference`（含 `UnionMatch` 变体捕获 `|chunk|` 与非状态 `val_*` 参数/局部变量）识别为 `Route.Anchor`（绝不把已在 `state_symbols` 的 `sta_*` 标为 raw，保全 `Result.Direct` 零转换路径）。
        2. 在 `expressions/read/path.zx` / `reference.zx` 与 `access/reference.zx` 对原始锚点引用执行直接引用（跳过整表 `convertStateValue(..., StateValueMode.Value)`），沿 `emitFieldPath` 直达目标叶子字段，再由 `publish_member.zx` / `list.zx`（`raw: true`）仅在目标叶子需要时局部转换（读标量/`.length`/`[i]` 零 `fromSlice`、零 `state_reference_*`）。
        3. 取消 `access/projection/raw.zx:26-28` 在 `loop_fields` 存在时对全循环体一刀切关闭 `rawProjection` 的限制，改为仅对确实属于 `loop_fields` 拆分符号的锚点关闭，确保 `loop(...)` 内只读外部记录（如 `in.program.*`、`chunk.*`）继续走直接投影。
        4. 核查 `expressions/tagged_union/{start,resume}.zx` 对只读联合 subject 透传 `allow_pointer`，并在 `zc1_projection_test.zig` 锁定生成 Zig 零 `state_reference_*`、零兄弟字段 `.fromSlice(..., 0)` 及 `loop(...)` 内投影测试。

- [x] **Round 1 轨 1B（`ZC-3` 第一部分：消除 `callThread` 死 `const operand_N = (in).*; _ = operand_N;` 与尾分支原地更新透传）**
    - `--owns`：`packages/genz/src/analysis/tasks/parallel/execute/object_source.zx`、`packages/genz/src/analysis/object_update/`、`packages/genz/src/analysis/expressions/aggregate/execute/lower_object.zx`、`packages/genz/src/analysis/aggregate/operands/filter_trivial.zx`、`packages/genz/src/analysis/statements/emit/`、`packages/genz/src/zx/expressions/evaluate.zig`、`packages/test/tests/ownership/zc3_call_thread_test.zig`
    - 改动要点：
        1. 修复 `object_source.zx:38-46` 在 `thread_return` 时盲目跳过 `filterTrivial` 导致展开根 `Reference(0)`（`in`）与未改 `in.<field>` 被提前物化为 `const operand_N = (in).*;` 后又被 `retire_operands.zx` 丢弃的问题；同时严格保留被修改字段 RHS 在任何 `in.<field> = ...` 写入前求值（防 WAR 读写冒险与可失败表达式回退安全）。
        2. 扩展 `statements/emit/thread_plan.zx`、`thread_return.zx` 与 `zx/expressions/evaluate.zig` 将 `thread_return` 沿尾位置 `Scope` / `If` / `Match` 分支向下透传（条件表达式、对象字段 RHS 与非尾调用入参保持关闭），消除条件分支返回 `{ ...in, a: 1 }` 退化为 `var updated = in.*; in.* = updated;`。
        3. 在 `zc3_call_thread_test.zig` 编写试点测试覆盖：大结构部分更新零 `const operand_ = (in).*` / 零 `var updated_ = (in).*`、字段互换 WAR 安全、尾分支原地更新与异常回退等价性。

- [x] **Round 1 轨 1C（`DX-25` 死局部常量修复 + `ZC-4` 独占列表元素容量保留）**
    - `--owns`：`packages/genz/src/analysis/iteration/assignment/`、`packages/genz/src/analysis/aggregate/execute/publish_operand.zx`、`packages/genz/src/analysis/collections/update/write.zx`、`packages/genz/src/analysis/state/{select.rx,element_storage.zx,shared.zx,fresh.zx,frozen.zx,roots.zx}`、`packages/genz/src/analysis/state/elements/stored.zx`、`packages/genz/src/analysis/state/list/construct.zx`、`packages/test/tests/ownership/zc4_dx25_test.zig`
    - 改动要点：
        1. `DX-25`：修复 `iteration/assignment/needs_split.zx`（空结构 `second == 0` 返回 `false`）与 `build.rx`（`collect` 零写入时不发射无用 `snapshot`）；修复 `aggregate/execute/publish_operand.zx`（与 `state/conversion/emit/bind_operand.zx` 一致，安全跳过已为标识符的冗余 `const operand_N = operand_M;` 别名或避免无引用发射）及 `collections/update/write.zx` 对未使用绑定值的处理，复现并锁死 `AuxiliaryTable[]` 循环更新零 `error: unused local constant`。
        2. `ZC-4`：扩展 `state/fresh.zx` 与 `state/shared.zx` 识别独占所有权新值（不止直接 `Object` 字面量，还包括新鲜返回 `Call`、新鲜条件分支、`ListOperation.Pop` 独占取出），避免独占元素被误推入共享 `roots` 装箱；联动 `state/frozen.zx`、`element_storage.zx` 与 `elements/stored.zx`，对可证明非可见且独占的内部列表元素保留 `State` 切片容量（`owned: true` / 保留 `cap`，仅共享/别名/可见元素维持 `cap = 0` CoW），在 `zc4_dx25_test.zig` 锁死独占元素不触发二次方 `Allocator.dupe` 与别名安全 CoW 反例。

- [x] **Round 1 试点验收（主控串行）**
    - 在 `packages/test/build.zig` 注册 `test-zc-zero-copy`（挂入 `test-ownership`）。
    - 编译 Round 1 `stage1` 并运行 `test-zc-zero-copy` + `test-ownership` + `compiler` 既有测试，逐项检查生成 Zig 确认 `ZC-1`、`ZC-3(1)`、`ZC-4`、`DX-25` 试点全部达标。

- [x] **Round 2 轨 2A（`ZC-2`：只读大上下文字段按 `*const` 指针借用 + `loop` 只读外部输入指针捕获）**
    - `--owns`：`packages/genz/src/analysis/state/borrowing/`、`packages/genz/src/analysis/types/shared/`、`packages/genz/src/analysis/types/state/`、`packages/genz/src/analysis/construction/`、`packages/genz/src/analysis/iteration/workflow/execute/{request_initial.rx,initial_value.rx}`、`packages/genz/src/analysis/iteration/fields/`、`packages/test/tests/ownership/zc2_borrowing_test.zig`
    - 改动要点：
        1. 解除 `state/borrowing/collect.zx:138-207` 的全函数 `repeated` 误毒化（按实际嵌套循环/并发表达式而非整函数是否存在循环判定）与 `select.zx:128` / `select_fixpoint.zx:119` 的 `counts[index] == 1` 硬限，对确认不逃逸（严守 `output_types` / `stores` / 容器 / `Iteration` init&result / `Scope` 逃逸闭合）且只读的大复合结构（如多处构造/透传的只读上下文字段 `ProgramContext`/`ActiveBody`）启用 `*const` 借用透传，严防跨帧悬空指针与 `state_plan.keys` 指纹漂移。
        2. 为 `loop(...)` 捕获外层只读 `in`（及已借用只读别名）透传 `allow_pointer` / 指针引用，消除 `const operand = in.*;` 整块值拷贝。
        3. 在 `zc2_borrowing_test.zig` 补齐正例（多点构造+含循环函数的只读大上下文透传、循环只读捕获零 `in.*`）与逃逸反例（返回/入列表/入循环状态/被修改的结构绝不借用悬空栈槽）。

- [x] **Round 2 轨 2B（`ZC-3` 第二部分：跨子调用传递 `callThread` 与独占线性状态原地转发）**
    - `--owns`：`packages/genz/src/analysis/references/thread.zx`、`packages/genz/src/analysis/module/workflow/execute/thread_needed.zx`、`packages/genz/src/zx/references.zig`、`packages/genz/src/zx/modules.zig`、`packages/genz/src/analysis/invocation/execution/`、`packages/genz/src/analysis/value/call/`、`packages/genz/src/analysis/iteration/workflow/execute/{thread_callee.zx,thread_emit.zx}`、`packages/test/tests/ownership/zc3_call_thread_test.zig`
    - 改动要点：
        1. 在 `references/thread.zx` 加入有界不动点传递：从 `<Loop>` 直接步进目标出发，沿 `Scope` / `If` / `Match` / 尾调用 `Call` 向下传递标记同类型 `State -> State` 子分发函数及独占单所有权局部状态更新目标。
        2. 在 `invocation/execution/` 与 `value/call/` 识别处于 `thread_state`（或独占线性覆盖位置）且目标支持 `callThread` 的子调用，直接发射 `Variant.Thread`（`try callee.callThread(allocator, in, scratch)`，严防 `&in` 双重指针），尾调用直接 `return;` 零整块拷贝。
        3. 严守别名安全（无其他活跃引用借用原状态）与异常回退安全（调用方捕获错误并恢复旧状态时不原地改写），在 `zc3_call_thread_test.zig` 补齐三级分发零 `callValue`、别名反例与异常回退测试。

- [x] **Round 3 精准收口（A/B 实测纠偏：消除非嵌套调用入参 `state_reference_` / `fromSlice` 膨胀与非 `callThread` 函数误禁内联）**
    - A/B 实测证据：`w563-stage3` `10.35s / 443 MB / 13.81 MB`、`w565-stage1` `10.49s / 450 MB / 13.83 MB`、`w565-stage3` `11.60s / 423 MB / 14.63 MB`；对比生成 Zig 发现（1）`borrowing/collect.zx` + `select.zx` 对未被嵌套进其他结构的临时多点调用入参也标 `borrowed=true`，导致 `state_reference_` 从 `1,837` 暴涨至 `41,062`、`.fromSlice(` 从 `23,921` 暴涨至 `42,891`（因 `helper_eligible` 拒绝 `referenced` 节点导致每处展开 60+ 字段内联转换）；（2）`inline/plan.zx` 的 `!same_state_object` 误禁了 ~170 个非 `callThread` 普通 `State -> State` 辅助函数的 IR 内联。
    - 轨 3A（`--owns`：`packages/genz/src/analysis/state/borrowing/`、`packages/test/tests/ownership/zc2_borrowing_test.zig`）：在 `borrowing/collect.zx` 计算 `embedded: bool[]`（被 `Kind.Object`/`Tuple`/`Union`/`Optional` 字段引用的类型）并区分单点（`1`）、多点非循环（`2`）与含 `Transform`/`Task`/`Parallel` 的重复构造（`3`）；在 `select.zx`/`select_fixpoint.zx` 仅对单点受管结构（`counts == 1 && nested`）或**实际被嵌套进其他复合结构的只读大结构**（`(counts == 1 || counts == 2) && embedded`）启用 `borrowed = true`（`callValue`/`call` 已直接按 `*const` 传顶层调用入参，禁止为非嵌套临时入参提升 `state_reference_` 与炸毁 `zx.convert` 共享辅助）；同步更新 `zc2_borrowing_test.zig` 覆盖嵌套多点借用正例与非嵌套多点不膨胀反例。
    - 轨 3B（`--owns`：`packages/genz/src/analysis/inline/`）：在 `inline/prepare.rx` 复用 `../references/thread` 计算真实 `callThread` 候选集合 `threaded: bool[]` 并传入 `inline/plan.zx`，将 `!same_state_object` 收窄为 `!in.threaded[index]`，精准保护真实 `callThread` 链路且完全保留其余 ~170 个普通 `State -> State` 辅助函数的 IR 内联。

- [x] **全量验证、三阶段逐字节不动点、`stage0` 晋升与提交推送**
    - 清理临时中间缓存，执行 `ReleaseSmall`（`-Dgenerated-partitions=4`）冷态三阶段自编译 `w565-stage1 -> w565-stage2 -> w565-stage3`，核对 `shasum -a 256` 确认 `stage2 == stage3` 逐字节一致。
    - 空闲隔离连续 3 次运行 `smoke_stage1.py`（`--max-bin-mb 0.0 --max-wall-s 12.0 --max-rss-mb 1200.0`，不加 `--allow-perf-regression`），核对实测耗时、峰值 RSS 与 `06b_funcs_done`。
    - 使用 `w565-stage3` 重建 `pkgs` 与 `cli`，跑通 `test-zc-zero-copy`、`test-ownership`、`compiler` / `cli` 核心测试、`test-arena`（`ReleaseSafe`）、`test-verification`、`doc_examples_drift_test.ts`、Python 规则单测、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`。
    - 固定新 `stage0`（`.zig-cache/verification-tmp/.cleanup-keep`），清理中间阶段目录，勾选 `docs/todos_self_hosted.md` 中 `ZC-1..4` 与 `DX-25`，归档精简 `wave-565.md` 并更新 `HANDOFF.md`，提交推送并确认工作树干净。
