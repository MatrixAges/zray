# Plan 560: `DX-19` 降低开发者写高性能代码的心智负担（空数组双向推导、清零冗余判空、字段级逃逸分析与循环自动容量预留）

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-19`
> 前置：`Wave 559` (`bd1ccdc7c`) 已提交推送，当前固定 `stage0`：`.zig-cache/verification-tmp/w559-stage3/bin/zxc-bootstrap`（SHA-256 `1220fce4...`，`13.78 MB`，`smoke_stage1.py` 均值 `11.00s`）
> 门禁：`--diagnosis-gate`（纯编译器与 `genz` 第一性原理能力补强波，不迁 Zig 业务逻辑；必过 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...`、`REPO_RULES=PASS`、三阶段逐字节不动点 `w560-stage2 == w560-stage3`、空闲隔离连续 3 次 `smoke_stage1.py` 稳态 `<= 11.4s` / `<= 1200 MB`、`packages/cli` `ReleaseSafe`、`test-dx123`/`test-dx46`/`m5-arena-tests`/`test-ownership-contracts` 与核心回归全绿）。
> 策略：严格按 3 条互斥 `--owns` 并发轨由 `Gemini Helium (High)` 子代理并行实现，主控串行集成与验收（严禁子代理运行 `zig build`；所有新写 ZX/RX 源码必须兼容 `w559-stage3` 且全部使用 `snake_case` 内建属性）。

---

## 一、并行实施轨道（严格互斥 `--owns`，`Model="Gemini Helium (High)"`，`Workspace="inherit"`）

