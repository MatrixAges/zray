# Wave 692 — `LG-1`: 极简泛型前端、具名多参/零参默认导出与 Barrel 生成器再导出

- **结论**：按 [plan-692.md](../plans/plan-692.md) 落地 `Kind.TypeParam`/`Kind.TypeTemplate`、泛型类型/函数头解析与类型模板实例化、非 `mut` 具名多参/零参默认导出、纯 ZX 与混合 RX Barrel `Seq`/`Cursor` 生成器再导出，以及 `zxc lint`/`format` 检查与端到端测试（零触碰 `packages/website/`，自举源码未使用新泛型语法）。
- **Metrics**：`compiler test=PASS (36s)` | `test-lg1=4/4 PASS` | `test-generators=29/29 PASS` | `test-state=149/149 PASS` | `test-zx-import-order=141/141 CLI + lib + rt PASS` | `test-semantic-lint=PASS (lg1=3/3)` | `test-shortcut-lint=PASS` | `test-rx-inference=PASS` | `AUDIT=PASS (EFF_RX_ZX=+2242, PROD_ZIG=+201/-27 NET=+174, SEED_NET=+0)` | `REPO_RULES=PASS`
- **核心改动**：
    - `packages/core/src/type_table/` 与 `packages/genz/src/analysis/types/`：新增 `Kind.TypeParam` (17) / `Kind.TypeTemplate` (18) 及校验/跳过逻辑。
    - `packages/compiler/src/zx/{frontend/parser,analysis/semantic/resolving,analysis/analyzer}/`：共享 `<T1..T4>` 解析、具名默认导出多参/零参及 `Seq`/`Cursor` 绑定（含 `check_module.zx` 多参 `bindDefaultParams`）、`TypeParam` `PascalCase`/禁遮蔽/`unused-type-param`、`TypeTemplate` 实例化（含载荷泛型 `enum` 如 `LookupResult<T>` 经 `enum_owner.zx`/`union_pattern.zx` 按期望类型构造与匹配）。
    - `packages/compiler/src/zx/modules/binding/` 与 `packages/compiler/src/rx/analysis/project/mixed/`：打通 `export { default as foo }` 与二级 Barrel `Seq`/`Cursor` 生成器再导出（禁裸 `export { default }`），透传 `type_firsts` 支持 `TypeTemplate` 标签联合值导入，`binding/select.zx` 简化为 `match target_kind`（355L）。
    - `packages/lint/src/syntax/style/{header,type_params,expression_policy}.zx` 与 `packages/test/`：新增 `PascalCase`/`unused-type-param`/`call-site-type-args`（豁免内置 `useState`/`useReducer`/`useMemo`/`useRef`/`useEffect`/`createRef`）检查，切换 `build/import_order.zig` 至 `consolidate.addTestRun` 根治 `-Osafe -fstrip` `SEGV`，新增 `test-lg1`、`lg1_generics_lint_test.ts` 与 4 组泛型格式化用例。
- **Diff 摘要**：`142` 文件（`EFF_RX_ZX +2242`，`new_files=10`，`packages/website/` 未改）；下一步规划 `LG-2`（刚性模板预检、`.zxcir` 跨包模板序列化、双向类型合一 `unify` 与全局去重单态化）。
