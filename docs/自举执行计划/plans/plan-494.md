# 自举迁移计划 `plan-494`（整模块垂直迁移，累积 ≥ 3,000 行生产 `.rx`/`.zx` 新增后统一提交）

> **关联清单**：[todos_self_hosted.md](../../todos_self_hosted.md) · **基线提交**：`54af5a15e`
> **规则约束**：先做计划再实施；按完整模块或高内聚子系统端到端迁入 RX/ZX；生产 `.rx`/`.zx` 累积新增 `< 3,000` 行且实质有效新增 `< 1,500` 行前严禁 `git commit`/`git push`；严禁注水/拆碎片/纯转发壳/重复样板/死代码凑数；保留工作区已有规则与脚本更新一并提交；每轮只运行本次改动直接相关模块的针对性测试，不跑无关未改动模块。

## 总览与工作区已有在途项说明

- [x] `M0`（**规则切换前已在途完成的预清理，不计入本批核心自举工作量证明**）：`check_parallel_roots.zx` 并行分支数上限校验接管与 `flow_compile.zig`/`mixed/{zx,listeners}.zig`/`cli/rx/{load,collection}.zig` 重复辅助收敛；已完成 `w494-stage1` 冒烟（`10.67s`, `335MB`, `12.84MB`）、`compiler test`、`cli test+build`、`zxc lint`、`REPO_RULES=PASS`、`test:rules 49/49` 与 `test-rx-{inference,text,cli}`，留待达到 `>= 3,000` 行门槛后统一提交。

---

## 第一轮：标准库纯值完整模块端到端迁入纯 ZX（`FS-1` 兼容 `"kind": "source"` 先行）

> **动态调整说明（针对 `index.zx` 汇总入口默认命名空间导入）**：`"kind": "source"` 的标准库汇总模块（仅有具名导出、无 `export default function`）需要同时支持 `import query from "std:querystring"` 与 `import params from "std:url/search_params"` 的默认命名空间导入写法，与原生 `std:*` 模块保持一致并继续拒绝纯类型模块。因此在本轮同步补齐 `zx/modules/binding/{initial.zx,binding.zig}` 与 `rx/analysis/project/mixed/{imports/publish.zx,zx.zig}` 对源码/已编译汇总模块默认命名空间导入的支持，随后仅针对受影响的 `querystring`、`url_search_params`、`standard_url_querystring` 与 `library-link` 跑定向验证。

- [x] `M1`：**`std:querystring` 整模块自举并退役对应 `.zig`/`.d.zx`**
    - **并发归属（`--owns`）**：`packages/std/src/querystring`（主控收尾接线 `packages/std/modules.json`、`packages/std/src/root.zig`、`packages/compiler/build/standard_types.zig`、`packages/std/interfaces/querystring.d.zx`、`packages/test/`）
    - **迁移内容**：在 `packages/std/src/querystring/` 下以纯 ZX 实现 `model.zx`、`utf8.zx`（UTF-8 校验与按最大合法前缀规则替换 `U+FFFD`）、`percent.zx`（RFC 3986 非保留集编码与 `escape`/`unescape` 零拷贝快路径）、`parse.zx`（`parse`/`parseWith` 保留空串跳过前 `max_keys` 计数边界）、`stringify.zx`（`stringify`/`stringifyWith`）及 `index.zx`；同步补齐 `zx/modules/binding/{initial.zx,binding.zig}` 与 `rx/analysis/project/mixed/{imports/publish.zx,zx.zig}` 对源码/已编译汇总模块的默认命名空间导入支持，通过 `packages/std/modules.json` `"kind": "source"` 接入并物理 `git rm` 原 `querystring/*.zig`（5 个文件）与 `interfaces/querystring.d.zx`。
    - **按模块验证（已通过）**：`zxc lint` 0 错；`w494-stage1` 冒烟（`10.80s`、`334 MB`、`12.86 MB`）；`packages/test` `test-library-link` **47/47**、`test-querystring`（`runtime-standard` **57/57**）、`test-standard-url-querystring`（`source` + `library` 全套语义与 OOM 测试）；`packages/compiler` `test` 全过。

