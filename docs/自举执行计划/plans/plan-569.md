# Plan 569: `AR-15` + `DX-24` — 清除按路径、源码文本与方法名触发的 6 类编译器特判并移除重复 `trusted_utf8` lint 规则

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `AR-15`、`DX-24`
> 前置：`Wave 568`（`ef445f4de`）已提交推送，固定 `stage0`：`.zig-cache/verification-tmp/w568-stage3/bin/zxc-bootstrap`（SHA-256 `da64650ed8c42be7b01ab67d6fbc890b78c2d5fcd2e9c855e112110e5bc8d22a`，`14.21 MB`，空闲 3× `smoke_stage1.py` `11.28s / 11.24s / 11.26s`，均值 `11.26s`，峰值 RSS `422–427 MB`）。
> 门禁：`--diagnosis-gate`（纯编译器/`genz`/`lint` 架构清理与特判清零波，严守 `AR-31` 不混杂删 Zig 迁移；除声明级 `internal` 可见性外零新公开语法、`SEED_NET <= 0`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`、三阶段逐字节不动点并确保空闲 3× `smoke_stage1.py <= 12.0s / <= 1200 MB` 不回退）。
> 策略：`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`），经轻量 `codex-worker` 转发 `run_codex.sh` 分两轮并发执行：第一轮 5 条严格互斥 `--owns` 轨道并行完成 `DX-24(1,3,4,5,6)` + `AR-15` 并在主控端验证通过，第二轮紧接执行 `DX-24(2)`（空数组元素类型推导并入正常类型推导并物理删除 `traversal/iteration/infer/` 与 `skip_list`），最终合为一笔完整里程碑集中做三阶段冷自编译与全量回归提交。

---

## 第一轮并发执行轨道（5 轨严格互斥并行）

- [x] **Track 569A（`DX-24(3)`：`Array` 静态方法统一走唯一枚举表）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/array_static.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/array_resume.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/array_method.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/model.zx`
    - 新增 `ArrayStaticMethod` 枚举（`Filled`、`WithCapacity`）与唯一解析表 `array_method.zx`（`"filled"` / `"withCapacity"` 仅在此处出现），在 `Method` 帧中记录 `array_method?: ArrayStaticMethod`；`array_static.zx` 与 `array_resume.zx` 统一按枚举分支，消除 `"withCapacity"` 散落比较与隐式 `node.count == 2` 区分。

- [x] **Track 569B（`DX-24(4)`：`std:state` 导入校验改按符号身份枚举与单一报错模板）**
    - **OWNS**: `packages/compiler/src/zx/modules/intrinsic`, `packages/compiler/src/rx/analysis/app_state/validate_imports.zx`
    - 在 `zx/modules/intrinsic/` 补齐清晰的 `StateIntrinsic` 符号身份分类/名称查询（单一事实源），重写 `rx/analysis/app_state/validate_imports.zx` 直接按 `lookupState` 解析出的符号身份分桶并复用单一报错模板（`"{name} must be imported from \"std:state\""`），彻底消除 8 处硬编码方法名比较与重复报错文案。

- [x] **Track 569C（`DX-24(6)`：能力名登记时一次规范化与写法冲突诊断）**
    - **OWNS**: `packages/compiler/src/rx/analysis/context/validate_cap_provider.zx`, `packages/compiler/src/rx/analysis/context/collect_cap_methods.zx`, `packages/compiler/src/rx/analysis/context/cap_rewrite_model.zx`, `packages/compiler/src/rx/analysis/project/mixed/ahead.zig`, `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig`
    - 在 `ahead.zig` `collectKnownCapabilities` 登记能力时一次性完成规范化（`pascalToSnake`），记录各规范名对应的原始写法并在出现不同写法冲突（如 `MyCap` 与 `my_cap`）时返回明确诊断；`validate_cap_provider.zx` `isKnownCapability` 改为精确相等匹配（删除每次使用点双重原名/蛇形模糊匹配），并补回归测试。

- [x] **Track 569D（`DX-24(5)`：结构化收集 `genz` AST 原生模块依赖，消除源码文本扫描与无条件注入）**
    - **OWNS**: `packages/genz/src/render.zig`, `packages/genz/src/zx/lower.zig`, `packages/genz/src/zx/modules.zig`, `packages/compiler/src/backends/zig/library.zig`, `packages/compiler/src/backends/zig/modules.zig`, `packages/compiler/src/backends/zig/ref_fn_support.zig`
    - 在 `genz` 的 `PureAstBundle` / `renderPureOp` 阶段直接从结构化 AST（`ExpressionsKind.Builtin` + `ExpressionsBuiltinName.Import` 节点）收集引用的外部模块集合（如是否引用 `zxc_standard`）并随发射结果返回；彻底删除 `ref_fn_support.zig` 中的 `ensureStandardImport`（`@import("zxc_standard")` 源码子串扫描）与 `library.zig` 中的硬编码 `"std:http"` 无条件注入（仅当实际有模块依赖 `zxc_standard` 或 Gateway 明确需要时，从标准库目录 `frontend.project.standard` 查表补入）。

