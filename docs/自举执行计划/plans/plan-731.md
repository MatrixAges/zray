# Plan 731 — `DX-97` + `DX-100` + `DX-128` 结构化导入收集、RX 校验与作用域 `ref` 单一事实源及 `.zxcir` State 类型解析

## 1. 目标与前置依赖核查

- **任务来源**：[docs/todos_self_hosted.md](../../todos_self_hosted.md)
    - `DX-97`（前置：无；零新公开语法、零新增生产 Zig）：从 `PureAstBundle` 结构化收集 `@import(...)` 模块名（含 `zxc_standard` 与原生模块），升级 `RenderCache` 至 `"rendered-v3"` 并透传至后端 `function_files`，彻底删除 `appendReferencedNativeImports` 与 `function_files/write.zx` 中的 `@import("` 字节文本扫描。
    - `DX-100`（前置：无；零新公开语法、零新增生产 Zig）：恢复 `validateSyntaxView` / `validateSource` / `rx/modules.zig` 的 `callInputTree` 校验（精确限定 `allow_void_fn` 仅豁免非 `<Loop>` 普通调用，严格拦截 `<Loop><Call ... /></Loop>` 缺失输入），用结构化 `effect_fn_ids` 替换 `check_ref_call_safety.zx` 的 `"::__zx_effects"` / `"::__zx_effects_tx"` 字符串后缀匹配（同步覆盖 `<Provider>` 克隆函数与 `History` 增量复用），并将 `mixed.zig` 中 `.zx` 入口重复的未覆盖 `scoped ref` 检查统一收敛至 `check_ref_call_safety.zx`。
    - `DX-128`（前置：无；零新公开语法、零新增生产 Zig）：打通 `*.state.zx` 对预编译 `.zxcir`（如 `std.zxcir` 中的 `"std:rand"` 等）的 `AppStateResolver.resolve`、签名预加载 `app_state_compiled_targets` 与 `collectAppStateAliases` 导出类型解析，消除启用 `std.zxcir` 时的 `unknown or unsupported type` 错误。
- **共享辅助归属清单（`AR-31`）**：
    - `PureAstBundle.collectImports`、`Rendered.referenced_imports`、`appendReferencedImports`、`RenderCache`（`"rendered-v3"`）与 `Cache.sourceStart` 唯一归属 **Track A**。
    - `validateTree(..., allow_void_fn)`、`callInputTree`、`State.effect_fn_ids` / `Retained.effect_fn_ids` 与 `cap_rewrite.checkZxEntry` 唯一归属 **Track B**。
    - `Options.app_state_compiled_targets`、`AppStateResolver.resolve` `.compiled` 分支与 `registry.collectAppStateAliases` `.compiled` 解析唯一归属 **Track C**。
- **生产 `.zig` 净行数预算**：删除 `appendReferencedNativeImports`、`PureAstBundle.referencesImport`、死代码 `Backend.search` 与 `mixed.zig` 重复三层循环，确保全仓生产 `.zig` 净变 `<= 0`。

## 2. 严格互斥并发轨道（3 轨 `Gemini Hydrogen (High)`，`Workspace="inherit"`）

### Track A — `DX-97`：结构化 `@import` 收集与 `"rendered-v3"` 生成缓存

- **`--owns`**：
    - `packages/genz/src/render.zig`
    - `packages/genz/src/zx/modules.zig`
    - `packages/genz/src/printer/selection/model.zx`
    - `packages/genz/src/printer/selection/render.rx`
    - `packages/genz/src/printer/selection/collect_deps.zx`
    - `packages/compiler/src/backends/zig/cache.zig`
    - `packages/compiler/src/backends/zig/ref_fn_support.zig`
    - `packages/compiler/src/backends/zig/ref_prog_emit.zig`
    - `packages/compiler/src/backends/zig/library.zig`
    - `packages/compiler/src/backends/zig/modules.zig`
    - `packages/compiler/src/backends/zig/function_files/model.zx`
    - `packages/compiler/src/backends/zig/function_files/write.zx`
- **待办清单**：
    - [x] 在 `PureAstBundle` / `PrinterSelection`（`collect_deps.zx`）结构化去重收集 `@import` 模块名与 `.call` 边并移除 `referencesImport`；将 `Rendered.uses_standard` 替换为 `referenced_imports: []const []const u8 = &.{}`（`takeSource` 同步释放，`TypeBundle.renderPreparedWith` 调 `takeSource` 防单测分配器泄漏）。
    - [x] 将 `RenderCache` 键升级为 `"rendered-v3"`，编码 `[4B calls_len][calls...][4B imports_len][imports...][source]`，同步更新 `Cache.sourceStart(data)` 与 `Cache.listEnd`。
    - [x] 在 `ref_fn_support.zig` 删除 `appendReferencedNativeImports`，新增结构化 `appendReferencedImports` 并替换 `library.zig`、`modules.zig`、`ref_prog_emit.zig` 调用点；顺带移除 `modules.zig` 无调用的 `Backend.search`。
    - [x] 经 `Sources.Columns` → `functionFilesFrom` → `function_files/{model,write}.zx` 透传 `referenced_imports: string[][]`，删除 `write.zx` 中全部 `@import("` 字节扫描逻辑。

### Track B — `DX-100`：恢复精确 `callInputTree` 校验、结构化 `effect_fn_ids` 与统一 `scoped ref` 检查

