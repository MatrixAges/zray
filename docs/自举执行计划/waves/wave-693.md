# Wave 693 — `LG-2`: 刚性模板预检、`.zxcir` 跨包模板持久化、双向类型合一与全局去重单态化

- **结论**：按 [plan-693.md](../plans/plan-693.md) 完成 `LG-2` 与 `DX-104`：定义处刚性模板预检、双向类型合一器 `unify`、`.zxcir`/缓存泛型模板保留、按 `(template_id, subst[])` 全局去重单态化与后序拓扑裁剪、实例化 `TaggedUnion` 结构去重、RX `<Call>` 泛型推导与 `output_ownership` 刷新，并修复 `ModuleResult.checkFiltered` 释放后读诊断文本隐患（零触碰 `packages/website/`，自举源码未使用新泛型语法）。
- **Metrics**：`compiler test=PASS (50s)` | `lg2/lg1/gen/import/lint/state/rx/codec=PASS (1m43s, test-lg2 6/6, test-state 149/149)` | `format:zray:check=PASS` | `AUDIT=PASS (EFF_RX_ZX=+3550, PROD_ZIG=+849/-22 NET=+827, SEED_NET=+0)` | `REPO_RULES=PASS`
- **核心改动**：
    - `expressions/generics/*` 与 `imported`/`generator`/`sequence`/`coercion`：`max_mono_type_depth=16`、迭代双向合一（含同 ID `TypeParam` 绑定与递归泛型调用）、`hashable_key` 模板期放行、反向推导、泛型 `Seq<T>`、`[A, B]` 多参元组泛型字面量构建，以及 `unify.zx` 逻辑行规整。
    - `modules/monomorphize/*`（含 `topo.zx`）与 `monomorphize.zig`：全局去重克隆、`validate_copy`/`ownership/check` 复检、后序拓扑重排满足 `callee <= caller`、模板裁剪、`preserve_generic_templates`（`.zxcir` 保留模板），并同步在 `is_structural_union.zx`/`hash_index/hash.zx` 去重泛型实例化标签联合。
    - `rx/analysis/{constraints/infer,flow_compile.zig,program.zig,project/mixed.zig}`：RX 泛型 `<Call>` 约束推导、共享泛型模板头校验、多参元组签名解析、`had_type_params` 守卫（零非泛型回归）与单态化后 `.rx` 入口 `output_ownership` 刷新。
    - `zx/frontend/module_result.zig`、`zx/ir/canonical/expressions/rules/calls.zx`、`execution_facade/facade.rx` 与 `packages/test/tests/generics/lg2_test.zig`：修复 `checkFiltered` 借用已释放 arena 诊断字符串 bug、放行单态化前模板调用校验、补齐 2 处 barrel 导入，并新增覆盖正反例与 Zig 运行时断言的 6 组 `test-lg2` 套件。
- **Diff 摘要**：`97` 文件（`EFF_RX_ZX +3550`，`new_files=39`，`packages/website/` 未改）；下一步规划 `LG-3`（单分区 `ReleaseSmall` 三阶段自编译不动点、3× 空载 `smoke_stage1.py` 与新 `stage0` 晋升）。
