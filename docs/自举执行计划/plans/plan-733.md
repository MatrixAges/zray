# Plan 733 — `AR-24` + `AR-18` + `AR-10` + `AR-28` 重复守卫去重、跨文件重复体检测、有符号窄化告警与快捷键自动格式化

## 1. 目标与前置依赖核查

- **任务来源**：[docs/todos_self_hosted.md](../../todos_self_hosted.md)
    - `AR-24`（跨文件重复去重与检测）：① 将 `packages/genz/src/analysis/host/node/{enqueue,runner,napi/codec,napi/value}/guard.zx` 4 份完全相同的 28 行文件收敛为单一共享 `host/tree/guard.zx`，物理删除 4 份副本并更新全部 11 处调用方；② 在 `packages/lint/src/semantic/duplicate/detect.zx` 实现纯 ZX 跨文件规范化函数体重复检测（`> 20` 行输出非阻断 `warning[duplicate]`），经 `lint_cli_facade` 与 `cli/lint/batch.zig` 接入多文件 `zxc lint` 流程并补齐回归测试。
    - `AR-18`（收尾收敛 `genz` 剩余 `.kinds.map(` 常量填充）：将 `napi/declarations/render.zx`、`napi/plan/initialize.zx`、`uniqueness/function/plan/initialize.zx` 共 6 处常量填充 `.kinds.map(...)` 改为 `Array.filled(...)`（全 `genz/src/analysis/` 降至 `<= 5` 处）。
    - `AR-10`（有符号整数 `.try_u*.or_zero` 风险检查）：新增 `packages/lint/src/semantic/pitfalls/semantic/signed_try_unsigned_or_zero.zx` 接入 `collect.zx`，针对未在条件/分支/早退守卫中证明非负的 `i32`/`i64` 调用 `.try_u*.or_zero` 输出语义警告；将 `packages/std/src/compress/deflate/{gzip,raw,zlib}.zx` 的 `in.level == -1` 显式改写为 `in.level < 0` 并补齐 `pitfalls_test.ts` 正反单测。
    - `AR-28`（纯 AST 语法唯一等价快捷键自动格式化）：新增 `packages/lint/src/syntax/style/shortcut/rewrite.zx` 接入 `source/entry.rx`（仅 `$in.apply == true` 时）与 `source/merge.zx`，对 `== null`/`!= null`/`== 0`/`!= 0`/`> 0`/`< 0`/`== ""`/`!= ""`/`% 2 == 0`/`% 2 != 0`/`% 2 == 1`/`?? 0|0.0|""|[]|true|false`/`math.abs(x)` 执行安全自动改写（避开注释、自动按需加括号、忽略 `.length`/`.size` 及 `mut` 初始化 `??`），并补齐 `format_test.zig` 回归与幂等测试。
- **共享辅助归属清单（`AR-31`）**：
    - `packages/genz/src/analysis/host/tree/guard.zx` 及 `host/tree/index.zx` 导出唯一归属 **Track A**。
    - `packages/lint/src/semantic/pitfalls/semantic/signed_try_unsigned_or_zero.zx` 与 `packages/lint/src/semantic/duplicate/detect.zx`（含 `lint_cli_facade` 接入）唯一归属 **Track B**。
    - `packages/lint/src/syntax/style/shortcut/rewrite.zx`、`packages/lint/src/source/{entry.rx,merge.zx}` 与 `packages/compiler/src/zx/frontend/syntax/program/order/{document.rx,document_shortcuts.rx,document_rewritten.zx}` 唯一归属 **Track C**。
- **生产 `.zig` 净行数预算**：仅 `lint/src/source.zig` 与 `cli/lint/batch.zig` 增加极薄主机文件读取/结果转发胶水（控制在最低限度），其余全部逻辑在纯 `.zx`/`.rx` 实现。

## 2. 严格互斥并发轨道（3 轨 `Gemini Hydrogen (High)`，`Workspace="inherit"`）

### Track A — `AR-24` (`host/node` `guard.zx` ×4 去重) + `AR-18` (剩余 `.kinds.map(` 清理)

- **`--owns`**：
    - `packages/genz/src/analysis/host/tree/guard.zx`（新建）
    - `packages/genz/src/analysis/host/tree/index.zx`
    - `packages/genz/src/analysis/host/node/enqueue/guard.zx`（删除）
    - `packages/genz/src/analysis/host/node/runner/guard.zx`（删除）
    - `packages/genz/src/analysis/host/node/napi/codec/guard.zx`（删除）
    - `packages/genz/src/analysis/host/node/napi/value/guard.zx`（删除）
    - `packages/genz/src/analysis/host/node/enqueue/{callbacks,count,guard_context}.zx`
    - `packages/genz/src/analysis/host/node/napi/codec/{bytes_info,read_bigint,read_integer}.zx`
    - `packages/genz/src/analysis/host/node/napi/value/{check,length}.zx`
    - `packages/genz/src/analysis/host/node/runner/{arity,guard_context,pending}.zx`
    - `packages/genz/src/analysis/host/node/napi/declarations/render.zx`
    - `packages/genz/src/analysis/host/node/napi/plan/initialize.zx`
    - `packages/genz/src/analysis/uniqueness/function/plan/initialize.zx`
