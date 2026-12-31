# Plan 578: `DX-35` 编译器强制禁止 `import type` 枚举/标签联合作为值或模式使用并清理全仓存量违规

> 模式：`--diagnosis-gate`（修复已有语义漏洞并清理全仓存量违规，零新公开语法；经冷态三阶段 `ReleaseSmall` 不动点验证并晋升 `w578-stage3`）  
> 基线：`42a43d6dd`，pinned `stage0`：`.zig-cache/verification-tmp/w575-stage3/bin/zxc-bootstrap`（`14.27 MB`，SHA-256 `25350856946bb3117006117d49c2c24c66f60fb326f80eb792cbf3c15e902a8d`）  
> 任务依据：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-35` 条目。

## 共享辅助与唯一归属清单（`AR-31`）

| 归属目录 / 文件集合                                                                                                                                                                                                                                                                                                                                                                                                | 唯一归属轨道   | 职责边界                                                                                                                                                                                                                                                                                                                         |
| :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/compiler/src/zx/analysis/{analyzer/{source,expressions/request.zx,expressions/projections,expressions/traversal/calls/union_constructor.zx,expressions/traversal/matching/union_pattern.zx,expressions/hints,module/expression_source.zx,module/prepare_external_one.zx},constants/declarations,expression_program/evaluate/request.zx}`                                                                 | **Track 578A** | 新增 `source/type_only_imports.zx`（无 `import type` 时零分配返回 `null`），沿 `Source.type_only_imports?: string[]` 透传至 `enum_owner.zx`（新增 `type_only: bool`），在 `special.zx`（置于 `isCapability` 之后）、`union_constructor.zx`、`union_pattern.zx` 报 `.module` 诊断，并在 `hints/{call,direct}.zx` 过滤 `type_only` |
| `packages/cli/src/package/manifest/layout/scan.zx`, `packages/compiler/src/rx/analysis/context/{plan_cap_rewrite,plan_root_rewrite,scan_flow}.zx`, `packages/compiler/src/rx/analysis/project/mixed/schedule/dispatch/selected.zx`, `packages/std/src/bitset/array/{add,union,xor}.zx`, `packages/test/tests/generators/cursor/cross_module_test.zig`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig` | **Track 578B** | 清理全仓 8 处存量 `import type` 枚举/标签联合值用法，并在 `dx123_diagnostics_test.zig` 补齐 `DX-35` 全部正反例（含 `import`/`import type` 别名并存、单位变体/载荷构造/`match`/`switch`/`.count`/`export const` 初值与 `Clock.capability` 仍报 `.capability`）                                                                    |

## 严格互斥并发轨道与待办清单

### Track 578A：编译器前端强制校验 `import type` 枚举/标签联合值用法

- **OWNS**: `packages/compiler/src/zx/analysis/analyzer/source`, `packages/compiler/src/zx/analysis/analyzer/expressions/request.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/projections`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/union_constructor.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/union_pattern.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/hints`, `packages/compiler/src/zx/analysis/analyzer/module/expression_source.zx`, `packages/compiler/src/zx/analysis/analyzer/module/prepare_external_one.zx`, `packages/compiler/src/zx/analysis/analyzer/module/constant_input.zx`, `packages/compiler/src/zx/analysis/constants/declarations`, `packages/compiler/src/zx/analysis/expression_program/evaluate/request.zx`
- [x] 新增 `source/type_only_imports.zx` 收集模块内非导出 `ImportKind.TypeOnly` 本地绑定名（无 `import type` 时返回 `null` 零分配），并沿 `Source.type_only_imports?: string[]` 透传至表达式、外部声明与常量求值链路
- [x] 扩展 `enum_owner.zx` 返回 `type_only: bool`（命中非限定 `Kind.Enumeration`/`Kind.TaggedUnion` 后比对 `source.type_only_imports`），在 `projections/special.zx`（`isCapability` 之后）、`union_constructor.zx` 与 `union_pattern.zx` 报 `.module` 诊断，并在 `hints/{call,direct}.zx` 过滤 `type_only`

### Track 578B：全仓存量违规清理与 `DX-35` 正反例回归测试

- **OWNS**: `packages/cli/src/package/manifest/layout/scan.zx`, `packages/compiler/src/rx/analysis/context/plan_cap_rewrite.zx`, `packages/compiler/src/rx/analysis/context/plan_root_rewrite.zx`, `packages/compiler/src/rx/analysis/context/scan_flow.zx`, `packages/compiler/src/rx/analysis/project/mixed/schedule/dispatch/selected.zx`, `packages/std/src/bitset/array/add.zx`, `packages/std/src/bitset/array/union.zx`, `packages/std/src/bitset/array/xor.zx`, `packages/test/tests/generators/cursor/cross_module_test.zig`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
- [x] 将上述 8 处 `.zx` 与 `cross_module_test.zig` 3 处内联源码的枚举/标签联合 `import type` 修正为值导入 `import`（严格遵循导入分组顺序）
- [x] 在 `dx123_diagnostics_test.zig` 补齐 `DX-35` 全部 6 组正反例测试

## 主控串行验收清单

- [x] 用 `w575-stage3` 编 `w578-stage1`，`test-dx123`、`test-generators`、`test-state`（含 `capability_hooks_test`）、`test-semantic-cache`、`packages/compiler` 与 `packages/cli` 单测全部一次通过（11,238 + 11,623 自举模块零违规）
- [x] 冷态三阶段 `ReleaseSmall` 不动点（`w578-stage1 == w578-stage2 == w578-stage3` SHA-256 `235c8a45067f649f953cd0adf68484184a6477c27f1842f94b593e19e3698a47`，`14.27 MB`）且 3× 空闲隔离 `smoke_stage1.py --bin w578-stage3`：`11.48s / 11.43s / 11.36s`（均值 `11.42s`）、`max_rss = 426 / 427 / 425 MB`，晋升 `w578-stage3`
- [x] 运行 `check_repo_rules.py --report-unreferenced-bin "$S3"`、`pnpm run test:rules` (45/45)、`doc_examples_drift_test.ts` (69 正 + 2 反)、`pnpm run format:check` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S3"` 全绿，勾选 `[x] DX-35` 并提交推送
