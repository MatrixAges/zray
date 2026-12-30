# Plan 693 — `LG-2`: 刚性模板预检、`.zxcir` 跨包模板持久化、双向类型合一与全局去重单态化

> 前置条件：`LG-1`（`c6e6fdfdb`，pinned `stage0`: `w690-stage3`）已提交推送且工作树干净。
> 范围红线：**严禁触碰 `packages/website/`**；`LG-3` 晋升新 `stage0` 前自举编译器与标准库源码不使用新泛型语法。
> 同步修复 `DX-104`：`docs/zx_lightweight_generics_plan.md` 中 `LookupResult<V>` 已改回真实语法 `export enum LookupResult<V> { Hit(V), Miss }`。

## 子阶段 1：定义处刚性模板预检、双向合一 `unify`、泛型调用/`Seq<T>` 实例化与 `.zxcir`/缓存模板保留（已完成）

- **轨道 1A（`LG-2 Generic Functions & Unify`，`Gemini Helium (XHigh)`）**
    - [x] 新增 `expressions/generics/{const,count_params,has_type_param,type_depth,unify,subst_label,substitute,check_subst,validate_params,check_unused_params,index}.zx`（`max_mono_type_depth = 16`、迭代工作表双向合一、后序替换与标签联合规范名重算）。
    - [x] `hashable_key.zx` 增加 `allow_type_param?: bool`（默认 `false`），仅模板定义期间允许 `Kind.TypeParam` 进入 `Map`/`Set` 键位置。
    - [x] 打通具名默认导出与私有泛型函数定义校验（`PascalCase`/禁遮蔽/`unused-type-param`），仅在函数体分析期间注入 `type_params` 并退出后清零。
    - [x] 在 `imported/{enter/enter.zx,next.zx,resume.zx,finish.zx,finalize_generic.zx}` 落地调用点双向合一推导、未决参数报错、深度守卫、实参具体化替换与标量/可空/`string -> u8[]` 强转。
    - [x] 在 `traversal/generator/{parse_chain.zx,detect.zx,resume_arg.zx,instantiate_gen.zx,init_state.zx,finish.zx}` 打通泛型 `Seq<T>` 调用点合一推导与 `generic_aliases` 进入/退出恢复。

- **轨道 1B（`LG-2 Cache & .zxcir Templates`，`Gemini Helium (XHigh)`）**
    - [x] `slice_types.zx` 将 `raw_kind > 16` 提升至 `raw_kind > 18`，`Kind.TypeTemplate` 经 `isUnary` 沿 `first` 追入 BFS，`Kind.TypeParam` 视作叶节点。
    - [x] `rebuild_types.zx` 正确重映射 `Kind.TypeTemplate.first` 并保留 `Kind.TypeParam` 序号与标签。
    - [x] 核查 `collect_type_seeds.zx`、`semantic_cache/validation/`、`artifact/type_builder/`（补 `kind_type_template` 与 `kind_fixed_array`）、`artifact/roots/` 与 `library/interface/`；顺带修复 `check_ref_call_safety.zx` 的 `kind_type_template` 与 `kind_tagged_union` 字段列读取。

- **子阶段 1 主控串行验收门禁**：
    - [x] 补齐跨轨道胶水改动、`zxc format --write` 格式化、检查 `<= 360` 行/零注释/`git diff --check`。
    - [x] 重建根 `ReleaseFast` `zxc`（2m27s）并同步到 `packages/cli/zig-out/bin/zxc`。
    - [x] 串行跑通 `packages/compiler` `zig build test`（51s）与 `packages/test` `zig build test-lg1 test-generators`（2m23s）。

## 子阶段 2：全局去重单态化、RX `<Call>` 泛型接入与 `test-lg2`（3 轨严格互斥并发）

