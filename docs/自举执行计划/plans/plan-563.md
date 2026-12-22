# Plan 563 — 编译器/唯一性分析根因修复（`AR-4` / `DX-23(1)` + `TaggedUnion` 槽位流精度 + `TypeMerge`/`RX` 局部缺陷）

> **关联任务**：[todos_self_hosted.md](../../todos_self_hosted.md)（`AR-4` / `DX-23(1)`、`DX-22(1)` 局部、`DX-22(2)`、`AR-31` 独立编译器修复分轨原则）
> **动机**：在推进 `SH-0`+`SH-2` 纯 RX `genz` 驱动收敛 `facade/execution.rx` 时，实证命中 4 项编译器/唯一性分析真实缺陷：（1）`uniqueness/slots` 漏处理 `Kind.TaggedUnion` 且 `flow/body/step.zx` 漏处理 `ExpressionKind.UnionValue`，导致 `PendingState.<Variant>` / `Facade.Request.<Variant>` 投影触发 `offset == null -> every: true`，进而冲爆 `slot_held.zx:174` `max_edges = 8192` 并退化为 `out_held = []`，将 `ProgramContext`/`ActiveBody` 等只读切片误标为原地写冲突；（2）`loop_copy/find_subsequent_ref.zx` 仅按字节偏移扫描而忽视 `<If>`/`<Else>`/`<Switch><Case>` 互斥分支（`AR-4` / `DX-23(1)`）；（3）`merging/bisimulate_object.zx:124-126` 漏 `!isStructuralUnion` 守卫且 `match_recursive_object.zx:44` 仅匹配 `Kind.Object`；（4）`rx/analysis/inference/expr/eval_comp.rx:700-703` `ObjDone` 硬编码 `row: 0` 导致报错位置错报至全工程第 0 号赋值，以及 `known/register.zx:57-63` 缓存命中路径漏 `kind_optional` 解包。按 `AR-31` 原则先独立修复并晋升 `stage0`，再在后续计划恢复并收口 `SH-0`+`SH-2` 删 Zig 迁移。
> **门禁口径**：`--diagnosis-gate`（不混入删 Zig 迁移）+ 三阶段不动点（`w563-stage2 == w563-stage3`）+ 3 次连续空闲隔离 `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`）。

## 并发轨道与严格互斥 `--owns`

- [x] **Track A — `uniqueness` `Kind.TaggedUnion` 槽位布局、`UnionValue` 偏移映射与 `slot_held` 上限**
    - `--owns`：
        - `packages/genz/src/analysis/uniqueness/slots/{facts,layout,sum}.zx`
        - `packages/genz/src/analysis/uniqueness/{return_only_types,return_only_children}.zx`
        - `packages/genz/src/analysis/uniqueness/flow/body/{step,slot_held}.zx`
        - `packages/genz/src/analysis/uniqueness/order/order_expression.zx`
        - `packages/genz/src/analysis/uniqueness/function/levels/visit/resolve.zx`
        - `packages/genz/src/analysis/uniqueness/function/transfer/{empty_walk,terminal_step,qualify,peel_target}.zx`
        - `packages/genz/src/analysis/uniqueness/function/demand/trace_demand.zx`
        - `packages/genz/src/analysis/loop_copy/{resolve_slot_expr,step_slot}.zx`
    - 目标：为 `Kind.TaggedUnion` 补全按变体求和的 `counts`/`texts`/`offsets`/`members`（跳过无载荷 `child == 0` 单元变体）；在 `order_expression.zx` 将 `ExpressionKind.UnionValue` 标为 `Role.member` 并携带 `third = variant_index`；在 `flow/body/step.zx`、`levels/visit/resolve.zx`、`transfer/{empty_walk,terminal_step,peel_target}.zx`、`demand/trace_demand.zx`、`loop_copy/{resolve_slot_expr,step_slot}.zx` 按变体偏移精确映射 `ExpressionKind.UnionValue` 槽位；将 `slot_held.zx:174` `max_edges` 由 `8192` 提升至 `65536`。