- **待办清单**：
    - [x] 新建 `host/tree/guard.zx` 并在 `host/tree/index.zx` 再导出，物理删除 4 份重复 `guard.zx` 并更新全部 11 处调用方。
    - [x] 将 `napi/declarations/render.zx`、`napi/plan/initialize.zx` 与 `uniqueness/function/plan/initialize.zx` 的 6 处 `.kinds.map(...)` 改为 `Array.filled(...)`。

### Track B — `AR-10` (有符号 `.try_u*.or_zero` 告警) + `AR-24` (跨文件重复体检测)

- **`--owns`**：
    - `packages/lint/src/semantic/pitfalls/semantic/signed_try_unsigned_or_zero.zx`（新建）
    - `packages/lint/src/semantic/pitfalls/semantic/block_contains_row.zx`（新建）
    - `packages/lint/src/semantic/pitfalls/semantic/collect.zx`
    - `packages/lint/src/semantic/duplicate/detect.zx`（新建）
    - `packages/lint/src/facade/cli_model.zx`
    - `packages/lint/src/facade/cli.rx`
    - `packages/lint/src/source.zig`
    - `packages/cli/src/cli/lint/batch.zig`
    - `packages/std/src/compress/deflate/{gzip,raw,zlib}.zx`
    - `packages/test/tests/semantic_lint/pitfalls_test.ts`
- **待办清单**：
    - [x] 新建 `signed_try_unsigned_or_zero.zx` 并接入 `pitfalls/semantic/collect.zx`，识别无非负守卫的有符号 `.try_u*.or_zero` 并对字面量/无符号拓宽/`IntAbs`/三元/分支/早退守卫放行。
    - [x] 将 `packages/std/src/compress/deflate/{gzip,raw,zlib}.zx` 的 `in.level == -1` 改为 `in.level < 0`。
    - [x] 新建 `semantic/duplicate/detect.zx`（归一化后 `> 20` 行函数体跨文件重复警告），经 `lint_cli_facade` + `lint/source.zig` + `cli/lint/batch.zig` 接入。
    - [x] 在 `packages/test/tests/semantic_lint/pitfalls_test.ts` 补齐 `signed-try-unsigned-or-zero` 正反例与跨文件重复函数体告警测试。

### Track C — `AR-28` (`zxc format` 纯 AST 快捷键自动改写)

- **`--owns`**：
    - `packages/lint/src/syntax/style/shortcut/rewrite.zx`（新建）
    - `packages/lint/src/source/entry.rx`
    - `packages/lint/src/source/merge.zx`
    - `packages/compiler/src/zx/frontend/syntax/program/order/document.rx`
    - `packages/compiler/src/zx/frontend/syntax/program/order/document_shortcuts.rx`（新建）
    - `packages/compiler/src/zx/frontend/syntax/program/order/document_rewritten.zx`（新建）
    - `packages/compiler/tests/style/format_test.zig`
- **待办清单**：
    - [x] 新建 `syntax/style/shortcut/rewrite.zx`，仅针对 100% 纯 AST 等价快捷键生成去重无重叠且避开注释的格式化 `Edit[]`（必要时自动加括号，跳过 `.length`/`.size` 与 `mut` `??` 绑定）。
    - [x] 在 `source/entry.rx`（仅 `$in.apply` 时）、`source/merge.zx` 与 `packages/compiler/src/zx/frontend/syntax/program/order/{document.rx,document_shortcuts.rx,document_rewritten.zx}`（格式化前重解析通道）接入快捷键改写编辑。
    - [x] 在 `packages/compiler/tests/style/format_test.zig` 增补自动改写、注释避让、括号包装、禁改护栏与幂等测试。

## 3. 串联验证与交付

- [x] 主控串行完成 `packages/compiler` `bootstrap-stage` & 单测、根 `zig build`、`packages/cli` 单测、`test-standard-compress`、`test-napi-protocol`、`test-napi-bindings`、`test-ergonomics` 与 `semantic_lint/{pitfalls,options}_test.ts`。
- [x] 单分区 `ReleaseSmall -Dgenerated-partitions=0` 构建并空闲隔离 `smoke_stage1.py --profile release-small-mono` + `--report-unreferenced`（`unref == 0`）。
- [x] 通过 `check_repo_rules.py` 与 `audit_wave.py --wave-gate`，勾选 `todos_self_hosted.md`（`AR-10`, `AR-18`, `AR-24`, `AR-28`）与本计划，写 `wave-733.md` 并更新 `HANDOFF.md`，全量提交并推送 `origin/master`。