- 跨轨道锁定契约：`packages/compiler/src/zx/modules/monomorphize.zig`（导出为 `frontend.project.monomorphize`）提供 `CallSigResult`、`runPureZx`、`runMixed`、`resolveCallSignature`。
- **轨道 2A（`LG-2 Global Monomorphizer`，`Gemini Helium (XHigh)`，复用 `3f7ba015`）**
    - `--owns`: `packages/compiler/src/zx/modules/monomorphize/`, `packages/compiler/src/zx/modules/monomorphize.zig`, `packages/compiler/src/zx/modules/execution_facade/{model.zx,facade.rx}`, `packages/compiler/src/zx/modules/project.zig`, `packages/compiler/src/zx/modules/project/execution/entry.zig`, `packages/cli/src/cli/library/analyze.zig`
    - [x] 实现纯 ZX/RX `monomorphize/{model,classify,clone_fn,validate_copy,resolve_sig,step,worklist.rx,compact,topo,run.rx,index}.zx`（按 `(template_id, subst[])` 全局去重克隆、深度守卫 `16`、复用 `substitute`/`hashableKey`/`validate_copy`/`ownership/check` 复检、后序拓扑重排并裁剪模板函数）。
    - [x] 在 `execution_facade/{model.zx,facade.rx}` 注册 `ProjectMonomorphize`，实现 `monomorphize.zig`（`indexOfScalar(type_param) == null` 快速路径）。
    - [x] 接入 `project.zig`（`preserve_generic_templates: bool = false`）、`entry.zig`（先 `publishCache` 再 `runPureZx` 再校验）与 `cli/library/analyze.zig`（`.zxcir` 库保留模板）。
- **轨道 2B（`LG-2 RX Generic Calls & Monomorphize`，`Gemini Helium (XHigh)`，新子代理）**
    - `--owns`: `packages/compiler/src/rx/analysis/project/constraints/infer/{model.zx,effect_call.rx,effect_call_sig_out.rx,flow/}`, `packages/compiler/src/rx/analysis/flow_compile.zig`, `packages/compiler/src/rx/analysis/project/mixed.zig`
    - [x] 在 `constraints/infer/flow/instantiate_call.zx`、`effect_call.rx`、`effect_call_prepare.rx`、`effect_call_sig_out.rx`、`resolve_call_out.rx` 支持 RX 泛型 `<Call>` 约束推导。
    - [x] 在 `flow_compile.zig` 与 `program.zig` 通过 `resolveCallSignature` 解析泛型调用点具体签名（保持拒收 `mut` 形参，并支持多参元组 `[A, B]` 与共享泛型模板头校验）。
    - [x] 在 `mixed.zig` 于 `capability_firewall.check` 前按 `had_type_params` 守卫调用 `monomorphize.runMixed`，回写重映射 ID 并刷新 `.rx` 入口 `output_ownership`。
- **轨道 2C（`LG-2 End-to-End Test Suite`，`Gemini Helium (XHigh)`，复用 `4123eb7e`）**
    - `--owns`: `packages/test/tests/generics/lg2_test.zig`, `packages/test/build.zig`
    - [x] 新增覆盖泛型函数/`mut`/私有辅助/拓宽/反向推导、Barrel 泛型 `Seq<T>`、跨模块全局去重、`.zxcir` 往返、RX `<Call>` 泛型调用及 7 类负例/安全拒收的 `lg2_test.zig`，在 `build.zig` 以 `consolidate.addTestRun` 注册 `test-lg2`。

## 终审与收口

- [x] 主控串行集成、格式化、重建根 `ReleaseFast` `zxc` 并同步到 `packages/cli/zig-out/bin/zxc`。
- [x] 串行跑通 `packages/compiler` `zig build test` 与 `packages/test` `test-lg1 test-lg2 test-generators test-zx-import-order test-semantic-lint test-shortcut-lint test-state test-rx-inference test-library-codec`。
- [x] 回收全部子代理，跑通 `format:zray:check`、`audit_wave.py --wave-gate --check-serve`、`check_repo_rules.py`、`git diff --check` 且 `packages/website/` 未改。
- [x] 勾选 `[x] LG-2` 与 `[x] DX-104`、写入 `wave-693.md`、更新 `HANDOFF.md`、提交推送并交回规划 `LG-3`。
