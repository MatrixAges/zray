# Plan 622: DX-51 借用返回/纯标量分支防 UAF 与 CZ-3 紧凑简化增强

## 目标与依据

- 关闭 [终局自举任务清单](../../todos_self_hosted.md) 中 `DX-51`（借用悬垂引用修复与完整端到端回归测试）。
- 推进 `CZ-3`（`packages/genz/src/printer/simplify/` 紧凑 Zig 代码生成，面向 `main` 与测试产物 `functions.zig` 进一步瘦身且零性能回归）。

## 并发互斥轨道

- [x] **Track 622-A**（`--owns "packages/genz/src/analysis/state/borrowing/collect.zx packages/genz/src/analysis/aggregate/execute/contains_borrowed.zx"`）
    - [x] 在 `borrowing/collect.zx` 将 `program.functions.output_types` 纳入 `hard_roots`，防止内部 helper 返回含大值或包装记录的借用类型时在 callee 栈帧构造 `state_reference_N` 后返回悬垂指针。
    - [x] 在 `contains_borrowed.zx` 移除提前 `if (placementStorageFree([types, id])) { return false }` 短路及无用导入，避免纯标量 `Kind.Object` (`width >= 8`) 在分支 (`match`/`conditional`) 中逃逸时漏掉 `state_reference` 外提。
- [x] **Track 622-B**（`--owns packages/genz/src/printer/simplify`）
    - [x] `scan_function.zx` + `block_plan.zx`: 追踪单次使用的 `constant_local` 并门控仅对 `@as`/`.view()` 或 `S.Assignment` 场景内联与身份快照转发（保留普通用户局部绑定语义，同步修正无关别名消除误清 `eager_active`）。
    - [x] `type_safe.zx`: 扩展 `S.Assignment` 内联支持（配合 `simpleAssignTarget` 与 `safeAssignRhs`，解包 `rhs` 并排除 RLS 敏感内建转换与分支表达式）。
    - [x] `omit_binding_type.zx` + `boolean_type.zx`: 在确保类型安全与非歧义字面量/比较/逻辑表达前提下支持纯 `bool` 绑定注解省略。
    - [x] `elide_as.zx` + `constructor_matches.zx`: 扩展 `constructorMatches`，消除 `@as(T, T.fromSlice(...))` 与 `@as(T, T.empty)` 冗余外层转换。
- [x] **Track 622-C**（`--owns "packages/test/tests/ownership/zc2_borrowing_test.zig packages/test/tests/ownership/zc5_dx26_ref_scope_test.zig packages/test/tests/midend/cz1_compact_codegen_test.zig"`）
    - [x] 在 `zc2_borrowing_test.zig` 新增跨 helper 返回含大值记录的借用 E2E 回归测试。
    - [x] 在 `zc5_dx26_ref_scope_test.zig` 新增纯标量 `width >= 8` 记录与 `match` 分支嵌套借用 E2E 回归测试（含 `ReleaseFast` 防悬空运行校验）。
    - [x] 在 `cz1_compact_codegen_test.zig` 新增单次 `@as` 局部内联、循环 `S.Assignment` 内联与截断窄目标保护、`: bool` 注解省略及 `@as(T, T.fromSlice/T.empty)` 消除的 E2E 测试。

## 串行集成与验收

- [x] 由主控串行构建 `w622-stage1` 并依次验证 `packages/test` 13 个相关套件、`packages/compiler`（`test` 与 `Debug -p0`）、`packages/pkgs`、`packages/cli`（`test` 与 `ReleaseSmall`）与根 `zig build`。
- [x] 执行 `w622-stage2 == w622-stage3` 三阶段 SHA-256 一致性校验、3 次空闲 `smoke_stage1.py`、统计 `main` 生成 `.zig` 体积、清理产物并统一提交推送。
