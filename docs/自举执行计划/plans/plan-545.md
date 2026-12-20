# Plan 545：诊断与底座卫生里程碑（合并 `DX-9` + `DX-10`）

> **类型**：纯诊断与编译器底座卫生修复里程碑（`--diagnosis-gate`，零 Zig → RX/ZX 业务迁移；合并 `DX-9` 与 `DX-10` 一次集中验证、晋升 `stage0` 并提交，严禁拆小碎步）。
> **对应清单**：[todos_self_hosted.md](../../todos_self_hosted.md) `DX-9`、`DX-10`（及 `SH-5.1` 关联 `SlotKind` 列迁移衔接）。
> **并行策略**：`CODEX_DELEGATION=off`，经内置 `invoke_subagent(TypeName="self", Model="inherit", Workspace="inherit")` 派发 3 路严格互斥 `--owns` 并行实施，子代理严禁运行 `zig build` 或无路径 `zxc format --write`，全部构建与测试由主控经 `run_bounded.py` 串行验收。

---

## 轨道划分（严格互斥 `--owns`）

### 轨 1（`DX-9`）：`ownership-conflict` 物理源码定位、`ReadonlyConstant` 原因、`format.zx` 偏移兜底与标量 `copy(x)` 收口

- **OWNS**：
    - `packages/compiler/src/backends/zig/{library.zig,modules.zig,root.zig}`
    - `packages/compiler/build/{shared_generation.zig,generate_parser.zig}`
    - `packages/compiler/src/verified_compile.zig`
    - `packages/genz/src/zx/render.zig`
    - `packages/genz/src/analysis/loop_copy/`（含新增 `classify_readonly.zx`）
    - `packages/genz/src/analysis/growth/declarations/{copy_value_ptr_exprs.zx,copy_value_slice_exprs.zx}`
    - `packages/genz/src/analysis/uniqueness/flow/body/slot_quick.zx`
    - `packages/genz/src/analysis/uniqueness/flow/solve/fixpoint_detach.zx`
    - `packages/genz/src/analysis/uniqueness/function/plan/publish_slots.zx`
    - `packages/genz/src/analysis/uniqueness/retain/vectors.zx`
    - `packages/compiler/src/rx/analysis/project/prepare/flow/append.zx`
    - `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`
- **待办任务**：
    - [x] `library.zig` 新增 `SourceRoot` / `Options.source_roots` 经 `generate_parser.zig` → `shared_generation.zig` 透传 `project.roots`，按最长前缀解析物理源码路径并剥离 `#<helper>` 后缀；同步修复 `counts` 硬编码 `[5]usize` 越界风险（改为枚举字段数并打印 `missing_capacity`/`readonly_constant`）；`verified_compile.zig` 查源码前剥离 `#...`
    - [x] `loop_copy/format.zx` 在源码为空时显式回退字节偏移（`${path}:byte ${span_start}:` 与 `byte offset ...`），杜绝伪造 `:1:1:` / `line 1`
    - [x] 新增 `ConflictReason.ReadonlyConstant` / `loop_copy.Reason.readonly_constant`（追加于枚举末尾保阶段兼容），新增 `classify_readonly.zx` 并接入 `subsequent_witness.zx`（同步修 `bindings.is_part` 解构输入误判为 `SharedStorage`）、`inspect_expr.zx`、`inspect_call.zx`、`resolve_name.zx`（识别 `.bytes` 展示 `x.bytes`/`string.bytes`）与 `format.zx`（精准建议 `copy(...)`，绝不建议 `<State>`）
    - [x] 修复 `copy_value_{ptr,slice}_exprs.zx` 对非标量嵌套 ABI → State 切片错误插入 `@as([]const Elem, src)` 的编译缺陷
    - [x] 将全仓 11 处标量/纯标量结构体 `empty_*.concat(x).value` 绕写统一改为 `copy(x)`（保留 21 处热路径 `u8[][]`/`Frame[]`（含 `ReadColumn`）浅拷贝绕写，避免深度 `copy(x)` 引发二次方分配或拷贝宿主底表）
    - [x] 在 `dx46_capacity_exhaustiveness_test.zig` 补齐多包前缀 `source_roots` + 私有 `#helper` 行号、空源码偏移兜底、`ReadonlyConstant` 文案与解构 `BorrowedInput` 回归测试

### 轨 2（`DX-10(1)` + `DX-10(2)` 编译器本体）：`unscope.zx`、名义类型失配来源区分与跨模块同名用户能力消歧

- **OWNS**：
    - `packages/compiler/src/zx/modules/compiled/identity/{unscope.zx,index.zx}`
    - `packages/compiler/src/zx/analysis/analyzer/types/state/model.zx`
    - `packages/compiler/src/zx/analysis/analyzer/declarations.rx`
    - `packages/compiler/src/zx/modules/external/{signature.rx,signature/initialized.zx}`
    - `packages/compiler/src/zx/analysis/expression_program/initial.zx`
    - `packages/compiler/src/zx/modules/source_capabilities/{model.zx,step_capability.zx}`
    - `packages/compiler/src/zx/modules/source_capabilities.zig`
    - `packages/compiler/src/zx/modules/project/execution/body.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/zx.zig`
    - `packages/compiler/src/zx/modules/intrinsic/parse_cap_tag.zx`
    - `packages/compiler/src/zx/analysis/analyzer/capability/find_method.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/capability_target.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/{describe_type.zx,mismatch_detail.zx,coerce.zx,operators/binary.zx}`
    - `packages/test/tests/native/references/library/identity_test.zig`
    - `packages/test/tests/library/imports/identity_test.zig`
    - `packages/test/tests/ergonomics/{dx123_diagnostics_test.zig,fs3a_source_capability_test.zig}`
