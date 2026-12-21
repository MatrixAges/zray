# Plan 561: `DX-20` 收敛空数组推导预扫描器架构债、消除静默截断并统一 `genz` 初始化与 `CapacityKind` 单一事实源

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-20`
> 前置：`Wave 560` (`c2309f697`) 已提交推送，当前固定 `stage0`：`.zig-cache/verification-tmp/w560-stage3/bin/zxc-bootstrap`（SHA-256 `a6402ec7...`，`13.80 MB`，`smoke_stage1.py` 均值 `10.94s`）
> 架构评估结论（`DX-20(1)`）：经实测评估在 `TypeState` 引入局部无逃逸空容器占位类型（方案 A），`expressions.types` 涉及 124 文件 / 146 处读取、`core/type_table/row` 涉及 99 处无守卫直接下标访问，且 `types/construct.zx` 通过 `delta_index` 去重导致事后回填 `field_types` 易破坏哈希共享并对 `smoke_stage1.py`（`10.94s` vs `12.0s` 红线）带来高回退风险；在当前无非循环调用侧刚需的前提下，采取**方案 B（深度收敛 `infer*` + 彻底消除全部静默步数截断 + 复用 `types/named.zx` + 补齐深层/大块正反例测试）**。
> 门禁：`--diagnosis-gate`（纯编译器与 `genz` 架构收敛与局部清理波，不迁 Zig 业务逻辑；必过 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...`、`REPO_RULES=PASS`、三阶段逐字节不动点 `w561-stage2 == w561-stage3`、空闲隔离连续 3 次 `smoke_stage1.py` 稳态 `<= 11.4s` / `<= 1200 MB`、`packages/cli` `ReleaseSafe`、`test-dx123`/`test-dx46`/`test-arena` ReleaseSafe/`test-ownership-contracts` 与核心回归全绿）。
> 策略：严格按 2 条互斥 `--owns` 并发轨由 `Gemini Helium (High)` 子代理并行实现，主控串行集成与验收（严禁子代理运行 `zig build`；所有新写 ZX/RX 源码均使用 `snake_case` 内建属性）。

---

## 一、并行实施轨道（严格互斥 `--owns`，`Model="Gemini Helium (High)"`，`Workspace="inherit"`）

- [x] **Track A（`DX-20(1)` + 编译器侧 `DX-20(2)`：收敛 `infer*` 预扫描器、清零静默截断、`Array.filled` 与残余 `empty_*` 清理 + 回归测试）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration/infer_initial.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration/infer/**`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration/enter.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/hints/{materialize,find_list}.zx`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
    - 复用 `packages/compiler/src/zx/analysis/analyzer/types/named.zx` 替换 `infer/annotation.zx:80-114` 的 35 行重复查表逻辑，并修复 `infer/annotation.zx:23-51` 的死 `failed` 标志；
    - 彻底消除所有静默任意截断上限（`step.zx:91` `cur.steps < 512` → `blocks.statements.length`；`step.zx:184,211,219` `frames.length < 32` / `sc.fs.length < 32` → `blocks.blocks.length`；`annotation.zx:29` `cur.steps < 32` → `in.state.types.context.source.nodes.length`；`unwrap_rhs.zx:20` `cur.steps < 4` → `in.source.tree.nodes.length`；`self_field.zx:18` `limit = 16` → `in.allow_prefix` 时取 `in.source.tree.nodes.length`，否则 `1`）；
    - 收敛单处使用的微碎片 helper（`model.zx`、`is_empty_call.zx`、`merge_hint.zx`、`unwrap_rhs.zx`、`self_field.zx`、`annotation.zx` 等）到更紧凑、清晰、无环且零 `no-barrel-bypass` 违规的模块结构中；
    - 将 `infer_initial.zx:100-113` 手工 `loop`/`push` 初始化统一改为 `Array.filled`（显式类型化 `const zero: u32 = 0` 避免无类型字面量落入 `u64`）；
    - 依托已固定的 `w560-stage3` 双向空数组推导，清零 `infer_initial.zx`、`infer/step.zx`、`hints/{materialize,find_list}.zx`、`iteration/enter.zx` 中残余的 `const empty_*` 声明；
    - 在 `packages/test/tests/ergonomics/dx123_diagnostics_test.zig` 补齐正反例回归测试（`next:` 超 32 支嵌套分支、超 512 条语句、深层 `.value`/成员链与深层列表注解均能精准推导不截断；冲突或无类型空数组仍报清晰显式诊断）。

- [x] **Track B（`genz` 侧 `DX-20(2)`：`field_only.zx` `Array.filled` 与 `CapacityKind` 单一事实源枚举）**
    - **OWNS**: `packages/genz/src/analysis/uniqueness/order/placement/field_only.zx`, `packages/genz/src/analysis/iteration/fields/model.zx`, `packages/genz/src/analysis/iteration/fields/capacity/bound.zx`, `packages/genz/src/analysis/iteration/fields/projection/capacity_length.zx`, `packages/genz/src/zx/expressions/evaluate.zig`, `packages/genz/src/zx/lower.zig`
    - 将 `packages/genz/src/analysis/uniqueness/order/placement/field_only.zx:42,158-159` 的 `.map(kind => false/max_u32).value` 及 `.map(child => max_u32).value` 统一改为 `Array.filled`；
    - 在 `packages/genz/src/analysis/iteration/fields/model.zx` 将 `capacity_slice_field`/`capacity_scalar_field`/`capacity_outer_length`（`u8`）升级为 `export enum CapacityKind { SliceField, ScalarField, OuterLength }`，并将 `Capacity.kind` 改为 `CapacityKind`；
    - 同步更新 `packages/genz/src/analysis/iteration/fields/capacity/bound.zx` 与 `packages/genz/src/analysis/iteration/fields/projection/capacity_length.zx` 使用 `CapacityKind`；
    - 在 `packages/genz/src/zx/lower.zig:96` 直接从 `generated_execution_genz_facade` 派生 `LoopCapacityKind`（零重复枚举、零整数强转），并在 `packages/genz/src/zx/expressions/evaluate.zig:140` 将硬编码 `src.kind == 2` 替换为 `src.kind == .OuterLength`。

---

## 二、主控串行集成、全量验收与提交推送

- [x] **主控串行验收与提交**：两个子代理全部完成后立即 `kill` 清理，主控依次运行 `zxc lint`、`zxc format --check`、`zig fmt --check`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`，构建三阶段逐字节不动点（`w561-stage2 == w561-stage3`），重建 `packages/cli`（`ReleaseSafe`），空闲隔离连续 3 次跑 `smoke_stage1.py`（稳态 `<= 11.4s` / `<= 1200 MB`），跑通 `test-dx123`、`test-dx46`、`test-arena`（`ReleaseSafe`）、`test-ownership-contracts`、`compiler`/`cli` 单测、Tier 1 核心套件、`doc_examples_drift_test.ts`、Python 单测、`check_repo_rules.py` 与 `unref_repo == 0f/0e`，勾选 `docs/todos_self_hosted.md` `DX-20` `[x]`，更新 `wave-561.md` 与 `HANDOFF.md`，提交 `feat(...)` 并推送。
