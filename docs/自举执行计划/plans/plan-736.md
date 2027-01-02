# Plan 736 — `DX-142`（多具名 `export function` 公开导出）+ 冷启三阶段 `stage0` 晋升（`w736-stage3`）

## 1. 目标与前置依赖核查

- **任务来源**：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-142` 与 [HANDOFF.md](../HANDOFF.md)
    - **`DX-142`**：在 `compiler`（解析/AST、分析器、`source_signature`、工程执行）、`core/ast.zig` 与 `lint` 放开普通 `.zx` 文件声明多个具名 `export function <name>(...): R`（与可选 `export default function` 并存；严禁重复同名导出；禁止 `export function` 返回 `Seq<T>` / `Cursor` 或声明 `requires`/`ensures` 契约；支持 `import { a, b }`、`import * as ns`、`export { a, b } from` 及跨模块 `mut`/泛型/能力调用）；完成冷缓存三阶段自编译验证不动点一致并晋升 `w736-stage3` 为新的 Pinned `stage0`。
    - 说明：当前 Pinned `stage0`（`w731-stage3`）尚不支持解析 `export function`，因此本轮所有编译器/lint 自身源码修改仍使用 `export default function`；`unsigned_narrow_{bound,peel,push}.zx` 折叠及 `DX-143` `std/bitset`/`kit` 清理待 `w736-stage3` 晋升后在下一轮执行并共同勾选 `[x] DX-142` / `[x] DX-143`。
- **共享辅助归属清单（`AR-31`）**：
    - 3 轨 `--owns` 完全互斥，无跨轨新增共享辅助文件；`source_signature/exported_functions.zx` 归 Track B 独占。

## 2. 严格互斥并发轨道（3 轨 `Gemini Hydrogen (High)`，`Workspace="inherit"`）

### Track A — Parser & AST

- **`--owns`**：
    - `packages/core/src/ast.zig`
    - `packages/compiler/src/zx/frontend/parser/syntax/model.zx`
    - `packages/compiler/src/zx/frontend/parser/syntax/native/program.zx`
    - `packages/compiler/src/zx/frontend/parser/program/private/parse.zx`
    - `packages/compiler/src/zx/frontend/parser/program/private/parse_one.zx`
    - `packages/compiler/src/zx/frontend/parser/program/function.zx`
- **待办清单**：
    - [x] `PrivateFunction` 在 `ast.zig`、`syntax/model.zx` 与 `syntax/native/program.zx` 增加 `exported: bool` 字段并透传。
    - [x] `private/parse.zx` 与 `private/parse_one.zx` 解析具名 `export function`（含可选泛型参数与 `mut` 形参，拒绝匿名/缺名/`$` 开头/`Seq<T>`/契约）；`function.zx` 在纯类型文件 EOF 放行仅含具名 `export function` 的模块并移除旧阻断分支。

### Track B — Analyzer, Source Signature & Project Execution

- **`--owns`**：
    - `packages/compiler/src/zx/analysis/analyzer/output.zx`
    - `packages/compiler/src/zx/analysis/analyzer/admission/failure.zx`
    - `packages/compiler/src/zx/analysis/analyzer/module/{model,initial,privates.rx,publish,check_unused,exported_cursor_sig}.zx`
    - `packages/compiler/src/zx/analysis/analyzer/module/privates/{model,loop_init,resolve_one,check_signature,append_one}.zx`
    - `packages/compiler/src/zx/analysis/analyzer/host/root.zig`
    - `packages/compiler/src/zx/modules/source_signature/exported_functions.zx`（新建）
    - `packages/compiler/src/zx/modules/source_signature/{declarations.rx,../source_signature.zig}`
    - `packages/compiler/src/zx/modules/project.zig`、`packages/compiler/src/zx/modules/project/execution/{body,entry}.zig`
    - `packages/compiler/src/zx/analysis/analyze.zig`、`packages/compiler/src/rx/analysis/project/mixed/zx.zig`
- **待办清单**：
    - [x] `analysis/analyzer` 导出 `named_exports: NamedExportRow[]`，在 `check_signature` 拒绝具名导出返回 `Cursor`/`Seq<T>`，在 `append_one` 对 `sig.exported` 放开能力效应（走常规效应推断与防火墙校验）并记录绑定，在 `check_unused` 将 `named_exports` 纳入可达根同时保留真正未引用私有函数检查。
    - [x] `host/root.zig`、`project.zig`、`body.zig`、`entry.zig`、`analyze.zig` 与 `mixed/zx.zig` 汇总并发布 `named_exports` 到 `unit.members`、`entry` `public_functions` 与混合 RX+ZX 链接入口；同步在 `source_signature/{exported_functions.zx,declarations.rx,../source_signature.zig}` 实现签名阶段多具名 `export function` 解析、重名校验、`mut_mask` 透传与导出合并。

### Track C — Lint, Formatter & Tests

- **`--owns`**：
    - `packages/lint/src/syntax/spacing_header.zx`
    - `packages/lint/src/syntax/style/header.zx`
    - `packages/lint/src/spacing/header.zx`
    - `packages/compiler/tests/modules/{project_test,negative_test}.zig`
    - `packages/compiler/tests/style/format_test.zig`
    - `packages/test/tests/semantic_lint/{policy_test,unreferenced_test}.ts`
- **待办清单**：
    - [x] 更新 `spacing_header.zx`、`style/header.zx` 与 `spacing/header.zx`，豁免 `exported` 函数受 `before_default` 重排与报错约束并修复前后混排游标不回退与 `pre_cursor` 间隙逻辑（保留命名与参数规则）。
    - [x] 在 `project_test.zig`、`negative_test.zig`、`format_test.zig`、`policy_test.ts` 与 `unreferenced_test.ts` 补齐正反例、格式、端到端运行及 `--report-unreferenced` 回归。

## 3. 串联验证、三阶段自编译晋升与交付

- [x] 清理全部子代理后串行验证 `packages/compiler` 单测、根 `zig build`、`packages/cli` 单测、`test-{semantic-lint,ergonomics,ownership-contracts}` 及全仓 `zxc lint`。
- [x] 使用独立冷 `--cache-dir` 顺序构建 `w736-stage1` → `w736-stage2` → `w736-stage3`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=0`），校验 `stage2 == stage3` SHA-256 逐字节一致，完成空闲 `smoke_stage1.py --profile release-small-mono`、`--report-unreferenced` 与根 `zig build` 验证，随后清理临时目录并保留 `w736-stage3`。
- [x] 通过 `check_repo_rules.py` 与 `audit_wave.py --wave-gate`，更新 `plan-736.md`、`wave-736.md` 与 `HANDOFF.md`（切换 Pinned `stage0` 至 `w736-stage3`），提交并推送 `origin/master`。