- [x] `M2`：**`std:url/search_params` 整模块自举并退役对应 `.zig`/`.d.zx`**
    - **并发归属（`--owns`）**：`packages/std/src/url_search_params`（主控收尾接线 `packages/std/modules.json`、`packages/std/src/root.zig`、`packages/compiler/build/standard_types.zig`、`packages/std/src/url/search_params/`、`packages/std/interfaces/url_search_params.d.zx`、`packages/test/`）
    - **迁移内容**：在 `packages/std/src/url_search_params/` 下以纯 ZX 实现 `model.zx`、`codec/{parse,stringify}.zx`（`application/x-www-form-urlencoded` 编解码与前导 `?` 处理）、`query/{get,get_all,has,keys,matches,size,values}.zx`、`edit/{append,set,remove}.zx`、`sort.zx`（按 UTF-16 码元顺序的稳定归并排序与 `InvalidUtf8` 校验）及 `index.zx`；接入 `"kind": "source"` 并物理 `git rm` 原 `url/search_params/*.zig`（6 个文件）与 `interfaces/url_search_params.d.zx`。
    - **按模块验证（已通过）**：`zxc lint` 0 错；`w494-stage1` 冒烟（`10.80s`、`334 MB`、`12.86 MB`）；`packages/test` `test-url-search-params`（`runtime-standard` **57/57**）、`test-standard-url-querystring`（含 UTF-16 码元序稳定性与全套 OOM 测试）及 `packages/compiler` `test` 全过。

---

## 第二轮：编译器与 CLI 高内聚子系统端到端自举（4 路并发推进，`entries.zig` 净增 `0`）

- [x] `M3`：**`rx/analysis/project/prepare.zig` `<Dispatch>`/`<Emit>`/`<Provider>` 合成调用与作用域校验子系统**
    - **并发归属（`--owns`）**：`packages/compiler/src/rx/analysis/project/prepare.zig`, `packages/compiler/src/rx/analysis/project/prepare`
    - **迁移内容**：将 `prepareDispatch`（`__tx` 事务边界与 action/reducer/payload 校验）、`prepareEmit`（事件名及跨监听器载荷类型一致性校验）、`prepareProvider` / `prepareCapabilityProvider` / `prepareStateProvider` / `collectProviderScope`（互斥属性检验、context/state 作用域解析与 `with` 依赖边目标校验）端到端迁入 `prepare/synthetic/` + `prepare/flow/`（接入现有 `RxPrepareFlow` 入口），直接删除 `prepare.zig` 对应手写 Zig 算法。
    - **按模块验证（已通过）**：`zxc lint` 0 错；`w494-stage1` 冒烟（`10.61s`、`334 MB`、`12.86 MB`）；`packages/compiler` `test` 全过；`packages/test` `test-rx-inference`、`test-rx-cli`、`test-state`（`ReleaseSmall` **119/119** 0 泄漏 + `ReleaseSafe` **119/119** 0 崩溃 0 泄漏）。

- [x] `M4`：**`zx/modules/unreferenced.zig` ZX/RX 导入与引用提取子系统**
    - **并发归属（`--owns`）**：`packages/compiler/src/zx/modules/unreferenced.zig`, `packages/compiler/src/zx/modules/unreferenced`
    - **迁移内容**：将 ZX 导入头引用筛选提取（`scan_header.zx`：边偏移匹配、通配与花括号命名导入过滤）、RX AST 别名收集与节点/点分成员引用遍历提取（`collect_aliases.zx`、`scan_rx_aliases.zx`）以及多报告合并去重与路径批处理（`merge_reports.zx`、`unique_report.zx`、`batch_paths.zx`）端到端迁入 `zx/modules/unreferenced/`（接入现有 `Unreferenced` 外观），替换 `unreferenced.zig` 对应 Zig 循环与解析胶水；同步修复 `semantic_cache/native.zig`（3 次缓存复用 arena 值拷贝漏释放）与 `audit_wave.py`（中文计划路径转义匹配）。
    - **按模块验证（已通过）**：`zxc lint` 0 错；`w494-stage1` 冒烟通过；`packages/compiler` `test`、`packages/cli` `test+build` 及 `REPO_RULES=PASS`（`--report-unreferenced` 0 未引用）全部通过。