- **待办任务**：
    - [x] 新增 `compiled/identity/unscope.zx`（与 `scope.zx` 成对，零 ASCII 魔法数，支持剥离嵌套 `library:<len>:<instance>:` 并生成展示名 `${instance}:${value}`；同步补充 `packages/cli/build/source.zig` 拷贝项）
    - [x] 在 `analyzer/types/state/model.zx`（`Types`）补留 `nominal_base: Bindings`（同步 3 处构造点，零 Zig 胶水与零 `entries.zig` 增量）
    - [x] 升级 `describe_type.zx`（无标签 `Object`/`Tuple`/`ErrorSet` 有界结构摘要 + 可选 `origins?: Origins` 冷路径名义来源附注）并新增 `mismatch_detail.zx` 统一服务 `coerce.zx` 与 `operators/binary.zx`，彻底消除 `expected Object, got Object` 与同名跨模块/跨库失配盲区
    - [x] `source_capabilities` 透传声明模块来源 `cap_origin`（`#__zx_cap_<Cap>__<method>@<origin>`），扩展 `parse_cap_tag.zx` 解析可选 `origin`，重写 `find_method.zx` 复用 `unscope.zx`/`standard.zx` 彻底删除 127 行手写扫描与 ASCII 魔法数（`47`/`48`/`57`/`58`/`92`），同时解决跨模块同名用户能力假冲突与错派发缺陷
    - [x] 更新 `native/references/library/identity_test.zig:46`、`library/imports/identity_test.zig:65`，并在 `dx123_diagnostics_test.zig` 与 `fs3a_source_capability_test.zig` 补齐结构对象失配、跨模块/跨库同名类型失配与跨模块同名用户能力消歧回归测试

### 轨 3（`DX-10(2)` `std:bytes.lastIndexOfText` + `DX-10(3)` `SlotKind` 分类收口）

- **OWNS**：
    - `packages/std/src/bytes/{last_index_of_slice.zx,last_index_of_text.zx,index.zx}`
    - `packages/std/README.md`
    - `packages/test/tests/standard/resources/bytes/{zx_bytes_bridge.zx,zx_impl.zig}`
    - `packages/test/tests/standard/resources/bytes_test.zig`
    - `packages/core/src/store_table/{model.zx,slot_kind.zx}`
    - `packages/compiler/src/zx/ir/canonical/scopes/expression.zx`
    - `packages/compiler/src/zx/ir/canonical/stores/{declarations.zx,parallel_ok.zx,path.zx}`
- **待办任务**：
    - [x] 在 `packages/std/src/bytes/` 新增纯 ZX `lastIndexOfSlice` 与 `lastIndexOfText` 并导出、更新 `packages/std/README.md`，在 `bytes_test.zig` + `zx_bytes_bridge.zx` 补齐正反例测试
    - [x] 在 `packages/core/src/store_table/{model.zx,slot_kind.zx}` 建立单一 `SlotKind`（`Store`/`Ref`/`LocalRef`/`Invalid`）分类器并收口 `ir/canonical/{scopes/expression.zx,stores/{declarations,parallel_ok,path}.zx}` 重复前缀判定（完整 `Stores` 表新增结构化列随 `SH-5.1` IR 表重构一并完成，避免提前破坏 `ir_version` 44 二进制缓存与 `.zxcir` 线格式）

---

## 串行构建与验收清单（主控执行）

- [x] 三阶段自编译冷构建（`stage1 == stage2 == stage3` 逐字节一致），晋升 `w545-stage3`
- [x] 刷新 `packages/cli`（`zxc`，`-j2 --max-rss-mb 6144`）
- [x] 跑通定向及核心回归套件（`test-dx123`、`test-dx46`、`test-fs3a`、`test-loop-string-copy`、`test-library-link`、`test-state`、`test-state-runtime`、`test-doc-examples`、`test-ownership-contracts`、`test-native-link`、`test-native-references-library`、`test-nominal-origins`、`test-library-codec`、`standard-resources` 21/21、`test-standard-bytes-scan`、`test-bytes-index`、`test-fs2d`、`test-standard-cli`）
- [x] 独立隔离 `smoke_stage1.py --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`
- [x] `node scripts/format.mjs --check`、`zxc lint`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...` 全绿
- [x] 勾选 `docs/todos_self_hosted.md`（`DX-9`/`DX-10` 并在 `SH5-B` 标注 `SlotKind` 结构化列升级衔接）、更新 `wave-545.md` 与 `HANDOFF.md`，全量 `git add -A` 提交并推送