- **`--owns`**：
    - `packages/compiler/src/rx/schema.zig`
    - `packages/compiler/src/rx/root.zig`
    - `packages/compiler/src/rx/modules.zig`
    - `packages/compiler/src/rx/facade/model.zx`
    - `packages/compiler/src/rx/dependency_graph/reference/node_flow.zx`
    - `packages/compiler/src/rx/schema/call/input/missing.zx`
    - `packages/compiler/src/rx/schema/call/input/tree.zx`
    - `packages/compiler/src/rx/schema/tree/validate/model.zx`
    - `packages/compiler/src/rx/schema/tree/validate/validate.zx`
    - `packages/compiler/src/rx/analysis/context/cap_rewrite_model.zx`
    - `packages/compiler/src/rx/analysis/context/cap_step_call.zx`
    - `packages/compiler/src/rx/analysis/context/check_ref_call_safety.zx`
    - `packages/compiler/src/rx/analysis/project/history.zig`
    - `packages/compiler/src/rx/analysis/project/mixed.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/state.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/effect_hooks.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/reuse.zig`
    - `packages/compiler/tests/rx/flow_test.zig`
    - `packages/compiler/tests/rx/modules_test.zig`
- **待办清单**：
    - [x] 为 `call/input/missing.zx` 增加 `in_loop?: bool`（`node_flow.zx` 传入 `tag == Tag.Loop`），为 `call/input/tree.zx`、`tree/validate/{model,validate}.zx` 与 `rx_schema.validateTree` 增加 `allow_void_fn`；在 `rx/root.zig`（`validateSyntaxView` / `validateSource`）与 `rx/modules.zig` 恢复 `check_call_input`（传 `allow_void_fn = true`），使 `<Loop><Call ... /></Loop>` 缺失输入在语法/lint/模块解码阶段即被拦截，同时保持 `validate`/`validateView` 严格模式（`allow_void_fn = false`）。
    - [x] 在 `mixed/state.zig`（及 `history.Retained` / `mixed/reuse.zig` `finish`、`replay`、`relocateWindow`）维护结构化 `effect_fn_ids`，由 `effect_hooks.zig:compileEffectsFn` 注册并在 `state.appendClone` 传播至克隆函数；经 `cap_rewrite.zig` → `cap_rewrite_model.zx` → `cap_step_call.zx` 传入 `check_ref_call_safety.zx`，删除 `"::__zx_effects"` / `"::__zx_effects_tx"` 字符串后缀匹配。
    - [x] 删除 `mixed.zig` 中 `.zx` 入口重复的三层 `scoped ref` 检查循环，统一经 `cap_rewrite.checkZxEntry` 委托 `RxPlanCapRewrite` / `check_ref_call_safety.zx` 单一事实源校验。
    - [x] 在 `packages/compiler/tests/rx/{flow_test,modules_test}.zig` 增补 `<Loop><Call>` 缺失 `in` 负例与 `validateSyntaxView` / `validateModules` 回归单测。

### Track C — `DX-128`：`*.state.zx` 预编译 `.zxcir` 导出类型与枚举别名解析

- **`--owns`**：
    - `packages/compiler/src/zx/modules/project.zig`
    - `packages/compiler/src/rx/analysis/project.zig`
    - `packages/compiler/src/rx/analysis/store/registry.zig`
    - `packages/test/tests/state/app_state_test.zig`
    - `packages/test/tests/std_bundle/runtime_test.ts`
- **待办清单**：
    - [x] 在 `zx/modules/project.zig` 的 `Options` 新增 `app_state_compiled_targets: []const compiled.Target = &.{}`（从 `jsonStringify` 排除）并在 `analyzeSignatureEntries` 预加载合并至共享类型表与 `compiled_units.added`。
    - [x] 在 `rx/analysis/project.zig` 的 `AppStateResolver.resolve` 处理 `.compiled` 边（调用 `project_state.loadCompiled`），在 `Derivation.analyzeSignatures` 收集 `app_states` 的 `.compiled` 依赖目标，并在 `Derivation.stores` 将 `&self.signatures_data.?.libraries` 传入 `registry.loadSignaturesWithStates`。
    - [x] 在 `rx/analysis/store/registry.zig` 的 `collectAppStateAliases` 解析 `.compiled` 边导出类型表，生成合成 `source_row` 接入 `RxCollectAppStateAliases`。
    - [x] 在 `app_state_test.zig` 新增 `.zxcir` 预编译库类型/枚举导入单测，并在 `std_bundle/runtime_test.ts` 新增启用 `std.zxcir` 时 `*.state.zx` `import type { Pcg64 } from "std:rand"` 端到端回归测试。

## 3. 串联验证与交付

- [x] 主控串行运行 `packages/compiler` 构建与单测、根 `zig build`（刷新 `std.zxcir`）、`packages/cli` 单测、`test-rx-text`、`test-state`、`test-state-runtime`、`test-std-bundle`。
- [x] 单分区 `ReleaseSmall -Dgenerated-partitions=0` 三阶段冷自编译不动点校验（`stage2 == stage3` 逐字节一致，更新 `.zig-cache/.cleanup-keep` 固定 `stage0`）与空闲隔离 `smoke_stage1.py --profile release-small-mono`。
- [x] 运行 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --wave-gate --check-serve`，勾选 `todos_self_hosted.md`（`DX-97`、`DX-100`、`DX-128`），更新 `wave-731.md` 与 `HANDOFF.md`，全量提交并推送 `origin/master`。
