# Plan 734 — `AR-6` + `DX-143` (证明器与 `kit`) + `AR-25` + `AR-26`

## 1. 目标与前置依赖核查

- **任务来源**：[docs/todos_self_hosted.md](../../todos_self_hosted.md)
    - `AR-6`（`AlignedSlice` 下标不相交证明）：从 `uniqueness/function/prepare/build.rx` 透传借用 `control: Control` 至 `sites/model.zx` 与 `sites/classify.zx`，新增 `uniqueness/sites/disjoint_index.zx` 在 `access_path.zx` / `contested.zx` 实现同容器 `AlignedSlice[]` 不同常量字面量、精确无饱和偏移、同构步长同余与外围分支不等式守卫的不相交下标放行，并补齐 `m2a_system_memory_test.zig` 正反测试。
    - `DX-143`（第一阶段：前端分支不等式无符号窄化证明与 `kit` 清理；`std/bitset` 清理待晋升后衔接）：扩展 `ir/canonical/refinement/facts/`（`Facts`/`Mark` 可选边界列、`add_bound.zx`、`clear_bound.zx`）与 `compare.zx` 记录 `<`/`<=`/`>`/`>=` 无符号不等式上界，在 `scopes/update.zx` 对可变赋值失效绑定，新增 `unsigned_narrow_bound_ref.zx` 接入 `unsigned_narrow_{scalar,field}.zx`（并在 `unsigned_narrow_binary.zx` 补齐 `SatAdd`），清理 `packages/kit/src/` 可证 `integers.narrow*`/`.try_u*.or_zero`（不改由 `stage0` 编译的 `packages/std/`），补齐 `integer_widening_test.zig` 正反用例。
    - `AR-25` + `AR-26`（纯转发策略扩展与单 `<Call>` 假编排 RX 检查）：扩展 `lint/src/policy/micro_wrapper.zx` 覆盖单字段入参/结果、单层组合与仅改字段对象转发（保留既有及 `std` 适配器豁免）；新增 `rx_fake_orchestration` 在 `policy/rx_check.zx` 与 `cli/lint/policy/evaluate.zx` 识别无分支/循环/效应的单一 `<Call>` `.rx` 假编排输出非阻断 `hint[fake-rx]`（豁免 `<Module fn="..." />`、入口 `.entry.rx`/`.gateway.rx`/`entry.rx`/`main.rx`、`examples/` 及 `build` 目标），并在 `policy_test.ts` 补全正反回归。
- **共享辅助归属清单（`AR-31`）**：
    - `packages/genz/src/analysis/uniqueness/sites/disjoint_index.zx` 唯一归属 **Track A**。
    - `packages/compiler/src/zx/ir/canonical/refinement/facts/{add_bound,clear_bound}.zx` 与 `unsigned_narrow_bound_ref.zx` 唯一归属 **Track B**。
    - `packages/lint/src/policy/{const,micro_wrapper,zx_boundary,rx_check}.zx` 与 `packages/cli/src/cli/lint/policy/{const,evaluate}.zx` 唯一归属 **Track C**。
- **生产 `.zig` 净行数预算**：`PROD_ZIG: +0/-0`（零新增生产 `.zig` 代码，仅新增与更新 `.zx`/`.rx` 及测试文件）。

## 2. 严格互斥并发轨道（3 轨 `Gemini Hydrogen (High)`，`Workspace="inherit"`）

### Track A — `AR-6` (`AlignedSlice` 不相交下标证明)

- **`--owns`**：
    - `packages/genz/src/analysis/uniqueness/function/prepare/build.rx`
    - `packages/genz/src/analysis/uniqueness/function/prepare/mut_targets.zx`（从 `owned/mut_targets.zx` 迁入避免跨清单绕过）
    - `packages/genz/src/analysis/uniqueness/sites/model.zx`
    - `packages/genz/src/analysis/uniqueness/sites/classify.zx`
    - `packages/genz/src/analysis/uniqueness/sites/contested.zx`
    - `packages/genz/src/analysis/uniqueness/sites/access_path.zx`
    - `packages/genz/src/analysis/uniqueness/sites/step.zx`
    - `packages/genz/src/analysis/uniqueness/sites/disjoint_index.zx`（新建）
    - `packages/genz/src/analysis/uniqueness/function/levels/visit/resolve.zx`
    - `packages/test/tests/ergonomics/m2a_system_memory_test.zig`