- [x] **Track A（`DX-19(1)` 编译器空数组 `[]` 双向类型推导与 `hints` 补全）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/iteration/**`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration/enter.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/model.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/objects/{enter,next}.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/hints/**`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/conditional.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/prepare.zx`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
    - 在 `IterationFrame` 新增可选 `initial_field_hints`、在 `Object` 帧新增 `field_hints`，经 `objects/enter.zx`（严格匹配 `initial_node == in.node` 隔离嵌套循环/子对象）和 `objects/next.zx` 按字段名向 `loop` 初始对象中的 `[]`（以及 `Map.empty()`/`Set.empty()`）注入期望类型（不新增 `type_table` 类型变量 `Kind`）；
    - 新增 `iteration/infer_initial.zx`，在 `iteration/enter.zx` 针对含裸空 `[]` 字段的 `loop` 初始对象执行两趟推导：
        - Pass A：从 `loop` 外部 `expected` 经 `return:`（`s => s`、`s => s.f`、`s => ({ k: s.f, ... })`）反向映射到 `f`；
        - Pass B：轻量只读预扫描 `next:` `StateBlock`（递归 `Branch`/`Switch`，追踪局部 `const` 注解/已推断 RHS），从 `s.f = s.f.push/append/appendAssumeCapacity(arg)...`、`s.f = s.f.concat/splice/appendSliceAssumeCapacity(arg)...` 与 `s.f = typed_list_expr` 推导 `f` 类型（Pass A 优先；Pass B 冲突类型或无类型整数字面量/匿名对象不强行收窄，维持原有清晰报错）；
    - 扩展 `expressions/hints/` 支持非空 `ExprKind.List`（探测首元素并按需 intern `Kind.List(elem)`）及 `string.bytes -> u8[]`，同步打通 `cond ? [] : [a, b]`、`match { a => [], _ => [a, b] }` 与 `s.chunks.push("...".bytes).value`；
    - 在 `dx123_diagnostics_test.zig` 补齐正反例测试（`loop` 有/无外部期望类型、`next:` 推导、`return:` 映射、嵌套循环、`cond ? [] : [a, b]`、`match`、`.bytes` 以及真正歧义场景仍报错）。

- [x] **Track B（`DX-19(2)` `genz` `collections/append` / `allocate` 零分配精炼 + 清理 `ast/builder/` 283 处冗余 `.concat` 判空）**
    - **OWNS**: `packages/genz/src/analysis/collections/append/{count,concat}.zx`, `packages/genz/src/analysis/growth/declarations/allocate.zx`, `packages/genz/src/ast/builder/**`, `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`
    - 在 `collections/append/count.zx` 将 `!in.source.push` 时的 `try std.math.add(usize, length, added)` 移入 `body`（使 `e.len == 0` 短路连溢出加法都完全跳过）；
    - 在 `collections/append/concat.zx` 核实全部调用方均在 `select.zx` `if (added == 0) ... else` 保护下后，移除重复的内层 `if (added != 0)` 分支；
    - 在 `growth/declarations/allocate.zx` 为 `mem.copy(buffer[0..items.len], items)` 补充 `if (items.len != 0)` 守卫（对齐 `reserve_buffer.zx:230-252`）；
    - 将 `packages/genz/src/ast/builder/` 13 个文件中 283 处冗余 `rhs.<col>.is_not_empty => acc.<col>.concat(rhs.<col>).value, _ => acc.<col>` 全部简化为直写 `acc.<col>.concat(rhs.<col>).value`（严格保留 `merge_fields.zx:35,45,56` 的 `Array.filled` 与整表空早退）；
    - 在 `dx46_capacity_exhaustiveness_test.zig` 补齐对应生成代码与零分配断言。

- [x] **Track C（`DX-19(3)` `genz` 对象/元组字面量字段级精准逃逸分析 + 已知长度单调 `loop` 自动容量预留）**
    - **OWNS**: `packages/genz/src/analysis/uniqueness/order/placement/**`, `packages/genz/src/analysis/iteration/fields/**`, `packages/genz/src/analysis/iteration/workflow/execute/{prepare_fields,parameters}.rx`, `packages/genz/src/analysis/collections/workflow/{prepare_operation.zx,rows.rx}`, `packages/test/tests/ownership/m5_arena_test.zig`
    - **字段级逃逸分析（严禁放宽 `placement_candidate.zx:53-60` 守卫）**：在 `placement_retained.zx`（可抽小辅助 `placement_fields.zx`）对满足严格同区域全字段投影条件（`!roots[row]`、全部直接与同区 `Reference` 消费边均为同区 `Field`/`TupleField` 投影、无整体传参/返回/跨区/再绑定/复合嵌套/解构）的 `Object`/`Tuple` 字面量启用 `field_only` 窄化传播，仅将被逃逸投影引用的字段成员标为 `retained`，避免同对象只读临时字段被连带踢出 scratch arena；
    - **循环自动容量预留**：在 `iteration/fields/capacity/{bound,append}.zx` 及 `prepare/plan.rx` / `prepare_fields.rx` 解除对 `borrowed.changed` 的强绑定，扩展支持 `s.i < s.n`（`s.n` 初始化为 `<slice>.length` 并经 `bounds/invariant.zx` 证明循环不变）、外层不可变切片 `s.i < xs.length` 及多累加器同频 `push`/`append`（严格限定无条件单次推进且上界由真实内存切片长度或安全静态常量界定，严禁对可能早退或大整数过滤循环盲目预分配防 OOM）；
    - 在 `m5_arena_test.zig` 补齐正反例测试（对象/元组字段级逃逸 + 嵌套 + 整对象逃逸/外部不透明参数安全负例，以及 `s.i < s.n` / 外层 `xs.length` / 多累加器自动预留 + 大上限条件过滤不 OOM + `FailingAllocator` 零泄漏）。

---

## 二、主控串行集成、全量验收与提交推送

- [x] **主控串行验收与提交**：子代理全部完成并立即清理后，主控跑 `zxc lint`、`zxc format --check`、`zig fmt`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`，构建三阶段不动点（`w560-stage2 == w560-stage3`），重建 `packages/cli`（`ReleaseSafe`），空闲隔离连续 3 次跑 `smoke_stage1.py`（稳态 `<= 11.4s` / `<= 1200 MB`，实测验证清理 283 处 `.concat` 判空后零回退），跑通 `test-dx123`、`test-dx46`、`m5-arena-tests`、`test-ownership-contracts`、`compiler`/`cli` 单测、Tier 1 核心套件、`check_repo_rules.py` 与 `unref_repo == 0f/0e`，勾选 `docs/todos_self_hosted.md` `DX-19` `[x]`，记录 `wave-560.md` 与 `HANDOFF.md`，提交 `feat(...)` 并推送。