- [x] **Track 569E（`DX-24(1)` + `AR-15`：包信任级别 + 声明侧 `internal` 可见性，清除路径/源码子串特判与重复 `trusted_utf8` lint 规则）**
    - **OWNS**: `packages/std/modules.json`, `packages/compiler/build/standard.zig`, `packages/compiler/src/zx/modules/interface.zig`, `packages/compiler/src/zx/modules/project.zig`, `packages/compiler/src/zx/modules/standard_sources.zig`, `packages/compiler/src/zx/modules/package_scope.zig`, `packages/compiler/src/zx/modules/project/execution/delivery/frame.zig`, `packages/compiler/src/zx/modules/source_signature.zig`, `packages/compiler/src/zx/modules/function_import.zig`, `packages/compiler/src/zx/analysis/analyze.zig`, `packages/compiler/src/zx/analysis/analyzer/expressions/request.zx`, `packages/compiler/src/zx/analysis/analyzer/imports`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter`, `packages/lint/src/policy`, `packages/test/tests/ergonomics/fs2d_privileged_bindings_test.zig`, `packages/test/tests/expressions/sj3_stage1_pilot/compiler_test.zig`
    - 为 `project.Source` / `PackageScope` 增加 `trust: PackageTrust = .user`（`.user` / `.system`）：由 `standard_sources.augment` 从嵌入式 `packages/std/modules.json` 注入的源码及系统包作用域显式赋予 `.system`，其余外部/用户工程文件一律为 `.user`（不再按 `std/src/`、`cli/src/` 路径段字符串判断）。
    - 在 `packages/std/modules.json` 与 `packages/compiler/build/standard.zig` 为 6 个 `std:sys/*` 模块声明 `"internal": true`、为 `std:encoding` 声明 `"internal_exports": ["trustValidatedUtf8Slice"]`（并透传至 `NativeInterface.internal` 与导入符号 `is_internal: bool`），同时保留对 `zig:std*` 非系统包直接导入的拒绝。
    - 彻底删除 `delivery/frame.zig` 的 `isPrivilegedSpecifier`/`isPrivilegedCallerPath` 路径特判、`imported/enter/enter.zx` 的 `restrictedEncoding`/`restrictedSourceEncoding`/`isRestrictedStdSrcPath` 路径与源码文本 `"std:encoding"` 子串扫描，统一为单条“被调模块或导出为 `internal` 且调用方包信任级别非 `system` → 报 `.capability` 诊断”规则。
    - 同步删除 `packages/lint/src/policy/{model.zx,rx_check.zx,traverse.zx}` 中重复的 `trusted_utf8` 规则；补齐“伪造 `std/src/` 目录导入 `std:sys/io` 与调用 `trustValidatedUtf8Slice` 均被拒”“注释含 `"std:encoding"` 调用本地同名函数不误判”回归测试。

- [x] **Track 569E-fix（`--standard-abi` 合成入口系统信任标注）**
    - **OWNS**: `packages/compiler/build/generate_types.zig`
    - 为 `generate_types.zig:26` 的标准库 ABI 合成入口补上 `.trust = .system`，使 `packages/cli` 单测中 `--standard-abi` 生成通过。

---

## 第二轮执行轨道（第一轮 `test-fs2d` 12/12、`test-writable-buffers`、`compiler test`、`test-rx-runtime`、`test-library-link`、`test-dx123` 已全绿）

- [x] **Track 569F（`DX-24(2)`：空数组元素类型推导并入正常类型推导，物理删除 `traversal/iteration/infer/`、`infer_initial.zx` 与 `skip_list`）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/iteration`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/sequence`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/conditional.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/prepare.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/empty_collection.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/target.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/lists`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/objects`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/coercion.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/model.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/hints`, `packages/compiler/src/zx/analysis/analyzer/iteration`
    - 将 `loop` 初值中未标注类型的 `[]` / `Map.empty()` / `Set.empty()` 接入正常类型推导（`IterationFrame` 暂存快照 + 第一遍发现阶段记录局部待定占位元素类型，依据 `calls/list/plan.zx` 已解析出的 `CollectionKind`、`StateUpdate` 赋值与 `return:` 期望类型统一回填，发现完成后回滚快照并以具体类型重放一遍，零占位类型逃逸进 `TypeTable`/IR；出口仍未确定或类型冲突时保持报 `"an empty list requires a declared element type"`）。
    - 移除 `hints/{enter,probe,conditional}.zx`、`traversal/conditional.zx` 与 `traversal/matching/prepare.zx` 中的 `skip_list` 旁路，并物理删除 `traversal/iteration/infer/`（6 文件）与 `infer_initial.zx`。

---

## 主控串行集成、验证与收口

- [x] **第一轮集成验证**：核查 5 轨格式/lint 与编译测试通过（重点覆盖 `fs2d_privileged_bindings_test`、`sj3_stage1_pilot`、`test-rx-runtime`、`test-library-link`、`test-dx123`、`zxc lint`）。
- [x] **第二轮集成验证与终局收口**：
    - 验证 `DX-24(2)` 完成后，全仓 `packages/{compiler,genz}/src` 除唯一解析表与生成标识符常量外零路径/文本/方法名特判；
    - 执行冷态三阶段逐字节不动点（`w568-stage3 -> w569-stage1 -> w569-stage2 -> w569-stage3`），空闲隔离 3× `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`），全套回归矩阵、`doc_examples_drift`、`test_repo_rules.py`、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`；
    - 勾选 `docs/todos_self_hosted.md` `DX-24` 与 `AR-15` `[x]`，晋升 `w569-stage3`，写精简 `wave-569.md`，更新 `HANDOFF.md`，提交推送。