- [x] `M5`：**`rx/analysis/project/mixed/{state_hooks,effect_hooks}.zig` Hook 元数据与上下文包装构造子系统**
    - **并发归属（`--owns`）**：`packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig`, `packages/compiler/src/rx/analysis/project/mixed/effect_hooks.zig`, `packages/compiler/src/rx/analysis/state_hooks`
    - **迁移内容**：将 `state_hooks.zig` 中的 slice/reducer 元数据展平（`hook_metadata.zx`）、`state_source_edges` 边匹配、listened 事件别名分配（`listener_registrations.zx`）、`filterAndAppendHookBindings`（`hook_bindings.zx`）、合成 helper/listener 注册规划（`helper_registrations.zx`），以及 `compileEntryContextWrapperFn`/`compileWithEffects` 包装签名校验与 IR 规划（`entry_signature.zx`、`effect_signature.zx`）端到端迁入 `rx/analysis/state_hooks/`（接入现有 `RxListenerOp`），缩减两个混合 Hook Zig 宿主的非 I/O 逻辑；收口同步修复 `mixed/zx.zig` `MixBatch.Slot` 与 `core/function_table/storage.zig` 在 `ReleaseSafe` 下暴露的重分配/栈悬空读取问题。
    - **按模块验证（已通过）**：`zxc lint` 0 错；`w494-stage1` 冒烟通过；`packages/compiler` `test`、`packages/test` `test-state`（`ReleaseSmall` 与 `ReleaseSafe` 均 **119/119** 0 泄漏 0 崩溃）、`test-rx-cli`（Store **16/16** + E2E **33/33**）与 `test-rx-inference` 全过。

- [x] `M6`：**`cli/src/cli/loop_copy.zig` 源码检查与诊断汇合子系统（晋升至第二轮并发执行，对引导器体积 `0` 增量）**
    - **并发归属（`--owns`）**：`packages/cli/src/cli/loop_copy.zig`, `packages/cli/src/cli/loop_copy`
    - **迁移内容**：将多文件检查流程、入口源码解析、诊断格式化过滤与并行报告整合逻辑端到端迁入 `cli/loop_copy/`（`check_plan.zx`、`check_result.zx`、`check_message.zx`、`report_sources.zx`、`resolve_source.zx`、`source_path.zx`）RX/ZX 并导出至 `cli_exports`。
    - **按模块验证（已通过）**：`zxc lint` 0 错、`w494-stage1` 冒烟（`10.61s`、`334 MB`、`12.86 MB`）、`packages/cli` `test+build` 及 `packages/test` `test-loop-string-copy` 全过。

---

## 第三轮（已激活：第二轮后新增生产 `.rx`/`.zx` 为 `2,827` 行，启用 `M7` 跨过 `3,000` 行提交门槛）

- [x] `M7`：**`rx/analysis/app_state.zig` 与 `app_state/extra_type.zig` 状态规划与适配类型字段构型自举**
    - **并发归属（`--owns`）**：`packages/compiler/src/rx/analysis/app_state.zig`, `packages/compiler/src/rx/analysis/app_state`
    - **迁移内容**：将 `extra_type.zig` 中的额外字段过滤、适配器对象字段拼装与 `ids`/`entities` 重定义校验，以及 `app_state.zig` 中的 `FragmentSpec` 片段编译计划与位置计算（Slice/Reducer/Selector/Context/Root/Ref/Listener 源码片段、跨度定位、参数与草稿态规约）端到端迁入 `rx/analysis/app_state/metadata.zx`、`prepare.rx`、`model.zx` 与 `adapter_ir/`（复用既有入口，不新增 `entries.zig`）。
    - **按模块验证（已通过）**：`zxc lint` 0 错 0 警、`w494-stage1` 冒烟（`10.72s`、`332 MB`、`12.86 MB`）、`packages/compiler` `test` 全过、`packages/test` `test-state`（**119/119** 0 泄漏）+ `test-rx-inference` 全过。
