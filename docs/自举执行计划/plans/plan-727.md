# Plan 727 — `DX-98` + `DX-101` + `DX-99` + `DX-105`

## 目标与范围

合并四项正交纯 RX/ZX 编译器与代码生成整改任务（走 `--diagnosis-gate`，零改动生产 `.zig`，`PROD_ZIG = +0/-0`，零新增越界，零 `worktree`）：

1. **`DX-98`（对齐 `genz` `FixedArray.toArray()` 在 `state_active` 下的运行时列表布局表示并移除两处 `bufContains` 绕写）**：在 `packages/genz/src/analysis/expressions/system_op/{model,emit,fixed_array}.zx` 为 `SystemOpKind.FixedArrayToArray` 补齐 `state_active && selected[result_type]` 分支（物化 `Representation.StateType` 布局并通过 `state/list/head` 封装 `{ ptr, len, cap }` 与发布 `fields`，消除下游 `.slice(...)` 发射 `.view()` 撞上裸 `[]T` 的编译错误），在 `cz1_compact_codegen_test.zig` 补齐 `FixedArray.toArray().slice(...).includes(...)` 回归测试，并在 `w727-stage1` 引导后移除 `contains_owned_ref.zx` 与 `owned_ref/contains.zx` 的两处 `bufContains` 手写循环。
2. **`DX-101`（消除跨 `--cache-dir` 自编译时生成 `.d.zx` 缓存路径进入 `mod_<hash>` 引起的构建漂移）**：在 `packages/genz/src/analysis/names/functions.zx` 对外部函数（`ext.is_not_null`）改用稳定逻辑模块身份 `modules.identities[pos] ?? modules.specifiers[pos]`（并剥离任何 `/o/<32-hex>/` Zig 缓存目录前缀）替代含 `--cache-dir` 的物理 `.d.zx` 路径参与哈希，递增 `fingerprint/const.zx`（`v143 -> v144`），并以两个不同 `--cache-dir` 冷编 `w727-stage2` 与 `w727-stage3` 验证生成 `functions.zig`、`mod_<hash>` 与二进制 100% 逐字节一致。
3. **`DX-99`（消除 `rx/analysis/context` `<Provider>` 扫描中的高频 `copy(...)` 与无谓切片拷贝）**：将 `plan_cap_clones.zx` 与 `specialize_cap_layer.zx` 升级为对 `clones`/`memo_*` 原地 `mut` 更新（消除 `cap_step_call.zx` 每次可改写调用处的 4 次 `copy(...)`），将 `cap_step_call.zx` 出 `<Provider>` 作用域的 `copy(st.active.slice(...))` / `copy(st.active_refs.slice(...))` 改为原地 `.pop()` 截断，消除 `plan_cap_rewrite.zx` `pushSelectionCases` 的 `copy(args.frames)`，并在 `check_ref_call_safety.zx` 直接返回零拷贝借用子类型切片且使用栈 `FixedArray<u32, 64>` 快路径防小类型图堆分配。
4. **`DX-105`（收敛 `core/type_table` 共享子类型切片辅助，去重 `validate_copy.zx`、`contains_owned_ref.zx` 与 `has_type_param.zx` 平行遍历）**：在 `packages/core/src/type_table/` 新增并经 `index.zx` 导出 `childSlice`（统一处理 `Tuple`/`Object`/`TaggedUnion` 子类型切片提取）与 `isUnary`，重构 `validate_copy.zx`、`contains_owned_ref.zx` 与 `has_type_param.zx` 统一复用。

## 共享辅助函数与互斥 `--owns` 并发轨道（3 轨并行，`Model="Gemini Hydrogen (High)"`，`Workspace="inherit"`）

无跨轨共享新建辅助函数；三轨文件与目录边界严格互斥：

- [x] **轨 A（`DX-98` + `DX-101`）** — `--owns`: `packages/genz/src/analysis/expressions/system_op/`, `packages/genz/src/analysis/names/functions.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`, `packages/test/tests/midend/cz1_compact_codegen_test.zig`（以及 `w727-stage1` 完成后移除 `packages/genz/src/analysis/owned_ref/contains.zx` `bufContains`）
    - 修复 `system_op/{model,emit,fixed_array}.zx` `FixedArrayToArray` `StateType` 列表封装与 `fields` 发布；
    - 修复 `names/functions.zx` 外部 `.d.zx` 稳定逻辑模块身份与缓存路径前缀剥离，升级 `fingerprint/const.zx` 至 `zxc.zig.input.v144`；
    - 在 `cz1_compact_codegen_test.zig` 补齐 `FixedArray.toArray().slice(...).includes(...)` 编译+运行单测。
- [x] **轨 B（`DX-99`）** — `--owns`: `packages/compiler/src/rx/analysis/context/`
    - `plan_cap_clones.zx`、`specialize_cap_layer.zx`、`cap_step_call.zx`、`plan_cap_rewrite.zx` 原地 `mut` 化与无拷贝出栈截断；
    - `check_ref_call_safety.zx` 子类型切片零拷贝借用返回与 `FixedArray<u32, 64>` 栈热缓冲。
- [x] **轨 C（`DX-105`）** — `--owns`: `packages/core/src/type_table/`, `packages/compiler/src/zx/ownership/ir/contains_owned_ref.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/generics/has_type_param.zx`, `packages/compiler/src/zx/modules/monomorphize/validate_copy.zx`
    - 在 `packages/core/src/type_table/` 新增并导出 `childSlice`（及导出 `isUnary`），重构三处类型遍历复用（`contains_owned_ref.zx` 的 `bufContains` 在 `w727-stage1` 生成后与 `owned_ref/contains.zx` 同步移除）。

## 串行验证与收口清单（仅主控执行）

- [x] 根 `zig build`、`packages/compiler` `zig build test`、`packages/cli` `zig build test -j2`
- [x] `packages/test` 目标单测：`test-cz1`、`test-state`、`test-lg2`
- [x] 构建 `w727-stage1` → 移除 `contains_owned_ref.zx` 与 `owned_ref/contains.zx` 两处 `bufContains` → 以两个不同 `--cache-dir` 冷编 `w727-stage2` 与 `w727-stage3`，验证生成 `functions.zig`、`mod_<hash>` 与 `zxc-bootstrap` 100% 逐字节一致 + 空闲隔离 `scripts/smoke_stage1.py`
- [x] 更新 `.zig-cache/.cleanup-keep` 并以 `w727-stage3` 重编根 `zxc`、全仓 7 清单 `--report-unreferenced --workspace --fail-on-findings`（`unref == 0`）、`check_repo_rules.py --base HEAD --check-serve`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`
- [x] 更新 `docs/todos_self_hosted.md`（勾选 `[x] DX-98`、`[x] DX-99`、`[x] DX-101`、`[x] DX-105`）、`docs/自举执行计划/waves/wave-727.md` 与 `docs/自举执行计划/HANDOFF.md`，全量提交并推送 `origin/master`
