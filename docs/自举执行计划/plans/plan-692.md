# Plan 692 — `LG-1`: 极简泛型前端、具名多参/零参默认导出统一与 Barrel 生成器再导出

> 前置条件：`SR-1..4`（`d4c8a292f`，`w690-stage3` SHA-256 `334895dc…`）已提交推送且工作树干净。
> 范围红线：**严禁触碰 `packages/website/`**；`LG-3` 晋升新 `stage0` 前自举编译器与标准库源码不使用新泛型语法。

## 子阶段 1：具名多参/零参默认导出统一 + Barrel `Seq`/`Cursor` 生成器再导出（2 轨严格互斥并发）

- **轨道 1A（`LG-1 Named Default Signatures`，`Gemini Helium (XHigh)`）**
    - `--owns`: `packages/compiler/src/zx/frontend/parser/header/{model.zx,initial.zx,signature.zx,mut_signature.zx}`, `packages/compiler/src/zx/frontend/parser/program/header/initial.zx`, `packages/compiler/src/zx/analysis/analyzer/signature.rx`, `packages/compiler/src/zx/analysis/analyzer/signature/resolve_default.zx`, `packages/compiler/src/zx/analysis/analyzer/module/{collect_gen_imports.zx,prepare_external_one.zx}`, `packages/compiler/src/zx/modules/source_signature/{declarations.rx,default_mut.zx}`
    - [x] `header/model.zx`、`header/initial.zx`、`program/header/initial.zx` 增补 `is_named_default: bool`；`header/signature.zx` 对非 `(in: Input)` 的具名默认导出统一走 `mut_signature.zx`。
    - [x] `header/mut_signature.zx` 允许具名默认导出 0 参，并允许无 `mut` 具名默认导出返回 `Seq<T>` / `Cursor<Y, R?, N?>`（保持有 `mut` 生成器拒收）。
    - [x] `signature.rx` 与 `declarations.rx` 以 `default_return_type.is_not_zero` 分流；`resolve_default.zx` 与 `default_mut.zx` 支持 0 参 `scalar_void` 及生成器元素类型解析。
    - [x] `collect_gen_imports.zx` 及其调用点支持多参/零参/具名默认导出 `Seq` 生成器的真实参数名与子类型。

- **轨道 1B（`LG-1 Barrel Generator Re-Exports`，`Gemini Helium (XHigh)`）**
    - `--owns`: `packages/compiler/src/zx/modules/{project.zig,binding.zig}`, `packages/compiler/src/zx/modules/binding/{select.zx,model.zx,delivery/}`, `packages/compiler/src/zx/modules/project/execution/body.zig`, `packages/compiler/src/rx/analysis/project/mixed/{zx.zig,state.zig}`, `packages/compiler/src/rx/analysis/project/mixed/imports/`
    - [x] 纯 ZX 侧打通 `LoadFrame.export_generators` / `Unit.{generator_exports,signature_generator_exports}` / `Imported.generator_exports` 与 `binding/delivery/` 的 `export { default as foo } from "./foo"` 及 Barrel 具名/混合/二级 `Seq` 再导出，并把 `skip_cache` 扩展到含 `export_generators` 的模块。
    - [x] 泛化 `binding/delivery/cursor_methods.zx` 与混合 RX `zx.zig:565` 的 `Cursor.importMethods`，支持具名/重导出 `Cursor` 伴生方法 `$cursor_start#`/`$cursor_next#` 传播。
    - [x] 混合 RX 侧同步打通 `generator_exports` 与 `MixBatch` 再导出/导入。

- **子阶段 1 串行验收门禁**：
    - [x] 主控串行执行 `packages/compiler` `zig build test` 与 `packages/test` `zig build test-generators`。

## 子阶段 2：`Kind.TypeParam` + `Kind.TypeTemplate` + 泛型类型/函数头解析 + Format/Lint + 测试（3 轨严格互斥并发）

