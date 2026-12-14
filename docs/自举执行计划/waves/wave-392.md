# Wave 392: T-clean-2 消除 createAdapter 与 Context 源码字符串模板

**结论**：完成 `T-clean-2`，以结构化 `zx.ir.Program` 构造彻底替换 `<Provider context>` 实参包装、入口 `useContext` 默认值包装与 `createAdapter`（`initialState`/extra 字段、5 个 selector、9 个 CRUD reducer）的全部 ZX 源码字符串模板，物理删除 5 个模板生成 `.zx` 文件及 `__zx_adapter_entity`/`__zx_adapter_key` 伪标识符；全量验证与门禁通过。

- **Smoke**: `bin=12.97 MB`, `wall=8.41s`, `max_rss=279MB`（standalone `9.56s`/`279MB`/`12.97MB`）
- **Verify**: `Tier 1 12/12 PASS (405.1s)`, `test-state` 85/85, `runtime_e2e_test.ts` 21/21, 4 清单 `ownership=PASS (total=0)`, `unref 0f/0e (12482/12537)`, `test_repo_rules 26/26 OK`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **Track A（`<Provider context>` 实参包装）**：新增 [wrap_arg_ir.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/context/wrap_arg_ir.zx)（`RxBuildWrappedArgIr`），对接 `execution_facade` / [expression.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/expression.zig) / [flow_compile.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/flow_compile.zig) / [prepare.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/prepare.zig)，物理删除 `context/build_wrapped_arg.zx` 与 `context/escape_string.zx`。
- **Track B（入口 `useContext` 默认值包装）**：新增 [entry_wrapper_ir.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/context/entry_wrapper_ir.zx)（`RxBuildEntryWrapperIr`）与 [used_contexts.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/used_contexts.zx)，接入 [lower.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/lower.rx) 与 [state_hooks.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig)，物理删除 `state_hooks/build_entry_wrapper.zx`。
- **Track C（`createAdapter` 结构化 IR）**：新增 [adapter_ir/build.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/app_state/adapter_ir/build.zx) 等（`RxBuildAdapterIr`）直接构造 `initialState`/extra、5 个 selector 与 9 个 CRUD reducer 的已校验 `zx.ir.Program`（含 `buildFilterAndRebuild` 规范迭代与 [reducer_many.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/app_state/adapter_ir/reducer_many.zx) `__nh` 先置绑定防就地写竞态），物理删除 `app_state/synthesize_reducer.zx` 与 `app_state/synthesize_selector.zx`。
- **Diff**: 源码变更 `43 files changed, 3859 insertions(+), 874 deletions(-)`；生产 `.zig` `+350 -281` 净 `+69L`，单文件最大 `+47L`（`expression.zig`），`SEED_NET=+0`，`EFF_RX_ZX=+2316`。
