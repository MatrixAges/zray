# Plan 689 — `SR-2`: `createRef` Scoped Slots & RX Container `<Provider ref="...">` Monomorphization

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `SR-2` 与 [zx_scoped_ref_lifecycle_plan.md](../../zx_scoped_ref_lifecycle_plan.md) §2.2 / §3 `SR-2`（前置：`[x] SR-1`）。本计划不包含任何官网 `packages/website/` 变更，不在自举编译器或标准库 `.rx` 源码中使用 `<Provider ref="...">`（新 `stage0` 留待 `SR-3` 三阶段不动点统一晋升）。

## 并发轨道与严格互斥 `--owns` 边界（3 轨 `Gemini Helium (High)`，`Workspace="inherit"`）

### Track A — `createRef` 作用域级解析与 RX `<Provider ref>` Schema / AST

- `--owns`:
    - `packages/compiler/src/zx/frontend/parser/app_state/`
    - `packages/compiler/src/rx/schema/`
    - `packages/compiler/src/rx/steps.zig`
    - `packages/compiler/src/rx/analysis/app_state/`
    - `packages/compiler/src/rx/analysis/app_state.zig`
- 任务清单：
    - [x] 允许显式带 `<RefType>` 的纯作用域 `createRef<RefType>({ dispose })` 省略 `init`（无 `<RefType>` 且省略 `init` 仍报 `"createRef options require init"`，保持既有单测断言不变；`borrowed ref` 传 `{ dispose }` 仍由 `resolve_ref_item.zx` 拦截）。
    - [x] 在 `AppState.StateRef` 增补 `has_global_init: bool = false`、`init_arg_type: ?zx.ir.TypeId = null` 与 `scoped_init_program: ?zx.ir.Program = null` 元数据字段，承接纯作用域插槽与带参 `createRef({ init: (arg: T) => ..., dispose })`。
    - [x] 在 `rx/schema/tree/validate/spec.zx`、`rx/schema/attribute/role.zx` 与 `rx/steps.zig` 为 `<Provider>` 增补静态字符串属性 `"ref"`（与可选值属性 `"value"` / `"args"` 组合）。

### Track B — `genz` `$pctx` `ref` 证据槽读取、`ParallelTask` 分支隔离 `ref` 纯度与所有权微调

- `--owns`:
    - `packages/compiler/src/zx/ownership/runtime/execute/calls.zx`
    - `packages/compiler/src/zx/ir/canonical/`
    - `packages/genz/src/analysis/store/adapter/`
- 任务清单：
    - [x] 在 `packages/genz/src/analysis/store/adapter/{read_ref_slot_slots.zx,read_ref_slot.zx}` 支持 `pctx_local_slot_mask` 本地证据槽指针直读（零全局 `RootCell`、零 TLS、零堆装箱）。
    - [x] 在 `packages/compiler/src/zx/ir/canonical/{program_purity.zx,program_pure_check.rx,functions/analyze.zx,functions/conditional.rx}` 增加可选 `allowed_ext_ids?: u32[]`，使 `<Parallel>` 各 `<Task>` 内部独立开启的 `<Provider ref="...">`（含 `sync: false`）允许调用该隔离 `ref` 的原生 `init`/访问/`dispose` 函数，同时保持无隔离的 `sync: false` 并发调用严格阻断。
    - [x] 在 `packages/compiler/src/zx/ownership/runtime/execute/calls.zx` 精确收窄 `freeze_native_refs` 仅在返回借用型 `NativeReference` 时冻结实参，放行 `<Provider ref>` 子树内带 `setState` 且返回新 `owned ref` 的调用。

### Track C — `store` 0B 全局过滤 + RX `<Provider ref>` 单态化克隆、`$ctx` 所有权接管、`ProviderExit` LIFO 销毁与静态安全阻断（分 `C1 -> C2` 两步复用会话执行）

- `--owns`:
    - `packages/compiler/src/rx/analysis/store.zig`
    - `packages/compiler/src/rx/analysis/store/`
    - `packages/compiler/src/rx/analysis/state_hooks/`
    - `packages/compiler/src/rx/analysis/context/`
    - `packages/compiler/src/rx/analysis/project/`
    - `packages/compiler/src/rx/analysis/flow_compile.zig`
    - `packages/compiler/src/rx/analysis/module_compile.zig`
    - `packages/compiler/src/rx/analysis/program.zig`
- 任务清单：
    - [x] **Part C1**：在 `store/compile_ref_init.zig`、`store/ref_init_analyze.zig` 与 `store.zig` 区分全局单例 `createRef`、纯作用域 `createRef<RefType>({ dispose })` 与带参 `createRef({ init: (arg: T) => ..., dispose })`（后两者 `has_global_init = false`、不进入 `selectInitializers`，全局 `RootCell` 0 字节占用）；在 `project/prepare.zig`、`project/prepare/synthetic/*` 与 `context/resolve_ref_provider.zx` 完成 `<Provider ref="..." value?={...} args?={...}>` 属性互斥校验与目标 `StateRef` 解析。
    - [x] **Part C2**：在 `rx/analysis/context/`、`project/mixed/{cap_rewrite.zig,ahead.zig,state.zig,zx.zig}`、`project/flow.zig`、`flow_compile.zig`、`module_compile.zig` 与 `program.zig` 打通 `<Provider ref>` `$pctx` 证据传递单态化克隆、`value={$ctx.x}` 内联所有权接管、`args={...}` / 无参局部遮蔽 `init` 实例化、`ProviderExit` 确定性 LIFO `dispose` 调用、三条静态安全拦截（未覆盖作用域 `useRef`、`useEffect` 悬垂捕获、`<Parallel>` 外围非 `sync` 共享）及 `TestTier` `ProviderBinding` 指纹摘要。

## 主控集成与串行验证（Main Agent Only）

- [x] 增补 `SR-2` 编译期正/负向单测与 `TestTier` 指纹单测（`packages/test/tests/state/`），串行跑通 `packages/compiler` `zig build test`、`ReleaseSmall` `bootstrap-stage` + `smoke_stage1.py --profile release-small-part`、`ReleaseFast` `zxc` 同步、`packages/test`（`test-state`、`test-state-runtime`、`test-standard-bt9-test-tier`）、`format:zray:check` 与仓规审计，勾选 `[x] SR-2` 并提交推送。