- **待办清单**：
    - [x] 透传 `control: Control` 至 `sites/model.zx` 与 `sites/classify.zx`，新增 `disjoint_index.zx` 实现 4 条保守完备的不相交下标判定规则（去重字面量、非饱和偏移、同步长不同余数、公共外围分支不等式守卫）。
    - [x] 在 `access_path.zx` 与 `contested.zx` 接入不相交下标放行，限定 `step.zx` 仅对叶槽可写 `AlignedSlice` 转发索引步，在 `m2a_system_memory_test.zig` 补齐正反与运行验证测试。

### Track B — `DX-143` Part 1 (分支不等式无符号窄化证明与 `kit` 清理)

- **`--owns`**：
    - `packages/compiler/src/zx/ir/canonical/refinement/facts/{model,mark,restore,index}.zx`
    - `packages/compiler/src/zx/ir/canonical/refinement/facts/{add_bound,clear_bound}.zx`（新建）
    - `packages/compiler/src/zx/ir/canonical/refinement/compare.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/update.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/dispatch.zx`
    - `packages/compiler/src/zx/analysis/analyzer/statements/traversal/resume_mut_write.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_bound_ref.zx`（新建）
    - `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_{lookup,push,upper_bound,scalar,field,binary}.zx`
    - `packages/kit/src/`（仅清理本次新增证明可证的 `integers.narrow*`/`.try_u*.or_zero`，禁改 `packages/std/`）
    - `packages/test/tests/ergonomics/integer_widening_test.zig`
- **待办清单**：
    - [x] 在 `refinement/facts/` 与 `compare.zx` 落地无符号不等式边界记录与按当前长度裁剪回滚，并在 `scopes/update.zx` 与 `resume_mut_write.zx` 对写入符号失效绑定（`clear_bound.zx` 复用 `core/expression_table/child` 并严格 fail-closed 修复 `DX-145`）。
    - [x] 新增 `unsigned_narrow_bound_ref.zx` 接入 `unsigned_narrow_{scalar,field}.zx`（并在 `unsigned_narrow_binary.zx` / `lookup` / `push` / `upper_bound` 衔接），并在 `integer_widening_test.zig` 补全正反与深层失效回归用例（`kit`/`std/bitset` 待晋升 `stage0` 后清理）。

### Track C — `AR-25` (扩展 `micro_wrapper`) + `AR-26` (单 `<Call>` 假编排 RX 检查)

- **`--owns`**：
    - `packages/lint/src/policy/{const,micro_wrapper,zx_boundary,rx_check}.zx`
    - `packages/cli/src/cli/lint/policy/{const,evaluate}.zx`
    - `packages/test/tests/semantic_lint/{policy_test,barrel_test,comments_test,mp2_prefixes_lint_test}.ts`
- **待办清单**：
    - [x] 扩展 `micro_wrapper.zx` 覆盖单字段入参/结果、单层组合与仅改字段名对象转发，保留 `main.zx`/`entry.zx`/`packages/std` 及适配器豁免。
    - [x] 新增 `rx_fake_orchestration` 并在 `rx_check.zx` / `policy/evaluate.zx` 输出非阻断 `hint[fake-rx]`，同步修复 `policy_test.ts` 与相关语义测例。

## 3. 串联验证与交付

- [x] 主控串行完成 `packages/compiler` 单测（430/430）、根 `zig build`、`packages/cli` 单测与 `packages/test` 目标套件（`test-ergonomics`、`test-semantic-lint`、`test-ownership-contracts`、`test-kit-persistent`）。
- [x] 单分区 `ReleaseSmall -Dgenerated-partitions=0` 构建（`16.25 MB`）并空闲隔离 `smoke_stage1.py --profile release-small-mono`（`12.56s / 294MB PASS`）+ `--report-unreferenced`（`unref == 0`）。
- [x] 通过 `check_repo_rules.py` 与 `audit_wave.py --wave-gate`，更新 `todos_self_hosted.md`（勾选 `AR-6`、`DX-145` 并更新 `DX-143`/`AR-25`/`AR-26` 进展）与本计划，写 `wave-734.md` 与 `HANDOFF.md`，全量提交并推送 `origin/master`。