- 统一锁定字段名：`Program` `{ type_params: Span[], default_type_param_first: u64, default_type_param_count: u64 }`；`Declaration` 与 `PrivateFunction` `{ type_param_first: u64, type_param_count: u64 }`。
- **轨道 2A（`LG-1 TypeTable & Generic Parser`，`Gemini Helium (XHigh)`）**
    - `--owns`: `packages/core/src/type_table/`, `packages/core/interfaces/memory/`, `packages/genz/src/analysis/types/{layout.zx,definitions/construct_definitions.zx,abi/construct.zx,abi/dependencies.zx}`, `packages/compiler/src/rx/analysis/flow_compile.zig`, `packages/compiler/src/rx/analysis/state_hooks/ast_lower/build_listener_ast.zx`, `packages/compiler/src/zx/frontend/parse.zig`, `packages/compiler/src/zx/frontend/parser/{declarations,program,header,syntax}/`, `packages/compiler/src/zx/frontend/parser/program.rx`, `packages/compiler/src/zx/analysis/semantic/{types,entries,constructing,querying,normalizing,merging,extracting}/`
    - [x] 新增 `Kind.TypeParam`（17）与 `Kind.TypeTemplate`（18）及校验、`genz` 跳过逻辑。
    - [x] 新增共享 `<T1, ...>`（1..4 个标识符）解析辅助，接入类型声明（禁 `enum`/`capability`/`hook`/`extern "c"`）、具名默认导出函数（禁匿名泛型）、私有函数（禁 `extern "c"`），全链路透传至 `syntax`/`parse.zig`/`build_listener_ast.zx`。
- **轨道 2B（`LG-1 Generic Type Resolver & Instantiator`，`Gemini Helium (XHigh)`）**
    - `--owns`: `packages/compiler/src/zx/analysis/semantic/resolving/`, `packages/compiler/src/zx/analysis/analyzer/exports.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/{describe_type.zx,calls/dispatch.zx}`, `packages/compiler/src/zx/analysis/analyzer/signature/resolve_default.zx`, `packages/compiler/src/zx/analysis/analyzer/module/privates/resolve.zx`
    - [x] 支持 `Kind.TypeParam` 作用域解析、`PascalCase`/禁遮蔽/`unused-type-param` 检查、`Kind.TypeTemplate` 驻留与跨模块导出。
    - [x] 支持 `NodeKind.Application` 用户自定义泛型实例化（`Operation.Instantiate` + `instantiate_template.zx`，`TaggedUnion` 确定性规范名、循环阻断），更新 `describe_type.zx` 与调用点 `<...>` 诊断文案，在 `LG-2` 前对泛型函数体报清晰提示。
- **轨道 2C（`LG-1 Format, Lint & Tests`，`Gemini Helium (XHigh)`）**
    - `--owns`: `packages/lint/src/syntax/style/{header.zx,expression.zx}`, `packages/lint/src/layout/`（仅按需）, `packages/test/tests/generators/`, `packages/test/tests/formatting/zx/`, `packages/test/tests/semantic_lint/lg1_generics_lint_test.ts`, `packages/test/build/semantic_lint.zig`, `packages/test/tests/generics/lg1_test.zig`, `packages/test/build.zig`
    - [x] `zxc lint` 检查类型参数 `PascalCase`、`unused-type-param` 与调用点 `<...>`；按需补齐 `zxc format` 排版。
    - [x] 新增 `test-lg1`、`lg1_generics_lint_test.ts` 与格式化幂等测试（覆盖泛型类型、多参/零参具名默认导出、纯 ZX 与混合 RX Barrel `Seq`/`Cursor` 再导出及负例）。

## 主控串行验收与收口

- [x] 终止已完成子代理，使用 `w690-stage3` 重建根 `ReleaseFast` `zxc` 并同步到 `packages/cli/zig-out/bin/zxc`。
- [x] 串行跑通 `packages/compiler` `zig build test` 与 `packages/test` `test-lg1 test-generators test-zx-import-order test-semantic-lint test-shortcut-lint test-state test-rx-inference` 及 zx 格式化测试。
- [x] 通过 `format:zray:check`、`audit_wave.py --wave-gate --check-serve`、`check_repo_rules.py`、`git diff --check` 且 `packages/website/` 无改动。
- [x] 勾选 `[x] LG-1`，写入 `wave-692.md`、更新 `HANDOFF.md`，提交推送并交回规划 `LG-2`。
