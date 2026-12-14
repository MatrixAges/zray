# Wave 387: S3a `export declare ref` 声明解析、语义校验与 State 禁存门禁

**结论**：实现 `export declare ref Name { ownership, dispose, sync }` 从原生接口词法/语法解析、语义类型构造、`owned` 构造输出放行到 `State` 切片/实体适配器禁存校验的全链路纯自举 `.zx`/`.rx` 支持（生产 `.zig` 零改动），通过 `smoke_stage1.py`、4 清单 `ownership total=0`、Tier 1（12/12）与 `test-state`/`test-state-runtime`/`test-native-*` 回归；`[ ] S3` 待下波 `S3b`（`createRef`/`useRef` 运行时 + 宿主注入 `borrowed` ref + `opaque` 退役）收口后勾选。

- **Smoke**: `bin=12.74 MB`, `wall=8.14s`（复测 `8.56s`）, `max_rss=276MB`
- **Verify**: `Tier 1 12/12 PASS (226.0s)`, `test-state` + `test-state-runtime`（17/17）+ `test-native-declarations` + `test-native-link` + `test-native-packages`（4/4）+ `test-native-aliases`（10/10）+ `test-native-generation`（1/1）全过, 4 清单 `ownership total=0`, `unref 0f/0e (12424/12479)`

## 核心改动

- **`export declare ref` 前端解析**：在 `packages/compiler/src/zx/frontend/parser/native/` 新增 `ref.zx`、`ref/field.zx`、`ref/value.zx` 与 `Phase.Ref*` 状态机，解析 `ownership`（`owned`/`borrowed`）、`dispose` 与可选 `sync`，校验缺失/重复/未知字段与 `owned`/`borrowed` 合约，并向类型声明树合成 `TypeKind.Named`（`count: 1`）供语义解析消费。
- **语义解析、`dispose` 合约与 `owned` 构造输出放行**：更新 `open_declaration.zx` 将 `owned`/`borrowed` 解析为 `Kind.NativeReference`（`first: 1/0`）；新增 `interface/owned_refs.zx`、`interface/refs.zx` 与 `signatures/has_unowned_ref.zx`，校验 `owned` `ref` 的 `dispose` 必为单参、无 `throws`、无 `io`/`process` 的顶层 `void` 函数；更新 `signatures/check.zx` 与 `ir/canonical/validation/external/{capabilities,has_borrowed_native}.zx` 放行 `owned` `ref` 构造结果并保留 `borrowed`/`opaque` 无宿主引用入参的拒绝。
- **禁止 `State` 存储 `ref` 句柄与回归测试**：更新 `rx/analysis/app_state/{resolve_slices,build_adapter}.zx`（复用 `sliceObjectIssue` 与 `semantic/querying/contains`）在 `createState` 与 `createAdapter` 中拒绝 `Kind.NativeReference`；新增 `packages/test/tests/state/ref_declaration_test.zig` 覆盖 `owned`/`borrowed` 正例、字段/合约拒绝、`dispose` 校验与 `State` 禁存。
- **Diff**：生产 `.zig` `0` 改动；编译器新增 7 个纯 `.zx`（`ref.zx`, `ref/field.zx`, `ref/value.zx`, `interface/owned_refs.zx`, `interface/refs.zx`, `signatures/has_unowned_ref.zx`, `external/has_borrowed_native.zx`）并更新 26 个 `.zx`/`.rx`；测试新增 `ref_declaration_test.zig` 并更新 `tests/state/root.zig`。
