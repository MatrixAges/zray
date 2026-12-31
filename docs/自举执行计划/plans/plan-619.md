# Plan 619 — 代码生成瘦身收口（CZ-4 / CZ-3）

> 对齐 [终局自举任务清单](../../todos_self_hosted.md) 中的 `CZ-4`（未引用类型 tree-shaking 与 `viw_*` 去重 + `.types` 可达性缓存键）与 `CZ-3`（`.view().len` / `.view().ptr[i]` / 平凡绑定内联 / 安全死回写消除）。

## 并发轨道规划（严格互斥 `--owns`）

- [x] **Track 619-A（`CZ-4`）**：`--owns` `packages/genz/src/analysis/types` `packages/genz/src/analysis/facade` `packages/genz/src/zx` `packages/compiler/src/backends/zig`
    - [x] 1. `aliases.zx` 移除 `listViewDiffers`，令 `Kind.List` 的 `view_same` 恒为 `true`，消除冗余 `viw_*` 列表视图类型。
    - [x] 2. 新增 `analysis/types/definitions/reachable_types.zx` 计算并集可达类型掩码；接入 `definitions/build.rx`、`construct_definitions.zx`、`state/construct_state.zx`（与 `state/model.zx`、`definitions/model.zx`），在 `reachable_types` 非空时跳过不可达类型的 declaration 发射与槽位占用。
    - [x] 3. 扩展 `runtime_needs.zx` / `bundle_model.zx` / `analysis_response.zx` 返回 `{ bits: u32, types_hash: u64 }`，并更新 `compiler/src/backends/zig/fingerprint/{model.zx,types_bundle/state.zx}` 与 `cache.zig` 将 `types_hash` 与 `reachable_types` 纳入 `.types` 指纹。
    - [x] 4. 在 `genz/src/zx/modules.zig` 实现 `collectRootTypes` 并与 `render.zig`、`compiler/src/backends/zig/{modules,library,cache}.zig` 对接 `prune_unreachable_types`（unshared/单根库与单文件构建开启，并在 `library.zig` 修复单入口 `file_imports` 传入入口 `program`）。
- [x] **Track 619-B（`CZ-3`）**：`--owns` `packages/genz/src/printer`
    - [x] 1. `chunks/unwrap_from_slice_view.zx` 将非 `fromSlice` 接收者的 `.view()` 在安全切片长度上下文剥离为接收者本身（保留非零容量 `fromSlice` 测试契约）。
    - [x] 2. `expression/binary.zx` 在 `ExpressionsKind.Index` 处将 `<expr>.view().ptr[i]` 简化为 `<expr>.ptr[i]`。
    - [x] 3. `simplify/trivial_binding.zx` 扩展内联平凡 `@as(T, lit)` 与未发生可变借用/修改的 `<ident>.view()` 绑定。
    - [x] 4. 新增 `simplify/{assignment_plan,dead_assign,view_receiver}.zx` 并接入 `block.zx`/`simplify/{block_plan,scan_expr,scan_function,render_statement}.zx`，安全消除 `x = x;`、只读循环回写与 `readonly` 降级。
- [x] **Track 619-C（回归测试）**：`--owns` `packages/test/tests/midend/cz1_compact_codegen_test.zig` `packages/test/tests/incremental/module_generation/cache_test.zig`
    - [x] 1. 在 `cz1_compact_codegen_test.zig` 增加 `CZ-4` 未引用类型裁剪、`viw_*` 去重及 `CZ-3` 简化端到端测试（`test-cz1` 47/47 全绿）。
    - [x] 2. 在 `cache_test.zig` 增加 `.types` 可达性变化导致缓存指纹失效的增量回归测试（`test-module-generation` 全绿）。

## 主控串行验收项

- [x] 静态检查与格式化（`zxc format --write` / `zxc lint` / `zig ast-check` / `git diff --check`）。
- [x] 使用 `stage0` 构建 `w619-stage1` 并串行通过 `packages/test` 目标套件、`packages/compiler`、`packages/pkgs`、`packages/cli` 及根目录 `zig build`。
- [x] 三阶段自编译（`stage2 == stage3` SHA-256 一致）与独立空载基线测速、`alloc_churn_mixed` 符号/规则回归验证。
- [x] 全量门禁（`format:check`、`test:rules`、`check_repo_rules.py`、`audit_wave.py --wave-gate --unreferenced-bin`）、产物清理、文档更新与全量提交推送。
