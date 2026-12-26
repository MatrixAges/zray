# Plan 620 — 打印期注解/视图/`@as`/`@intCast` 简化与 `update_needs`/可达类型运行期裁剪

> 对齐 [终局自举任务清单](../../todos_self_hosted.md) 中的 `CZ-3`（省略确定冗余的 `typ_*`/`val_*`/同型构造绑定注解、字段链 `.view()` 稳定内联、`elide_as` 与 `ptr[@intCast(literal)]` 简化）与 `CZ-4`（`update_needs` `Object` 传环跟踪与 `needsConversion`/运行期声明按 `reachable_types` 裁剪）。

## 并发轨道规划（严格互斥 `--owns`）

- [x] **Track 620-A（`CZ-3` 打印简化）**：`--owns` `packages/genz/src/printer`
    - [x] 1. 新增 `simplify/omit_binding_type.zx`（从 `simplify/index.zx` 导出并在 `declaration/binding.zx` / `render_statement.zx` 接入）：省略局部非导出绑定的同型 `T.fromSlice`/`T.empty` 注解及具体非强转右值上的 `zx_abi.typ_*`/`zx_abi.val_*` 冗余类型注解（保留匿名 `.{}`/条件/分支/二元/内建上下文上的显式注解）。
    - [x] 2. `simplify/{trivial_binding,field_root,block_plan}.zx` 扩展识别 1–4 跳 `Field` 链上的稳定只读 `.view()` 绑定（`use_count <= 2`），直接走别名内联路径消去 `const vN = x.field.view();`。
    - [x] 3. 在 `simplify/elide_as.zx` 放开已内联稳定 `@as(T, lit)` 的上下文安全消除，并在 `expression/binary.zx`（`Index` 分支）将 `ptr[@intCast(nonneg_lit)]` 简化为 `ptr[lit]`。
- [x] **Track 620-B（`CZ-4` `update_needs` 与可达运行期裁剪）**：`--owns` `packages/genz/src/analysis/growth` `packages/genz/src/analysis/types/definitions`
    - [x] 1. `growth/declarations/{update_needs.zx,list_uses.zx}` 在 `Scope` 绑定阶段跟踪 `ExpressionKind.Object` 字段透传到循环承载 `kind_list` 符号的 `origins`（修复 `Object` evaluation 双计问题，严格单源确认、混杂多源或未知源回退 `null`）。
    - [x] 2. `growth/declarations/program_needs_growth.zx` 与 `types/definitions/{bundle_model.zx,build.rx,growth.rx,construct_definitions.zx,runtime_needs.zx,reachable_kinds.zx}` 按 `reachable_types`（及 `needsConversion` 的 `selected`）过滤不可达类型扫描；保证 `runtime_needs.zx` 与 `build.rx` 完全一致。
- [x] **Track 620-C（回归测试）**：`--owns` `packages/test/tests/midend/cz1_compact_codegen_test.zig`
    - [x] 1. 新增名义 ABI / 同型构造类型注解省略测试（确保匿名 `.{}` 仍保留 `: zx_abi.typ_*` 且可执行）。
    - [x] 2. 新增字段链 `.view()` 内联 + `ptr[0]`/`ptr[1]` 简化测试。
    - [x] 3. 新增 `CZ-4` 循环承载私有 `ListUpdate` 与别名逃逸对比端到端测试（`test-cz1` 50/50 全绿）。

## 主控串行验收项

- [x] 静态检查与格式化（`zxc format --write` / `zxc lint` / `zig ast-check` / `git diff --check`）。
- [x] 使用 `stage0`（`w619-stage3`）构建 `w620-stage1` 并串行通过 `packages/test` 目标套件、`packages/compiler`、`packages/pkgs`、`packages/cli` 及根目录 `zig build`。
- [x] 三阶段自编译（`stage2 == stage3` SHA-256 一致）与独立空载 `smoke_stage1.py`、`main` 生成物尺寸/冗余计数、`alloc_churn_mixed` 对比验证。
- [x] 全量门禁（`format:check`、`test:rules`、`check_repo_rules.py`、`audit_wave.py --wave-gate --unreferenced-bin`）、清理旧产物并固定 `w620-stage3`、更新文档并全量提交推送。