- [x] **Track B — `AR-4` / `DX-23(1)`：`find_subsequent_ref` 控制流互斥分支过滤**
    - `--owns`：
        - `packages/genz/src/analysis/loop_copy/{find_subsequent_ref,subsequent_witness}.zx`（及必要时新增同目录小辅助 `.zx`）
    - 目标：基于 `control` 与 `expressions` 计算相对于 `op_expr_id` 互斥的兄弟分支表达式掩码（覆盖 `Control` `If`/`Else`/`Switch` 以及表达式级 `Conditional`/`Match`/`UnionMatch` 的其他互斥臂），在 `find_subsequent_ref.zx` 中过滤互斥分支表达式并将手写 `empty_bools` 循环改为 `Array.filled(count, false)`，根治跨 `<If>`/`<Else>`/`<Switch><Case>` 误导性 `"still live at line ..."` 见证。

- [x] **Track C — `TypeMerge` 结构化联合 + `RX` `ObjDone` 报错位置与 `known/register` 解包修复 + 回归测试**
    - `--owns`：
        - `packages/compiler/src/zx/analysis/semantic/merging/{bisimulate_object,match_recursive_object}.zx`
        - `packages/compiler/src/rx/analysis/inference/expr/eval_comp.rx`
        - `packages/compiler/src/rx/analysis/inference/known/register.zx`
        - `packages/test/tests/compiler/dx23_uniqueness_tagged_union_test.zig`（或在既有 `packages/test` 对应套件内新增回归用例，由主控确认注册）
    - 目标：
        1. `bisimulate_object.zx:124-126` 补 `!isStructuralUnion(in.source.labels[l_local])` 守卫，`match_recursive_object.zx:44` 支持匹配结构化 `TaggedUnion`；
        2. `eval_comp.rx:700-703` `ObjDone` 改用当前 `sync_spans` 对应真实 `Assignment` 行号（或直接绑定当前对象表达式 `SpanSite`），消除错误定位错报至第 0 号赋值；
        3. `known/register.zx:57-63` 补齐 `Action.Scan` 缓存命中时对 `kind_optional` 与 `remaining` 的解包，与 `step.zx:24-30` 对齐；
        4. 补齐最小回归测试覆盖 `TaggedUnion` 跨调用所有权无只读误报、`<If>`/`<Else>` 互斥分支不产生误导 `subsequent_ref` 见证、结构化联合跨模块合并及 `ObjDone` 报错行号定位。

## 验收步骤（主控串行执行）

- [x] 1. `stage0 -> w563-stage1 -> w563-stage2 -> w563-stage3` 清缓存三阶段自编译，确认 `w563-stage2 == w563-stage3` 逐字节一致。
- [x] 2. 连续 3 次完全空闲隔离 `smoke_stage1.py`（`--max-bin-mb 0.0 --max-wall-s 12.0 --max-rss-mb 1200.0`），确认稳态耗时 `<= 11.4s` 且 RSS `<= 1200 MB`。
- [x] 3. 重建 `packages/cli` `ReleaseSafe`，运行 compiler 单测、CLI 单测、`test-arena` `ReleaseSafe`、`test-verification`、`packages/test` 核心套件、新增回归测试、`doc_examples_drift_test.ts`、Python 单测、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .zig-cache/verification-tmp/w563-stage3/bin/zxc-bootstrap`。
- [x] 4. 固定 `w563-stage3` 至 `.cleanup-keep`、勾选 `AR-4`/`DX-23(1)` 与对应子项、写 `wave-563.md` 并更新 `HANDOFF.md`、提交 `fix(compiler,genz): ...` 并推送；随后立即恢复 `wip-plan-564-genz-pure-drivers` 在新 `stage0` 上收口 `SH-0`+`SH-2`。
